import 'package:flutter/material.dart';

import '../basic/commons.dart';
import '../basic/methods.dart';
import 'enum_config_helper.dart';

const webtoonPageGapProperty = 'webtoonPageGap';
const webtoonScrollHideToolbarProperty = 'webtoonScrollHideToolbar';
const webtoonAutoScrollSpeedProperty = 'webtoonAutoScrollSpeed';
const pagedAutoTurnIntervalProperty = 'pagedAutoTurnInterval';

const double webtoonAutoScrollSpeedMin = 20.0;
const double webtoonAutoScrollSpeedMax = 240.0;
const double webtoonAutoScrollSpeedDefault = 80.0;

const int pagedAutoTurnIntervalMin = 1;
const int pagedAutoTurnIntervalMax = 30;
const int pagedAutoTurnIntervalDefault = 8;
const List<int> pagedAutoTurnIntervalPresets = <int>[3, 5, 8, 12, 20];

enum WebToonPageGap { none, small, medium, large }

enum WebToonScrollHideToolbar { off, low, medium, high }

final ValueNotifier<WebToonPageGap> webtoonPageGapNotifier =
    ValueNotifier<WebToonPageGap>(WebToonPageGap.none);

final ValueNotifier<WebToonScrollHideToolbar> webtoonScrollHideToolbarNotifier =
    ValueNotifier<WebToonScrollHideToolbar>(WebToonScrollHideToolbar.off);

final ValueNotifier<double> webtoonAutoScrollSpeedNotifier =
    ValueNotifier<double>(webtoonAutoScrollSpeedDefault);

final ValueNotifier<int> pagedAutoTurnIntervalNotifier = ValueNotifier<int>(
  pagedAutoTurnIntervalDefault,
);

WebToonPageGap get currentWebToonPageGap => webtoonPageGapNotifier.value;

WebToonScrollHideToolbar get currentWebToonScrollHideToolbar =>
    webtoonScrollHideToolbarNotifier.value;

double get currentWebToonAutoScrollSpeed =>
    webtoonAutoScrollSpeedNotifier.value;

int get currentPagedAutoTurnInterval => pagedAutoTurnIntervalNotifier.value;

int clampPagedAutoTurnInterval(num value) {
  if (value.isNaN || value.isInfinite) {
    return pagedAutoTurnIntervalDefault;
  }
  return value
      .round()
      .clamp(pagedAutoTurnIntervalMin, pagedAutoTurnIntervalMax)
      .toInt();
}

String formatPagedAutoTurnInterval(int seconds) {
  return '${clampPagedAutoTurnInterval(seconds)} 秒/页';
}

double clampWebToonAutoScrollSpeed(double value) {
  if (value.isNaN || value.isInfinite) {
    return webtoonAutoScrollSpeedDefault;
  }
  return value
      .clamp(webtoonAutoScrollSpeedMin, webtoonAutoScrollSpeedMax)
      .toDouble();
}

/// Formats an internal auto-scroll speed (`dp/s`) as a relative multiplier and
/// plain-language Chinese speed tier (for example `0.5x 慢`, `1.0x 标准`,
/// `2.0x 快`) without exposing layout pixel units.
String formatWebToonAutoScrollSpeed(double speedDpPerSecond) {
  final clamped = clampWebToonAutoScrollSpeed(speedDpPerSecond);
  final multiplier = clamped / webtoonAutoScrollSpeedDefault;
  final String tier;
  if (multiplier < 0.5) {
    tier = '很慢';
  } else if (multiplier < 0.85) {
    tier = '慢';
  } else if (multiplier <= 1.25) {
    tier = '标准';
  } else if (multiplier <= 1.85) {
    tier = '较快';
  } else if (multiplier <= 2.45) {
    tier = '快';
  } else {
    tier = '极快';
  }
  return '${multiplier.toStringAsFixed(1)}x $tier';
}

