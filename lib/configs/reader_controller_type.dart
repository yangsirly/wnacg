/// 全屏操作
library;

import 'package:flutter/material.dart';

import '../basic/methods.dart';
import 'enum_config_helper.dart';

enum ReaderControllerType {
  touchOnce,
  controller,
  touchDouble,
  touchDoubleOnceNext,
  threeArea,
}

const Map<ReaderControllerType, String> _readerControllerTypeNames = {
  ReaderControllerType.touchOnce: "点击屏幕一次全屏",
  ReaderControllerType.controller: "使用控制器全屏",
  ReaderControllerType.touchDouble: "双击屏幕全屏",
  ReaderControllerType.touchDoubleOnceNext: "双击屏幕全屏 + 单击屏幕下一页",
  ReaderControllerType.threeArea: "将屏幕划分成三个区域 (上一页, 下一页, 全屏)",
};

const _defaultController = ReaderControllerType.touchOnce;
const _propertyName = "reader_controller_type";
late ReaderControllerType _readerControllerType;

Future<void> initReaderControllerType() async {
  _readerControllerType = parseEnumValue(
    await methods.loadProperty(k: _propertyName),
    ReaderControllerType.values,
    _defaultController,
  );
}

ReaderControllerType get currentReaderControllerType => _readerControllerType;

String currentReaderControllerTypeName() {
  return _readerControllerTypeNames[_readerControllerType] ?? '';
}

Future<void> chooseReaderControllerType(BuildContext context) async {
  await chooseAndSaveEnumConfig<ReaderControllerType>(
    context,
    title: "选择操控方式",
    propertyKey: _propertyName,
    values: ReaderControllerType.values,
    labelBuilder: (value) => _readerControllerTypeNames[value]!,
    currentValue: _readerControllerType,
    onSelected: (target) => _readerControllerType = target,
  );
}
