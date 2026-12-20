import 'package:flutter/widgets.dart';

import 'reading_lists_screen.dart';

export 'reading_lists_screen.dart'
    show
        ReadingListsScreen,
        shelfListsReadLaterEntryKey,
        shelfListsTagsEntryKey;

/// Opens the unified local lists screen (我的清单).
///
/// Reuses [ReadingListsScreen] directly so pinned local shelf entries
/// (稍后再看 and 标签整理), explicit share import/paste, and saved local lists
/// live in one lightweight page without automatic clipboard or network access.
Future<void> openShelfLists(
  BuildContext context, {
  bool showImport = false,
}) {
  return openReadingLists(context, showImport: showImport);
}
