import 'package:flutter/foundation.dart' show visibleForTesting;

import '../basic/methods.dart';

int _androidVersion = 0;

@visibleForTesting
int? debugAndroidVersionOverride;

int get androidVersion => debugAndroidVersionOverride ?? _androidVersion;

Future<void> initAndroidVersion() async {
  _androidVersion = await methods.androidGetVersion();
}
