import 'package:flutter/material.dart';

import '../basic/methods.dart';
import 'enum_config_helper.dart';

const _propertyKey = "pager_view_mode";
const Key settingsPagerViewModeKey = ValueKey<String>(
  'settings_pager_view_mode',
);
PagerViewMode _value = PagerViewMode.info;
final ValueNotifier<int> currentPagerViewModeEvent = ValueNotifier<int>(0);

PagerViewMode get currentPagerViewMode => _value;

enum PagerViewMode { cover, info, titleInCover, titleAndCover }

Map<PagerViewMode, String> _nameMap = {
  PagerViewMode.cover: "封面",
  PagerViewMode.info: "详情",
  PagerViewMode.titleInCover: "标题叠在封面上",
  PagerViewMode.titleAndCover: "标题在封面下方",
};

String get currentPagerViewModeName => _nameMap[_value]!;

Future<void> choosePagerViewMode(BuildContext context) async {
  await chooseAndSaveEnumConfig<PagerViewMode>(
    context,
    title: "请选择展现形式",
    propertyKey: _propertyKey,
    values: PagerViewMode.values,
    labelBuilder: (value) => _nameMap[value]!,
    currentValue: _value,
    onlySaveOnChange: true,
    onSelected: (target) => _value = target,
    notify: () => currentPagerViewModeEvent.value++,
  );
}

Future<void> initPagerViewMode() async {
  _value = parseEnumValue(
    await methods.loadProperty(k: _propertyKey),
    PagerViewMode.values,
    PagerViewMode.info,
  );
}

Widget pagerViewModeSetting() {
  return EventSettingListTile(
    listenables: [currentPagerViewModeEvent],
    tileKey: settingsPagerViewModeKey,
    title: '视图模式',
    subtitleBuilder: () => currentPagerViewModeName,
    onTap: choosePagerViewMode,
  );
}
