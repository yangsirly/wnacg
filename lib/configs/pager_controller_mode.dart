import 'package:event/event.dart';
import 'package:flutter/material.dart';

import '../basic/methods.dart';
import 'enum_config_helper.dart';

const _propertyKey = "pager_controller_mode";
const Key settingsPagerControllerModeKey = ValueKey<String>(
  'settings_pager_controller_mode',
);
PagerControllerMode _value = PagerControllerMode.stream;
final currentPagerControllerModeEvent = Event();

PagerControllerMode get currentPagerControllerMode => _value;

enum PagerControllerMode { stream, pager }

Map<PagerControllerMode, String> _nameMap = {
  PagerControllerMode.stream: "流式",
  PagerControllerMode.pager: "分页器",
};

String get currentPagerControllerModeName => _nameMap[_value]!;

Future choosePagerControllerMode(BuildContext context) async {
  await chooseAndSaveEnumConfig<PagerControllerMode>(
    context,
    title: "请选择分页模式",
    propertyKey: _propertyKey,
    values: PagerControllerMode.values,
    labelBuilder: (value) => _nameMap[value]!,
    currentValue: _value,
    onlySaveOnChange: true,
    onSelected: (target) => _value = target,
    event: currentPagerControllerModeEvent,
  );
}

Future initPagerControllerMode() async {
  _value = parseEnumValue(
    await methods.loadProperty(k: _propertyKey),
    PagerControllerMode.values,
    PagerControllerMode.stream,
  );
}

Widget pagerControllerModeSetting() {
  return EventSettingListTile(
    events: [currentPagerControllerModeEvent],
    tileKey: settingsPagerControllerModeKey,
    title: '翻页模式',
    subtitleBuilder: () => currentPagerControllerModeName,
    onTap: choosePagerControllerMode,
  );
}
