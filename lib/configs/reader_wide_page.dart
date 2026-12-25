import 'package:flutter/material.dart';

import '../basic/methods.dart';

const String readerSplitWidePagesProperty = 'readerSplitWidePages';
const String readerInvertWidePageSplitProperty = 'readerInvertWidePageSplit';
const String readerRotateWidePagesProperty = 'readerRotateWidePages';

final ValueNotifier<bool> readerSplitWidePages = ValueNotifier<bool>(false);
final ValueNotifier<bool> readerInvertWidePageSplit = ValueNotifier<bool>(
  false,
);
final ValueNotifier<bool> readerRotateWidePages = ValueNotifier<bool>(false);

Future<void>? _widePageLoadFuture;
int _splitRevision = 0;
int _invertRevision = 0;
int _rotateRevision = 0;

Future<void> initReaderWidePageConfig() =>
    _widePageLoadFuture = _loadReaderWidePageConfig();

Future<void> loadReaderWidePageConfig() =>
    _widePageLoadFuture ??= _loadReaderWidePageConfig();

Future<void> reloadReaderWidePageConfig() {
  _widePageLoadFuture = null;
  return loadReaderWidePageConfig();
}

Future<void> _loadReaderWidePageConfig() async {
  final splitRev = _splitRevision;
  final invertRev = _invertRevision;
  final rotateRev = _rotateRevision;
  try {
    final split =
        await methods.loadProperty(k: readerSplitWidePagesProperty) == 'true';
    final invert =
        await methods.loadProperty(k: readerInvertWidePageSplitProperty) ==
        'true';
    final rotate =
        await methods.loadProperty(k: readerRotateWidePagesProperty) == 'true';
    if (splitRev == _splitRevision) {
      readerSplitWidePages.value = split;
    }
    if (invertRev == _invertRevision) {
      readerInvertWidePageSplit.value = invert;
    }
    if (rotateRev == _rotateRevision) {
      readerRotateWidePages.value = rotate;
    }
  } catch (_) {
    if (splitRev == _splitRevision) {
      readerSplitWidePages.value = false;
    }
    if (invertRev == _invertRevision) {
      readerInvertWidePageSplit.value = false;
    }
    if (rotateRev == _rotateRevision) {
      readerRotateWidePages.value = false;
    }
  }
}

Future<void> setReaderSplitWidePages(bool enabled) async {
  final previous = readerSplitWidePages.value;
  final revision = ++_splitRevision;
  readerSplitWidePages.value = enabled;
  try {
    await methods.saveProperty(
      k: readerSplitWidePagesProperty,
      v: enabled ? 'true' : 'false',
    );
  } catch (_) {
    if (revision == _splitRevision) {
      ++_splitRevision;
      readerSplitWidePages.value = previous;
    }
    rethrow;
  }
}

Future<void> setReaderInvertWidePageSplit(bool enabled) async {
  final previous = readerInvertWidePageSplit.value;
  final revision = ++_invertRevision;
  readerInvertWidePageSplit.value = enabled;
  try {
    await methods.saveProperty(
      k: readerInvertWidePageSplitProperty,
      v: enabled ? 'true' : 'false',
    );
  } catch (_) {
    if (revision == _invertRevision) {
      ++_invertRevision;
      readerInvertWidePageSplit.value = previous;
    }
    rethrow;
  }
}

Future<void> setReaderRotateWidePages(bool enabled) async {
  final previous = readerRotateWidePages.value;
  final revision = ++_rotateRevision;
  readerRotateWidePages.value = enabled;
  try {
    await methods.saveProperty(
      k: readerRotateWidePagesProperty,
      v: enabled ? 'true' : 'false',
    );
  } catch (_) {
    if (revision == _rotateRevision) {
      ++_rotateRevision;
      readerRotateWidePages.value = previous;
    }
    rethrow;
  }
}

const Key settingsReaderSplitWidePagesKey = ValueKey<String>(
  'settings_reader_split_wide_pages',
);

Widget readerSplitWidePagesSetting() {
  return ValueListenableBuilder<bool>(
    valueListenable: readerSplitWidePages,
    builder: (BuildContext context, bool enabled, Widget? child) {
      return SwitchListTile.adaptive(
        key: settingsReaderSplitWidePagesKey,
        dense: true,
        title: const Text('切分宽图跨页'),
        subtitle: const Text('将双页跨页图按阅读方向自动拆分为两页显示，不修改原图'),
        value: enabled,
        onChanged: (target) async {
          await setReaderSplitWidePages(target);
        },
      );
    },
  );
}

void resetReaderWidePageConfigForTest() {
  _widePageLoadFuture = null;
  _splitRevision = 0;
  _invertRevision = 0;
  _rotateRevision = 0;
  readerSplitWidePages.value = false;
  readerInvertWidePageSplit.value = false;
  readerRotateWidePages.value = false;
}
