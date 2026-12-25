import 'package:flutter/material.dart';

import '../basic/methods.dart';

const String twoPageSingleCoverPropertyName = 'twoPageSingleCover';

final ValueNotifier<bool> twoPageSingleCoverNotifier = ValueNotifier<bool>(
  false,
);

bool get twoPageSingleCover => twoPageSingleCoverNotifier.value;
set twoPageSingleCover(bool value) => twoPageSingleCoverNotifier.value = value;

Future<void> initTwoPageSingleCover() async {
  twoPageSingleCoverNotifier.value =
      (await methods.loadProperty(k: twoPageSingleCoverPropertyName)) == 'true';
}

Future<void> setTwoPageSingleCover(bool value) async {
  twoPageSingleCoverNotifier.value = value;
  await methods.saveProperty(k: twoPageSingleCoverPropertyName, v: '$value');
}

List<List<int>> _buildTwoPageSpreads(
  int pageCount, {
  required bool singleCover,
  required Set<int> widePages,
}) {
  final spreads = <List<int>>[];
  if (pageCount <= 0) return spreads;
  var i = 0;
  if (singleCover) {
    spreads.add(const <int>[0]);
    i = 1;
  }
  while (i < pageCount) {
    if (widePages.contains(i)) {
      spreads.add(<int>[i]);
      i += 1;
    } else if (i + 1 < pageCount && !widePages.contains(i + 1)) {
      spreads.add(<int>[i, i + 1]);
      i += 2;
    } else {
      spreads.add(<int>[i]);
      i += 1;
    }
  }
  return spreads;
}

/// Number of spreads for [pageCount] pages in two-page gallery mode.
///
/// When [singleCover] is `true`, page 0 occupies spread 0 alone and subsequent
/// pages pair as `(1, 2), (3, 4), ...`. Any page index in [widePages] is
/// promoted to its own solo full-width spread.
int twoPageSpreadCount(
  int pageCount, {
  required bool singleCover,
  Set<int> widePages = const <int>{},
}) {
  if (pageCount <= 0) return 0;
  if (widePages.isEmpty) {
    if (!singleCover) {
      return (pageCount + 1) ~/ 2;
    }
    return (pageCount + 2) ~/ 2;
  }
  return _buildTwoPageSpreads(
    pageCount,
    singleCover: singleCover,
    widePages: widePages,
  ).length;
}

/// Maps a zero-based [pageIndex] to its zero-based spread index.
int twoPageToSpread(
  int pageIndex,
  int pageCount, {
  required bool singleCover,
  Set<int> widePages = const <int>{},
}) {
  if (widePages.isEmpty) {
    final count = twoPageSpreadCount(pageCount, singleCover: singleCover);
    if (count <= 0) return 0;
    final clampedPage = pageIndex.clamp(0, pageCount - 1);
    if (!singleCover) {
      return (clampedPage ~/ 2).clamp(0, count - 1);
    }
    if (clampedPage == 0) return 0;
    return (((clampedPage - 1) ~/ 2) + 1).clamp(0, count - 1);
  }
  if (pageCount <= 0) return 0;
  final clampedPage = pageIndex.clamp(0, pageCount - 1);
  final spreads = _buildTwoPageSpreads(
    pageCount,
    singleCover: singleCover,
    widePages: widePages,
  );
  for (var s = 0; s < spreads.length; s++) {
    if (spreads[s].contains(clampedPage)) {
      return s;
    }
  }
  return spreads.isEmpty ? 0 : spreads.length - 1;
}

/// Returns the zero-based page indices displayed on [spreadIndex].
List<int> twoPageSpreadPages(
  int spreadIndex,
  int pageCount, {
  required bool singleCover,
  Set<int> widePages = const <int>{},
}) {
  if (widePages.isEmpty) {
    final count = twoPageSpreadCount(pageCount, singleCover: singleCover);
    if (count <= 0 || spreadIndex < 0 || spreadIndex >= count) {
      return const <int>[];
    }
    if (!singleCover) {
      final first = spreadIndex * 2;
      final second = first + 1;
      if (second < pageCount) {
        return <int>[first, second];
      }
      return <int>[first];
    }
    if (spreadIndex == 0) {
      return const <int>[0];
    }
    final first = spreadIndex * 2 - 1;
    final second = first + 1;
    if (second < pageCount) {
      return <int>[first, second];
    }
    return <int>[first];
  }
  if (pageCount <= 0 || spreadIndex < 0) return const <int>[];
  final spreads = _buildTwoPageSpreads(
    pageCount,
    singleCover: singleCover,
    widePages: widePages,
  );
  if (spreadIndex >= spreads.length) return const <int>[];
  return spreads[spreadIndex];
}

/// Returns the canonical (first) zero-based page index for [spreadIndex].
int twoPageSpreadFirstPage(
  int spreadIndex,
  int pageCount, {
  required bool singleCover,
  Set<int> widePages = const <int>{},
}) {
  final pages = twoPageSpreadPages(
    spreadIndex,
    pageCount,
    singleCover: singleCover,
    widePages: widePages,
  );
  if (pages.isEmpty) return 0;
  return pages.first;
}

const Key settingsTwoPageSingleCoverKey = ValueKey<String>(
  'settings_two_page_single_cover',
);

Widget twoPageSingleCoverSetting() {
  return ValueListenableBuilder<bool>(
    valueListenable: twoPageSingleCoverNotifier,
    builder: (BuildContext context, bool enabled, Widget? child) {
      return SwitchListTile.adaptive(
        key: settingsTwoPageSingleCoverKey,
        dense: true,
        title: const Text('封面单页'),
        subtitle: const Text('双页模式下首页单独显示，后续页面按 (2,3)、(4,5) 配对'),
        value: enabled,
        onChanged: (target) async {
          await setTwoPageSingleCover(target);
        },
      );
    },
  );
}
