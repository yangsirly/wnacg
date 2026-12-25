import 'package:event/event.dart';
import 'package:flutter/material.dart';

import '../basic/methods.dart';

const _propertyName = "showViewedMark";
bool showViewedMark = false;
final Event showViewedMarkEvent = Event();

Future<void> initShowViewedMark() async {
  final next = (await methods.loadProperty(k: _propertyName)) == "true";
  final changed = next != showViewedMark;
  showViewedMark = next;
  if (changed) {
    showViewedMarkEvent.broadcast();
  }
}

Widget showViewedMarkSetting() {
  return StatefulBuilder(
    builder: (BuildContext context, void Function(void Function()) setState) {
      return SwitchListTile.adaptive(
        dense: true,
        title: const Text("显示看过标识"),
        value: showViewedMark,
        onChanged: (target) async {
          await methods.saveProperty(k: _propertyName, v: "$target");
          showViewedMark = target;
          showViewedMarkEvent.broadcast();
          if (context.mounted) {
            setState(() {});
          }
        },
      );
    },
  );
}
