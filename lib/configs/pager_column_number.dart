import 'package:flutter/material.dart';

import '../basic/commons.dart';
import '../basic/methods.dart';
import 'enum_config_helper.dart';
import 'pager_view_mode.dart';

const _propertyName = "pager_column_number";
const Key settingsPagerColumnNumberKey = ValueKey<String>(
  'settings_pager_column_number',
);
const int pagerColumnNumberAuto = 0;
const List<int> pagerColumnManualChoices = <int>[1, 2, 3, 4, 5, 6];
const double _kAutoColumnTargetCardWidth = 170.0;
const int _kAutoColumnMin = 2;
const int _kAutoColumnMax = 6;
int _pagerColumnNumber = pagerColumnNumberAuto;

int get pagerColumnNumber => _pagerColumnNumber;
bool get isPagerColumnNumberAuto => _pagerColumnNumber == pagerColumnNumberAuto;
final ValueNotifier<int> pageColumnEvent = ValueNotifier<int>(0);

Future<void> initPagerColumnCount() async {
  final saved = await methods.loadProperty(k: _propertyName);
  _pagerColumnNumber = normalizePagerColumnNumber(saved);
}

int normalizePagerColumnNumber(String value) {
  final trimmed = value.trim().toLowerCase();
  if (trimmed.isEmpty || trimmed == 'auto' || trimmed == '0') {
    return pagerColumnNumberAuto;
  }
  final parsed = int.tryParse(trimmed);
  if (parsed == null || parsed <= 0) {
    return pagerColumnNumberAuto;
  }
  return parsed
      .clamp(pagerColumnManualChoices.first, pagerColumnManualChoices.last)
      .toInt();
}

int resolvePagerColumnCount(double availableWidth, {int? configuredColumns}) {
  final configured = configuredColumns ?? _pagerColumnNumber;
  if (configured > 0) {
    return configured
        .clamp(pagerColumnManualChoices.first, pagerColumnManualChoices.last)
        .toInt();
  }
  if (!availableWidth.isFinite || availableWidth <= 0) {
    return 3;
  }
  return (availableWidth / _kAutoColumnTargetCardWidth)
      .round()
      .clamp(_kAutoColumnMin, _kAutoColumnMax)
      .toInt();
}

String pagerColumnNumberLabel([int? value]) {
  final count = value ?? _pagerColumnNumber;
  if (count <= pagerColumnNumberAuto) {
    return '自动';
  }
  return '$count 列';
}

Future<void> choosePagerColumnCount(BuildContext context) async {
  final choose = await chooseMapDialog<int>(
    context,
    title: "分页每行漫画数",
    values: <String, int>{
      '自动': pagerColumnNumberAuto,
      for (final count in pagerColumnManualChoices) '$count 列': count,
    },
    currentValue: _pagerColumnNumber,
  );
  if (choose != null) {
    await methods.saveProperty(k: _propertyName, v: choose.toString());
    _pagerColumnNumber = choose;
    pageColumnEvent.value++;
  }
}

Widget pagerColumnNumberSetting() {
  return EventSettingListTile(
    listenables: [pageColumnEvent, currentPagerViewModeEvent],
    tileKey: settingsPagerColumnNumberKey,
    title: '每行列数',
    enabledBuilder: () => currentPagerViewMode != PagerViewMode.info,
    subtitleBuilder: () => currentPagerViewMode == PagerViewMode.info
        ? '详情模式固定单列（网格模式支持自动或 1-6 列）'
        : pagerColumnNumberLabel(),
    onTap: choosePagerColumnCount,
  );
}
