import 'package:flutter/material.dart';

import '../basic/methods.dart';

const String twoPageSingleCoverPropertyName = 'twoPageSingleCover';

bool twoPageSingleCover = false;

Future<void> initTwoPageSingleCover() async {
  twoPageSingleCover =
      (await methods.loadProperty(k: twoPageSingleCoverPropertyName)) == 'true';
}

Future<void> setTwoPageSingleCover(bool value) async {
  twoPageSingleCover = value;
  await methods.saveProperty(k: twoPageSingleCoverPropertyName, v: '$value');
}

/// Number of spreads for [pageCount] pages in two-page gallery mode.
///
/// When [singleCover] is `true`, page 0 occupies spread 0 alone and subsequent
/// pages pair as `(1, 2), (3, 4), ...`.
int twoPageSpreadCount(int pageCount, {required bool singleCover}) {
  if (pageCount <= 0) return 0;
  if (!singleCover) {
    return (pageCount + 1) ~/ 2;
  }
  return (pageCount + 2) ~/ 2;
}

/// Maps a zero-based [pageIndex] to its zero-based spread index.
int twoPageToSpread(int pageIndex, int pageCount, {required bool singleCover}) {
  final count = twoPageSpreadCount(pageCount, singleCover: singleCover);
  if (count <= 0) return 0;
  final clampedPage = pageIndex.clamp(0, pageCount - 1);
  if (!singleCover) {
    return (clampedPage ~/ 2).clamp(0, count - 1);
  }
  if (clampedPage == 0) return 0;
  return (((clampedPage - 1) ~/ 2) + 1).clamp(0, count - 1);
}

/// Returns the zero-based page indices displayed on [spreadIndex].
List<int> twoPageSpreadPages(
  int spreadIndex,
  int pageCount, {
  required bool singleCover,
}) {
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

/// Returns the canonical (first) zero-based page index for [spreadIndex].
int twoPageSpreadFirstPage(
  int spreadIndex,
  int pageCount, {
  required bool singleCover,
}) {
  final pages = twoPageSpreadPages(
    spreadIndex,
    pageCount,
    singleCover: singleCover,
  );
  if (pages.isEmpty) return 0;
  return pages.first;
}

Widget twoPageSingleCoverSetting() {
  return StatefulBuilder(
    builder: (BuildContext context, void Function(void Function()) setState) {
      return SwitchListTile(
        title: const Text('封面单页'),
        subtitle: const Text('双页模式下首页单独显示，后续页面按 (2,3)、(4,5) 配对'),
        value: twoPageSingleCover,
        onChanged: (target) async {
          await setTwoPageSingleCover(target);
          setState(() {});
        },
      );
    },
  );
}
