import 'package:flutter/material.dart';

import '../basic/methods.dart';
import 'enum_config_helper.dart';

const String numericSearchSourcePropertyKey = 'numeric_search_source';
const Key settingsNumericSearchSourceKey = ValueKey<String>(
  'settings_numeric_search_source',
);

enum NumericSearchSource { wnacgOnly, jmOnly, both }

const Map<NumericSearchSource, String> _nameMap = {
  NumericSearchSource.wnacgOnly: '仅 WNACG',
  NumericSearchSource.jmOnly: 'JM 标题转搜 WNACG',
  NumericSearchSource.both: '两者（数字也查 JM，自动转搜标题）',
};

NumericSearchSource _value = NumericSearchSource.both;
final ValueNotifier<int> numericSearchSourceEvent = ValueNotifier<int>(0);

NumericSearchSource get numericSearchSource => _value;

String get numericSearchSourceName => _nameMap[_value]!;

Map<NumericSearchSource, String> get numericSearchSourceLabels => _nameMap;

Future<void> setNumericSearchSource(NumericSearchSource target) async {
  await methods.saveProperty(k: numericSearchSourcePropertyKey, v: '$target');
  if (_value != target) {
    _value = target;
    numericSearchSourceEvent.value++;
  }
}

Future<void> chooseNumericSearchSource(BuildContext context) async {
  await chooseAndSaveEnumConfig<NumericSearchSource>(
    context,
    title: '请选择纯数字搜索来源',
    propertyKey: numericSearchSourcePropertyKey,
    values: NumericSearchSource.values,
    labelBuilder: (value) => _nameMap[value]!,
    currentValue: _value,
    onlySaveOnChange: true,
    onSelected: (target) => _value = target,
    notify: () => numericSearchSourceEvent.value++,
  );
}

NumericSearchSource parseNumericSearchSource(String raw) {
  return parseEnumValue(
    raw,
    NumericSearchSource.values,
    NumericSearchSource.both,
  );
}

Future<void> initNumericSearchSource() async {
  final next = parseNumericSearchSource(
    await methods.loadProperty(k: numericSearchSourcePropertyKey),
  );
  if (_value != next) {
    _value = next;
    numericSearchSourceEvent.value++;
  }
}

Widget numericSearchSourceSetting() {
  return EventSettingListTile(
    listenables: [numericSearchSourceEvent],
    tileKey: settingsNumericSearchSourceKey,
    title: '纯数字搜索来源',
    subtitleBuilder: () => numericSearchSourceName,
    onTap: chooseNumericSearchSource,
  );
}
