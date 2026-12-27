import 'package:flutter/material.dart';

import '../basic/methods.dart';
import 'enum_config_helper.dart';

enum FullScreenPageNumberPosition { topLeft, bottomLeft, topRight, bottomRight }

const _showPropertyName = "full_screen_show_page_number";
const _showClockPropertyName = "full_screen_show_clock";
const _showBatteryPropertyName = "full_screen_show_battery";
const _positionPropertyName = "full_screen_page_number_position";

const _positionNames = {
  FullScreenPageNumberPosition.topLeft: '左上',
  FullScreenPageNumberPosition.bottomLeft: '左下',
  FullScreenPageNumberPosition.topRight: '右上',
  FullScreenPageNumberPosition.bottomRight: '右下',
};

late bool fullScreenShowPageNumber;
bool fullScreenShowClock = false;
bool fullScreenShowBattery = false;
late FullScreenPageNumberPosition fullScreenPageNumberPosition;

final ValueNotifier<int> fullScreenStatusConfigVersion = ValueNotifier<int>(0);

bool get fullScreenHasAnyStatusIndicator =>
    fullScreenShowPageNumber || fullScreenShowClock || fullScreenShowBattery;

Future<void> initFullScreenPageNumber() async {
  fullScreenShowPageNumber =
      (await methods.loadProperty(k: _showPropertyName)) == "true";
  fullScreenShowClock =
      (await methods.loadProperty(k: _showClockPropertyName)) == "true";
  fullScreenShowBattery =
      (await methods.loadProperty(k: _showBatteryPropertyName)) == "true";
  fullScreenPageNumberPosition = parseEnumValue(
    await methods.loadProperty(k: _positionPropertyName),
    FullScreenPageNumberPosition.values,
    FullScreenPageNumberPosition.bottomRight,
  );
  fullScreenStatusConfigVersion.value++;
}

String get fullScreenPageNumberPositionName =>
    _positionNames[fullScreenPageNumberPosition] ?? "";

Future<void> setFullScreenShowPageNumber(bool value) async {
  await methods.saveProperty(k: _showPropertyName, v: "$value");
  fullScreenShowPageNumber = value;
  fullScreenStatusConfigVersion.value++;
}

Future<void> setFullScreenShowClock(bool value) async {
  await methods.saveProperty(k: _showClockPropertyName, v: "$value");
  fullScreenShowClock = value;
  fullScreenStatusConfigVersion.value++;
}

Future<void> setFullScreenShowBattery(bool value) async {
  await methods.saveProperty(k: _showBatteryPropertyName, v: "$value");
  fullScreenShowBattery = value;
  fullScreenStatusConfigVersion.value++;
}

Future<void> chooseFullScreenPageNumberPosition(BuildContext context) async {
  await chooseAndSaveEnumConfig<FullScreenPageNumberPosition>(
    context,
    title: "全屏页数位置",
    propertyKey: _positionPropertyName,
    values: _positionNames.keys,
    labelBuilder: (value) => _positionNames[value]!,
    currentValue: fullScreenPageNumberPosition,
    onSelected: (target) {
      fullScreenPageNumberPosition = target;
      fullScreenStatusConfigVersion.value++;
    },
  );
}

Widget fullScreenPageNumberSetting() {
  return StatefulBuilder(
    builder: (BuildContext context, void Function(void Function()) setState) {
      return Column(
        children: [
          SwitchListTile.adaptive(
            dense: true,
            title: const Text("全屏时仍然显示页数"),
            value: fullScreenShowPageNumber,
            onChanged: (target) async {
              await setFullScreenShowPageNumber(target);
              if (context.mounted) {
                setState(() {});
              }
            },
          ),
          SwitchListTile.adaptive(
            key: const ValueKey<String>('settings_full_screen_show_clock'),
            dense: true,
            title: const Text("全屏时显示时间"),
            value: fullScreenShowClock,
            onChanged: (target) async {
              await setFullScreenShowClock(target);
              if (context.mounted) {
                setState(() {});
              }
            },
          ),
          SwitchListTile.adaptive(
            key: const ValueKey<String>('settings_full_screen_show_battery'),
            dense: true,
            title: const Text("全屏时显示电量"),
            value: fullScreenShowBattery,
            onChanged: (target) async {
              await setFullScreenShowBattery(target);
              if (context.mounted) {
                setState(() {});
              }
            },
          ),
          if (fullScreenHasAnyStatusIndicator)
            ListTile(
              key: const ValueKey<String>('settings_full_screen_position'),
              title: const Text("全屏时显示页数位置"),
              subtitle: Text(fullScreenPageNumberPositionName),
              onTap: () async {
                await chooseFullScreenPageNumberPosition(context);
                if (context.mounted) {
                  setState(() {});
                }
              },
            ),
        ],
      );
    },
  );
}
