import 'package:flutter/material.dart';

import '../basic/commons.dart';
import '../basic/methods.dart';
import 'enum_config_helper.dart';

enum ReaderDirection { topToBottom, leftToRight, rightToLeft }

const readerDirectionPropertyName = "readerDirection";
ReaderDirection _readerDirection = ReaderDirection.topToBottom;

Future<void> initReaderDirection() async {
  _readerDirection = await loadStoredReaderDirection();
}

ReaderDirection? tryParseReaderDirection(String valueForm) {
  return tryParseEnumValue(valueForm, ReaderDirection.values);
}

ReaderDirection parseReaderDirection(String valueForm) {
  return parseEnumValue(
    valueForm,
    ReaderDirection.values,
    ReaderDirection.values.first,
  );
}

Future<ReaderDirection> loadStoredReaderDirection() async {
  return parseReaderDirection(
    await methods.loadProperty(k: readerDirectionPropertyName),
  );
}

ReaderDirection get currentReaderDirection => _readerDirection;

Future<void> setReaderDirection(ReaderDirection direction) async {
  await methods.saveProperty(k: readerDirectionPropertyName, v: "$direction");
  _readerDirection = direction;
}

String readerDirectionName(ReaderDirection direction, BuildContext context) {
  switch (direction) {
    case ReaderDirection.topToBottom:
      return "从上到下";
    case ReaderDirection.leftToRight:
      return "从左到右";
    case ReaderDirection.rightToLeft:
      return "从右到左";
  }
}

Future<ReaderDirection?> pickReaderDirection(
  BuildContext context, {
  ReaderDirection? currentValue,
}) {
  final Map<String, ReaderDirection> map = {};
  for (var element in ReaderDirection.values) {
    map[readerDirectionName(element, context)] = element;
  }
  return chooseMapDialog(
    context,
    title: "请选择阅读器方向",
    values: map,
    currentValue: currentValue ?? _readerDirection,
  );
}

Future<void> chooseReaderDirection(BuildContext context) async {
  await chooseAndSaveEnumConfig<ReaderDirection>(
    context,
    title: "请选择阅读器方向",
    propertyKey: readerDirectionPropertyName,
    values: ReaderDirection.values,
    labelBuilder: (element) => readerDirectionName(element, context),
    currentValue: _readerDirection,
    onSelected: (target) => _readerDirection = target,
  );
}
