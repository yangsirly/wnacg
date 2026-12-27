/// 多线程下载并发数

import 'package:flutter/material.dart';

import '../basic/commons.dart';
import '../basic/methods.dart';

late int _downloadThreadCount;
int get downloadThreadCount => _downloadThreadCount;
const _values = [1, 2, 3, 4, 5];

Future<void> initDownloadThreadCount() async {
  _downloadThreadCount = await methods.getDownloadThread();
}

Future<void> chooseDownloadThread(BuildContext context) async {
  int? value = await chooseListDialog(
    context,
    title: "选择下载线程数",
    values: _values,
    currentValue: _downloadThreadCount,
  );
  if (value != null) {
    await methods.setDownloadThread(value);
    _downloadThreadCount = value;
  }
}
