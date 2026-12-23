import 'package:flutter/material.dart';

import '../basic/commons.dart';
import '../basic/methods.dart';

enum ReaderDirection {
  topToBottom,
  leftToRight,
  rightToLeft,
}

const readerDirectionPropertyName = "readerDirection";
ReaderDirection _readerDirection = ReaderDirection.topToBottom;

Future<void> initReaderDirection() async {
  _readerDirection = await loadStoredReaderDirection();
}

ReaderDirection? tryParseReaderDirection(String valueForm) {
  for (var value in ReaderDirection.values) {
    if (value.toString() == valueForm) {
      return value;
    }
  }
  return null;
}

ReaderDirection parseReaderDirection(String valueForm) {
  return tryParseReaderDirection(valueForm) ?? ReaderDirection.values.first;
}

Future<ReaderDirection> loadStoredReaderDirection() async {
  return parseReaderDirection(
    await methods.loadProperty(k: readerDirectionPropertyName),
  );
}

ReaderDirection get currentReaderDirection => _readerDirection;

Future<void> setReaderDirection(ReaderDirection direction) async {
  await methods.saveProperty(
    k: readerDirectionPropertyName,
    v: "$direction",
  );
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

Future<ReaderDirection?> pickReaderDirection(BuildContext context) {
  final Map<String, ReaderDirection> map = {};
  for (var element in ReaderDirection.values) {
    map[readerDirectionName(element, context)] = element;
  }
  return chooseMapDialog(
    context,
    title: "请选择阅读器方向",
    values: map,
  );
}

Future<void> chooseReaderDirection(BuildContext context) async {
  final newReaderDirection = await pickReaderDirection(context);
  if (newReaderDirection != null) {
    await setReaderDirection(newReaderDirection);
  }
}
