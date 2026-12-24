import 'package:flutter/material.dart';

import '../basic/methods.dart';
import 'enum_config_helper.dart';

enum ReaderSliderPosition { bottom, right, left }

const _positionNames = {
  ReaderSliderPosition.bottom: '下方',
  ReaderSliderPosition.right: '右侧',
  ReaderSliderPosition.left: '左侧',
};

const _propertyName = "reader_slider_position";
late ReaderSliderPosition _readerSliderPosition;

Future initReaderSliderPosition() async {
  _readerSliderPosition = parseEnumValue(
    await methods.loadProperty(k: _propertyName),
    ReaderSliderPosition.values,
    ReaderSliderPosition.bottom,
  );
}

ReaderSliderPosition get currentReaderSliderPosition => _readerSliderPosition;

String get currentReaderSliderPositionName =>
    _positionNames[_readerSliderPosition] ?? "";

Future<void> chooseReaderSliderPosition(BuildContext context) async {
  await chooseAndSaveEnumConfig<ReaderSliderPosition>(
    context,
    title: "选择滑动条位置",
    propertyKey: _propertyName,
    values: _positionNames.keys,
    labelBuilder: (value) => _positionNames[value]!,
    currentValue: _readerSliderPosition,
    onSelected: (target) => _readerSliderPosition = target,
  );
}
