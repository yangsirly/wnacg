/// 多线程下载并发数

import 'package:flutter/material.dart';

import '../basic/commons.dart';
import '../basic/methods.dart';

late int _downloadThreadCount;
int get downloadThreadCount => _downloadThreadCount;
const _values = [1, 2, 3, 4, 5];

Future initDownloadThreadCount() async {
  _downloadThreadCount = await methods.getDownloadThread();
}

Widget downloadThreadCountSetting() {
  return StatefulBuilder(
    builder: (BuildContext context, void Function(void Function()) setState) {
      return ListTile(
        title: const Text("下载线程数"),
        subtitle: Text("$_downloadThreadCount"),
        onTap: () async {
          await chooseDownloadThread(context);
          setState(() {});
        },
      );
    },
  );
}

Future chooseDownloadThread(BuildContext context) async {
  int? value = await chooseListDialog(context, title: "选择下载线程数", values: _values);
  if (value != null) {
    await methods.setDownloadThread(value);
    _downloadThreadCount = value;
  }
}
