/// 音量键翻页

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';

import '../basic/methods.dart';

const _propertyName = "volumeController";
const _invertPropertyName = "volumeControllerInvert";

final ValueNotifier<bool> volumeControllerNotifier = ValueNotifier<bool>(false);
final ValueNotifier<bool> volumeControllerInvertNotifier = ValueNotifier<bool>(
  false,
);

bool get volumeController => volumeControllerNotifier.value;
set volumeController(bool value) => volumeControllerNotifier.value = value;

bool get volumeControllerInvert => volumeControllerInvertNotifier.value;
set volumeControllerInvert(bool value) =>
    volumeControllerInvertNotifier.value = value;

Future<void> initVolumeController() async {
  volumeControllerNotifier.value =
      (await methods.loadProperty(k: _propertyName)) == "true";
  volumeControllerInvertNotifier.value =
      (await methods.loadProperty(k: _invertPropertyName)) == "true";
}

Future<void> setVolumeController(bool value) async {
  volumeControllerNotifier.value = value;
  await methods.saveProperty(k: _propertyName, v: "$value");
}

Future<void> setVolumeControllerInvert(bool value) async {
  volumeControllerInvertNotifier.value = value;
  await methods.saveProperty(k: _invertPropertyName, v: "$value");
}

Widget volumeControllerSetting() {
  if (defaultTargetPlatform == TargetPlatform.android) {
    return ValueListenableBuilder<bool>(
      valueListenable: volumeControllerNotifier,
      builder: (BuildContext context, bool enabled, Widget? child) {
        return SwitchListTile.adaptive(
          key: const ValueKey<String>('settings_volume_controller'),
          dense: true,
          title: const Text("阅读器音量键翻页"),
          value: enabled,
          onChanged: (target) async {
            await setVolumeController(target);
          },
        );
      },
    );
  }
  return Container();
}
