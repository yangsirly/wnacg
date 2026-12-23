/// 音量键翻页

import '../basic/methods.dart';

const _propertyName = "noReaderAnime";
late bool noReaderAnime;

Future<void> initNoReaderAnime() async {
  noReaderAnime = (await methods.loadProperty(k: _propertyName)) == "true";
}

Future<void> setNoReaderAnime(bool value) async {
  noReaderAnime = value;
  await methods.saveProperty(k: _propertyName, v: "$value");
}
