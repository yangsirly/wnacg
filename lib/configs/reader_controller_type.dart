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

final ValueNotifier<ReaderControllerType> readerControllerTypeNotifier =
    ValueNotifier<ReaderControllerType>(_defaultController);

Future<void> initReaderControllerType() async {
  readerControllerTypeNotifier.value = parseEnumValue(
    await methods.loadProperty(k: _propertyName),
    ReaderControllerType.values,
    _defaultController,
  );
}

ReaderControllerType get currentReaderControllerType =>
    readerControllerTypeNotifier.value;

String readerControllerTypeName(ReaderControllerType type) {
  return _readerControllerTypeNames[type] ?? '';
}

String currentReaderControllerTypeName() {
  return readerControllerTypeName(currentReaderControllerType);
}

Future<void> setReaderControllerType(ReaderControllerType type) async {
  readerControllerTypeNotifier.value = type;
  await methods.saveProperty(k: _propertyName, v: '$type');
}

Future<void> chooseReaderControllerType(BuildContext context) async {
  await chooseAndSaveEnumConfig<ReaderControllerType>(
    context,
    title: "选择操控方式",
    propertyKey: _propertyName,
    values: ReaderControllerType.values,
    labelBuilder: (value) => _readerControllerTypeNames[value]!,
    currentValue: currentReaderControllerType,
    onSelected: (target) => readerControllerTypeNotifier.value = target,
  );
}

Widget readerControllerTypeSetting() {
  return ValueListenableBuilder<ReaderControllerType>(
    valueListenable: readerControllerTypeNotifier,
    builder: (BuildContext context, ReaderControllerType type, Widget? _) {
      return ListTile(
        key: const ValueKey<String>('settings_reader_controller_type'),
        title: const Text('控制器'),
        subtitle: Text(readerControllerTypeName(type)),
        onTap: () => chooseReaderControllerType(context),
      );
    },
  );
}

void resetReaderControllerTypeForTest() {
  readerControllerTypeNotifier.value = _defaultController;
}
