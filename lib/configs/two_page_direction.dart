import 'package:flutter/material.dart';

import '../basic/methods.dart';
import 'enum_config_helper.dart';

enum TwoPageDirection { leftToRight, rightToLeft }

const _propertyName = "twoPageDirection";
late TwoPageDirection _twoPageDirection;

Future<void> initTwoPageDirection() async {
  _twoPageDirection = parseEnumValue(
    await methods.loadProperty(k: _propertyName),
    TwoPageDirection.values,
    TwoPageDirection.leftToRight,
  );
}

TwoPageDirection get currentTwoPageDirection => _twoPageDirection;

String twoPageDirectionName(TwoPageDirection direction) {
  switch (direction) {
    case TwoPageDirection.leftToRight:
      return "从左到右";
    case TwoPageDirection.rightToLeft:
      return "从右到左";
  }
}

Future<void> setTwoPageDirection(TwoPageDirection value) async {
  _twoPageDirection = value;
  await methods.saveProperty(k: _propertyName, v: '$value');
}

Future<void> chooseTwoPageDirection(BuildContext context) async {
  await chooseAndSaveEnumConfig<TwoPageDirection>(
    context,
    title: "请选择双页方向",
    propertyKey: _propertyName,
    values: TwoPageDirection.values,
    labelBuilder: twoPageDirectionName,
    currentValue: _twoPageDirection,
    onSelected: (target) => _twoPageDirection = target,
  );
}
