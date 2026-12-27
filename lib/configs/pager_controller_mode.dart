import 'package:flutter/material.dart';

import '../basic/methods.dart';
import 'enum_config_helper.dart';

const _propertyKey = "pager_controller_mode";
const Key settingsPagerControllerModeKey = ValueKey<String>(
  'settings_pager_controller_mode',
);
PagerControllerMode _value = PagerControllerMode.stream;
final ValueNotifier<int> currentPagerControllerModeEvent = ValueNotifier<int>(
  0,
);

PagerControllerMode get currentPagerControllerMode => _value;

enum PagerControllerMode { stream, pager }

Map<PagerControllerMode, String> _nameMap = {
  PagerControllerMode.stream: "流式",
  PagerControllerMode.pager: "分页器",
};

String get currentPagerControllerModeName => _nameMap[_value]!;

Future<void> choosePagerControllerMode(BuildContext context) async {
  await chooseAndSaveEnumConfig<PagerControllerMode>(
    context,
    title: "请选择分页模式",
    propertyKey: _propertyKey,
    values: PagerControllerMode.values,
    labelBuilder: (value) => _nameMap[value]!,
    currentValue: _value,
    onlySaveOnChange: true,
    onSelected: (target) => _value = target,
    notify: () => currentPagerControllerModeEvent.value++,
  );
}

Future<void> initPagerControllerMode() async {
  _value = parseEnumValue(
    await methods.loadProperty(k: _propertyKey),
    PagerControllerMode.values,
    PagerControllerMode.stream,
  );
}

Widget pagerControllerModeSetting() {
  return EventSettingListTile(
    listenables: [currentPagerControllerModeEvent],
    tileKey: settingsPagerControllerModeKey,
    title: '翻页模式',
    subtitleBuilder: () => currentPagerControllerModeName,
    onTap: choosePagerControllerMode,
  );
}
