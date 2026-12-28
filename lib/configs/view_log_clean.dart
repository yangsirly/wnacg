import 'package:flutter/material.dart';
import '../basic/commons.dart';
import '../basic/methods.dart';

const _propertyName = "viewLog_clean";
const int _neverViewLogCleanMs = 0;
const int _defaultViewLogCleanMs = 1000 * 3600 * 24 * 30;
late String viewLogClean;

Map<String, String> _nameMap(BuildContext context) => {
  (1000 * 3600 * 24 * 7).toString(): "一周",
  (1000 * 3600 * 24 * 30).toString(): "一月",
  (1000 * 3600 * 24 * 30 * 12).toString(): "一年",
  "$_neverViewLogCleanMs": "永久保留",
};

int _parseViewLogCleanMs(String raw) {
  final parsed = int.tryParse(raw.trim());
  if (parsed == null || parsed < 0) {
    return _defaultViewLogCleanMs;
  }
  return parsed;
}

Future<void> reloadViewLogCleanConfig() async {
  final saved = await methods.loadProperty(k: _propertyName);
  viewLogClean = "${_parseViewLogCleanMs(saved)}";
}

Future<void> initViewLogClean() async {
  await reloadViewLogCleanConfig();
  final retentionMs = _parseViewLogCleanMs(viewLogClean);
  if (retentionMs <= 0) {
    return;
  }
  await methods.autoClearViewLog(time: retentionMs);
}

String viewLogCleanName(BuildContext context) {
  return _nameMap(context)[viewLogClean] ?? "-";
}

Future<void> chooseViewLogClean(BuildContext context) async {
  String? choose = await chooseMapDialog(
    context,
    title: "阅读记录保存时长",
    values: _nameMap(context).map((key, value) => MapEntry(value, key)),
    currentValue: viewLogClean,
  );
  if (choose != null) {
    await methods.saveProperty(k: _propertyName, v: choose);
    viewLogClean = choose;
  }
}

Widget viewLogCleanSetting() {
  return StatefulBuilder(
    builder: (BuildContext context, void Function(void Function()) setState) {
      return ListTile(
        title: const Text("阅读记录保存时长"),
        subtitle: Text(viewLogCleanName(context)),
        onTap: () async {
          await chooseViewLogClean(context);
          setState(() {});
        },
      );
    },
  );
}
