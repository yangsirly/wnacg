import 'package:flutter/material.dart';

import '../basic/methods.dart';
import '../screens/components/reader_tap_zone_engine.dart';
import 'enum_config_helper.dart';
import 'reader_controller_type.dart';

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

Widget readerTapZoneModeGateBanner() {
  return ValueListenableBuilder<ReaderControllerType>(
    valueListenable: readerControllerTypeNotifier,
    builder: (BuildContext context, ReaderControllerType type, Widget? _) {
      if (type == ReaderControllerType.threeArea) {
        return const SizedBox.shrink();
      }
      final theme = Theme.of(context);
      final scheme = theme.colorScheme;
      final isDark = theme.brightness == Brightness.dark;
      final surface = isDark
          ? Colors.white.withValues(alpha: 0.08)
          : scheme.primary.withValues(alpha: 0.06);
      final border = isDark
          ? Colors.white24
          : scheme.primary.withValues(alpha: 0.22);
      return Padding(
        key: const ValueKey<String>('settings_tap_zone_mode_banner'),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        child: Material(
          color: surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: border),
          ),
          clipBehavior: Clip.antiAlias,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
            child: Row(
              children: [
                Icon(
                  Icons.info_outline,
                  size: 18,
                  color: theme.textTheme.bodyMedium?.color,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '触控分区仅在“三区域”控制器模式下生效',
                    style: theme.textTheme.bodySmall,
                  ),
                ),
                const SizedBox(width: 8),
                TextButton(
                  key: const ValueKey<String>(
                    'settings_enable_three_area_button',
                  ),
                  onPressed: () {
                    setReaderControllerType(ReaderControllerType.threeArea);
                  },
                  child: const Text('一键开启'),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

Widget readerTapZonePresetSetting() {
  return AnimatedBuilder(
    animation: Listenable.merge(<Listenable>[
      readerControllerTypeNotifier,
      readerTapZonePresetNotifier,
    ]),
    builder: (BuildContext context, Widget? _) {
      final enabled =
          currentReaderControllerType == ReaderControllerType.threeArea;
      final preset = readerTapZonePresetNotifier.value;
      return ListTile(
        key: const ValueKey<String>('settings_reader_tap_zone_preset'),
        enabled: enabled,
        title: const Text('触控分区方案'),
        subtitle: Text(
          '${readerTapZonePresetName(preset)} · ${readerTapZonePresetDescription(preset)}',
        ),
        onTap: enabled ? () => chooseReaderTapZonePreset(context) : null,
      );
    },
  );
}

Widget readerTapZoneInvertSetting() {
  return AnimatedBuilder(
    animation: Listenable.merge(<Listenable>[
      readerControllerTypeNotifier,
      readerTapZoneInvertNotifier,
    ]),
    builder: (BuildContext context, Widget? _) {
      final enabled =
          currentReaderControllerType == ReaderControllerType.threeArea;
      final invert = readerTapZoneInvertNotifier.value;
      return ListTile(
        key: const ValueKey<String>('settings_reader_tap_zone_invert'),
        enabled: enabled,
        title: const Text('反转触控分区'),
        subtitle: Text(readerTapZoneInvertName(invert)),
        onTap: enabled ? () => chooseReaderTapZoneInvert(context) : null,
      );
    },
  );
}

Widget readerTapZoneOverlaySetting() {
  return AnimatedBuilder(
    animation: Listenable.merge(<Listenable>[
      readerControllerTypeNotifier,
      readerTapZoneShowOverlayNotifier,
    ]),
    builder: (BuildContext context, Widget? _) {
      final enabled =
          currentReaderControllerType == ReaderControllerType.threeArea;
      final show = readerTapZoneShowOverlayNotifier.value;
      return SwitchListTile.adaptive(
        key: const ValueKey<String>('settings_reader_tap_zone_overlay'),
        dense: true,
        title: const Text('打开章节时显示触控分区提示'),
        subtitle: const Text('在三区域触控模式下短暂显示上一页、菜单、下一页分区'),
        value: show,
        onChanged: enabled
            ? (value) {
                setReaderTapZoneShowOverlayOnStart(value);
              }
            : null,
      );
    },
  );
}

void resetReaderTapZoneConfigForTest() {
  readerTapZonePresetNotifier.value = ReaderTapZonePreset.defaultPreset;
  readerTapZoneInvertNotifier.value = ReaderTapZoneInvert.none;
  readerTapZoneShowOverlayNotifier.value = false;
}
