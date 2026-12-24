import 'package:event/event.dart';
import 'package:flutter/material.dart';

import '../basic/commons.dart';
import '../basic/methods.dart';
import 'enum_config_helper.dart';
import 'pager_view_mode.dart';

const _propertyName = "pager_column_number";
const Key settingsPagerColumnNumberKey = ValueKey<String>(
  'settings_pager_column_number',
);
const _columnChoices = <int>[1, 2, 3];
int _pagerColumnNumber = _columnChoices.last;

int get pagerColumnNumber => _pagerColumnNumber;
final pageColumnEvent = Event();

Future initPagerColumnCount() async {
  final saved = await methods.loadProperty(k: _propertyName);
  _pagerColumnNumber = normalizePagerColumnNumber(saved);
}

int normalizePagerColumnNumber(String value) =>
    (int.tryParse(value.trim()) ?? _columnChoices.last)
        .clamp(_columnChoices.first, _columnChoices.last)
        .toInt();

Future choosePagerColumnCount(BuildContext context) async {
  final choose = await chooseListDialog(
    context,
    title: "分页每行漫画数",
    values: _columnChoices,
    currentValue: _pagerColumnNumber,
  );
  if (choose != null) {
    await methods.saveProperty(k: _propertyName, v: choose.toString());
    _pagerColumnNumber = choose;
    pageColumnEvent.broadcast();
  }
}

Widget pagerColumnNumberSetting() {
  return EventSettingListTile(
    events: [pageColumnEvent, currentPagerViewModeEvent],
    tileKey: settingsPagerColumnNumberKey,
    title: '每行列数',
    enabledBuilder: () => currentPagerViewMode != PagerViewMode.info,
    subtitleBuilder: () => currentPagerViewMode == PagerViewMode.info
        ? '详情模式固定单列（网格模式可选 1-3 列）'
        : '$pagerColumnNumber 列',
    onTap: choosePagerColumnCount,
  );
}
