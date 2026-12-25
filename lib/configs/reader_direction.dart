import 'package:flutter/material.dart';

import '../basic/commons.dart';
import '../basic/methods.dart';
import 'enum_config_helper.dart';

enum ReaderDirection { topToBottom, leftToRight, rightToLeft }

const readerDirectionPropertyName = "readerDirection";
final ValueNotifier<ReaderDirection> readerDirectionNotifier =
    ValueNotifier<ReaderDirection>(ReaderDirection.topToBottom);

Future<void> initReaderDirection() async {
  readerDirectionNotifier.value = await loadStoredReaderDirection();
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

ReaderDirection get currentReaderDirection => readerDirectionNotifier.value;

Future<void> setReaderDirection(ReaderDirection direction) async {
  await methods.saveProperty(k: readerDirectionPropertyName, v: "$direction");
  readerDirectionNotifier.value = direction;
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
    currentValue: currentValue ?? readerDirectionNotifier.value,
  );
}

Future<void> chooseReaderDirection(BuildContext context) async {
  await chooseAndSaveEnumConfig<ReaderDirection>(
    context,
    title: "请选择阅读器方向",
    propertyKey: readerDirectionPropertyName,
    values: ReaderDirection.values,
    labelBuilder: (element) => readerDirectionName(element, context),
    currentValue: readerDirectionNotifier.value,
    onSelected: (target) => readerDirectionNotifier.value = target,
  );
}

const Key settingsReaderDirectionKey = ValueKey<String>(
  'settings_reader_direction',
);

Widget readerDirectionSetting() {
  return ValueListenableBuilder<ReaderDirection>(
    valueListenable: readerDirectionNotifier,
    builder: (BuildContext context, ReaderDirection direction, Widget? child) {
      return ListTile(
        key: settingsReaderDirectionKey,
        title: const Text('阅读方向'),
        subtitle: Text(readerDirectionName(direction, context)),
        onTap: () => chooseReaderDirection(context),
      );
    },
  );
}