/// Computes refresh-rate-independent scroll delta in logical pixels (dp) from
/// an elapsed frame duration and speed in dp/s, clamping stalled frames so
/// decoding hiccups never jump multiple pages.
double computeWebToonAutoScrollDelta({
  required Duration elapsed,
  required double speedDpPerSecond,
  Duration maxFrameDelta = const Duration(milliseconds: 100),
}) {
  if (elapsed <= Duration.zero) {
    return 0.0;
  }
  final clampedMicros = elapsed.inMicroseconds
      .clamp(0, maxFrameDelta.inMicroseconds)
      .toInt();
  final seconds = clampedMicros / Duration.microsecondsPerSecond;
  return seconds * clampWebToonAutoScrollSpeed(speedDpPerSecond);
}

Future<void> initWebToonAutoScrollSpeed() async {
  final raw = await methods.loadProperty(k: webtoonAutoScrollSpeedProperty);
  final parsed = double.tryParse(raw.trim());
  webtoonAutoScrollSpeedNotifier.value = parsed == null
      ? webtoonAutoScrollSpeedDefault
      : clampWebToonAutoScrollSpeed(parsed);
}

void previewWebToonAutoScrollSpeed(double value) {
  webtoonAutoScrollSpeedNotifier.value = clampWebToonAutoScrollSpeed(value);
}

Future<void> commitWebToonAutoScrollSpeed(double value) async {
  final clamped = clampWebToonAutoScrollSpeed(value);
  webtoonAutoScrollSpeedNotifier.value = clamped;
  await methods.saveProperty(
    k: webtoonAutoScrollSpeedProperty,
    v: clamped.round().toString(),
  );
}

Future<void> initPagedAutoTurnInterval() async {
  final raw = await methods.loadProperty(k: pagedAutoTurnIntervalProperty);
  final parsed = int.tryParse(raw.trim());
  pagedAutoTurnIntervalNotifier.value = parsed == null
      ? pagedAutoTurnIntervalDefault
      : clampPagedAutoTurnInterval(parsed);
}

void previewPagedAutoTurnInterval(int value) {
  pagedAutoTurnIntervalNotifier.value = clampPagedAutoTurnInterval(value);
}

Future<void> commitPagedAutoTurnInterval(int value) async {
  final clamped = clampPagedAutoTurnInterval(value);
  pagedAutoTurnIntervalNotifier.value = clamped;
  await methods.saveProperty(
    k: pagedAutoTurnIntervalProperty,
    v: clamped.toString(),
  );
}

double webtoonPageGapExtentFor(WebToonPageGap gap) {
  switch (gap) {
    case WebToonPageGap.none:
      return 0.0;
    case WebToonPageGap.small:
      return 8.0;
    case WebToonPageGap.medium:
      return 16.0;
    case WebToonPageGap.large:
      return 24.0;
  }
}

double get webtoonPageGapExtent =>
    webtoonPageGapExtentFor(webtoonPageGapNotifier.value);

double? webtoonScrollHideToolbarThresholdFor(WebToonScrollHideToolbar mode) {
  switch (mode) {
    case WebToonScrollHideToolbar.off:
      return null;
    case WebToonScrollHideToolbar.low:
      return 120.0;
    case WebToonScrollHideToolbar.medium:
      return 64.0;
    case WebToonScrollHideToolbar.high:
      return 28.0;
  }
}

double? get webtoonScrollHideToolbarThreshold =>
    webtoonScrollHideToolbarThresholdFor(
      webtoonScrollHideToolbarNotifier.value,
    );

String webtoonPageGapShortName(WebToonPageGap gap) {
  switch (gap) {
    case WebToonPageGap.none:
      return '无';
    case WebToonPageGap.small:
      return '小';
    case WebToonPageGap.medium:
      return '中';
    case WebToonPageGap.large:
      return '大';
  }
}

String webtoonScrollHideToolbarShortName(WebToonScrollHideToolbar mode) {
  switch (mode) {
    case WebToonScrollHideToolbar.off:
      return '关闭';
    case WebToonScrollHideToolbar.low:
      return '低';
    case WebToonScrollHideToolbar.medium:
      return '中';
    case WebToonScrollHideToolbar.high:
      return '高';
  }
}

