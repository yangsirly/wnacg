// AppOrientation.dart

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:wnacg/basic/methods.dart';

import '../basic/commons.dart';

const _propertyName = "appOrientation";

final ValueNotifier<AppOrientation> appOrientationNotifier =
    ValueNotifier<AppOrientation>(AppOrientation.normal);

enum AppOrientation { normal, landscape, portrait }

String appOrientationName(AppOrientation type) {
  switch (type) {
    case AppOrientation.normal:
      return "正常";
    case AppOrientation.landscape:
      return "横屏";
    case AppOrientation.portrait:
      return "竖屏";
  }
}

Future initAppOrientation() async {
  var v = await methods.loadProperty(k: _propertyName);
  if (v.isEmpty) {
    appOrientationNotifier.value = AppOrientation.normal;
  } else {
    appOrientationNotifier.value = _fromString(v);
  }
  _set();
}

AppOrientation _fromString(String valueForm) {
  for (var value in AppOrientation.values) {
    if (value.toString() == valueForm) {
      return value;
    }
  }
  return AppOrientation.values.first;
}

AppOrientation get currentAppOrientation => appOrientationNotifier.value;

Future<void> setAppOrientation(AppOrientation value) async {
  await methods.saveProperty(k: _propertyName, v: "$value");
  appOrientationNotifier.value = value;
  _set();
}

Future chooseAppOrientation(BuildContext context) async {
  final Map<String, AppOrientation> map = {};
  for (var element in AppOrientation.values) {
    map[appOrientationName(element)] = element;
  }
  final newAppOrientation = await chooseMapDialog(
    context,
    values: map,
    title: "请选择APP方向",
  );
  if (newAppOrientation != null) {
    await setAppOrientation(newAppOrientation);
  }
}

Widget appOrientationWidget() {
  if (defaultTargetPlatform != TargetPlatform.android &&
      defaultTargetPlatform != TargetPlatform.iOS) {
    return const SizedBox.shrink();
  }
  return ValueListenableBuilder<AppOrientation>(
    valueListenable: appOrientationNotifier,
    builder: (BuildContext context, AppOrientation orientation, Widget? child) {
      return ListTile(
        key: const ValueKey<String>('settings_app_orientation'),
        title: const Text("APP方向"),
        subtitle: Text(appOrientationName(orientation)),
        onTap: () async {
          await chooseAppOrientation(context);
        },
      );
    },
  );
}

void _set() {
  if (defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS) {
    switch (appOrientationNotifier.value) {
      case AppOrientation.normal:
        SystemChrome.setPreferredOrientations([]);
        break;
      case AppOrientation.landscape:
        SystemChrome.setPreferredOrientations([
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]);
        break;
      case AppOrientation.portrait:
        SystemChrome.setPreferredOrientations([
          DeviceOrientation.portraitUp,
          DeviceOrientation.portraitDown,
        ]);
        break;
    }
  }
}
