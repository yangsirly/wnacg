import 'package:flutter/foundation.dart';

import '../basic/methods.dart';

const String readerShowChapterTransitionProperty =
    'readerShowChapterTransition';

/// Persistent reader preference controlling whether inline chapter transition
/// pages are shown at chapter boundaries across all reader modes.
/// Enabled by default.
final ValueNotifier<bool> readerShowChapterTransitionNotifier =
    ValueNotifier<bool>(true);

bool get currentReaderShowChapterTransition =>
    readerShowChapterTransitionNotifier.value;

Future<void> initReaderShowChapterTransition() async {
  final raw = await methods.loadProperty(
    k: readerShowChapterTransitionProperty,
  );
  final normalized = raw.trim().toLowerCase();
  readerShowChapterTransitionNotifier.value = normalized != 'false';
}

Future<void> setReaderShowChapterTransition(bool value) async {
  readerShowChapterTransitionNotifier.value = value;
  await methods.saveProperty(
    k: readerShowChapterTransitionProperty,
    v: value.toString(),
  );
}