String webtoonPageGapName(WebToonPageGap gap) {
  switch (gap) {
    case WebToonPageGap.none:
      return '无（无缝）';
    case WebToonPageGap.small:
      return '小（窄距）';
    case WebToonPageGap.medium:
      return '中（适中）';
    case WebToonPageGap.large:
      return '大（宽距）';
  }
}

String webtoonScrollHideToolbarName(WebToonScrollHideToolbar mode) {
  switch (mode) {
    case WebToonScrollHideToolbar.off:
      return '关闭';
    case WebToonScrollHideToolbar.low:
      return '低灵敏度';
    case WebToonScrollHideToolbar.medium:
      return '中灵敏度';
    case WebToonScrollHideToolbar.high:
      return '高灵敏度';
  }
}

Future<void> initWebToonPageGap() async {
  final raw = await methods.loadProperty(k: webtoonPageGapProperty);
  webtoonPageGapNotifier.value = parseEnumValue(
    raw,
    WebToonPageGap.values,
    WebToonPageGap.none,
  );
}

Future<void> setWebToonPageGap(WebToonPageGap value) async {
  webtoonPageGapNotifier.value = value;
  await methods.saveProperty(k: webtoonPageGapProperty, v: value.name);
}

Future<void> chooseWebToonPageGap(BuildContext context) async {
  final Map<String, WebToonPageGap> map = <String, WebToonPageGap>{};
  for (final element in WebToonPageGap.values) {
    map[webtoonPageGapName(element)] = element;
  }
  final selected = await chooseMapDialog<WebToonPageGap>(
    context,
    values: map,
    title: '请选择页间留白',
    currentValue: webtoonPageGapNotifier.value,
  );
  if (selected != null) {
    await setWebToonPageGap(selected);
  }
}

Widget webtoonPageGapSetting() {
  return ValueListenableBuilder<WebToonPageGap>(
    valueListenable: webtoonPageGapNotifier,
    builder: (BuildContext context, WebToonPageGap value, Widget? _) {
      return ListTile(
        key: const ValueKey<String>('settings_webtoon_page_gap'),
        title: const Text('页间留白'),
        subtitle: Text(webtoonPageGapName(value)),
        onTap: () async {
          await chooseWebToonPageGap(context);
        },
      );
    },
  );
}

Future<void> initWebToonScrollHideToolbar() async {
  final raw = await methods.loadProperty(k: webtoonScrollHideToolbarProperty);
  webtoonScrollHideToolbarNotifier.value = parseEnumValue(
    raw,
    WebToonScrollHideToolbar.values,
    WebToonScrollHideToolbar.off,
  );
}

Future<void> setWebToonScrollHideToolbar(WebToonScrollHideToolbar value) async {
  webtoonScrollHideToolbarNotifier.value = value;
  await methods.saveProperty(
    k: webtoonScrollHideToolbarProperty,
    v: value.name,
  );
}

Future<void> chooseWebToonScrollHideToolbar(BuildContext context) async {
  final Map<String, WebToonScrollHideToolbar> map =
      <String, WebToonScrollHideToolbar>{};
  for (final element in WebToonScrollHideToolbar.values) {
    map[webtoonScrollHideToolbarName(element)] = element;
  }
  final selected = await chooseMapDialog<WebToonScrollHideToolbar>(
    context,
    values: map,
    title: '请选择滚动自动隐藏工具栏灵敏度',
    currentValue: webtoonScrollHideToolbarNotifier.value,
  );
  if (selected != null) {
    await setWebToonScrollHideToolbar(selected);
  }
}

Widget webtoonScrollHideToolbarSetting() {
  return ValueListenableBuilder<WebToonScrollHideToolbar>(
    valueListenable: webtoonScrollHideToolbarNotifier,
    builder: (BuildContext context, WebToonScrollHideToolbar value, Widget? _) {
      return ListTile(
        key: const ValueKey<String>('settings_webtoon_scroll_hide_toolbar'),
        title: const Text('滚动自动隐藏工具栏'),
        subtitle: Text(webtoonScrollHideToolbarName(value)),
        onTap: () async {
          await chooseWebToonScrollHideToolbar(context);
        },
      );
    },
  );
}
