import 'package:flutter/material.dart';

import '../basic/methods.dart';
import 'enum_config_helper.dart';

enum WebToonScrollMode { image, screen }

const _propertyName = "webtoonScrollMode";
late WebToonScrollMode _webToonScrollMode;

Future<void> initWebToonScrollMode() async {
  _webToonScrollMode = parseEnumValue(
    await methods.loadProperty(k: _propertyName),
    WebToonScrollMode.values,
    WebToonScrollMode.image,
  );
}

WebToonScrollMode get currentWebToonScrollMode => _webToonScrollMode;

String webToonScrollModeName(WebToonScrollMode mode) {
  switch (mode) {
    case WebToonScrollMode.image:
      return "按图片";
    case WebToonScrollMode.screen:
      return "按屏幕";
  }
}

Future<void> setWebToonScrollMode(WebToonScrollMode value) async {
  _webToonScrollMode = value;
  await methods.saveProperty(k: _propertyName, v: '$value');
}

Future<void> chooseWebToonScrollMode(BuildContext context) async {
  await chooseAndSaveEnumConfig<WebToonScrollMode>(
    context,
    title: "请选择连续滚动方式",
    propertyKey: _propertyName,
    values: WebToonScrollMode.values,
    labelBuilder: webToonScrollModeName,
    currentValue: _webToonScrollMode,
    onSelected: (target) => _webToonScrollMode = target,
  );
}
