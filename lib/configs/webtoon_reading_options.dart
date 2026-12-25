import 'package:flutter/material.dart';

import '../basic/commons.dart';
import '../basic/methods.dart';
import 'enum_config_helper.dart';

const webtoonPageGapProperty = 'webtoonPageGap';
const webtoonScrollHideToolbarProperty = 'webtoonScrollHideToolbar';

enum WebToonPageGap { none, small, medium, large }

enum WebToonScrollHideToolbar { off, low, medium, high }

final ValueNotifier<WebToonPageGap> webtoonPageGapNotifier =
    ValueNotifier<WebToonPageGap>(WebToonPageGap.none);

final ValueNotifier<WebToonScrollHideToolbar> webtoonScrollHideToolbarNotifier =
    ValueNotifier<WebToonScrollHideToolbar>(WebToonScrollHideToolbar.off);

WebToonPageGap get currentWebToonPageGap => webtoonPageGapNotifier.value;

WebToonScrollHideToolbar get currentWebToonScrollHideToolbar =>
    webtoonScrollHideToolbarNotifier.value;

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

String webtoonPageGapName(WebToonPageGap gap) {
  switch (gap) {
    case WebToonPageGap.none:
      return '无（无缝）';
    case WebToonPageGap.small:
      return '小（8 dp）';
    case WebToonPageGap.medium:
      return '中（16 dp）';
    case WebToonPageGap.large:
      return '大（24 dp）';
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
