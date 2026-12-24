import 'dart:ui' show Size;

import '../../configs/reader_direction.dart';

/// Aspect-ratio threshold (`width / height`) above which a page is classified
/// as a wide double-page spread.
const double kWidePageAspectRatioThreshold = 1.15;

bool isWidePageSize(Size? size) {
  if (size == null) return false;
  if (!size.width.isFinite || !size.height.isFinite || size.height <= 0) {
    return false;
  }
  return (size.width / size.height) >= kWidePageAspectRatioThreshold;
}

enum WidePageHalf { full, left, right }

class GalleryVirtualSlot {
  final int pageIndex;
  final WidePageHalf half;

  const GalleryVirtualSlot({required this.pageIndex, required this.half});

  @override
  bool operator ==(Object other) =>
      other is GalleryVirtualSlot &&
      other.pageIndex == pageIndex &&
      other.half == half;

  @override
  int get hashCode => Object.hash(pageIndex, half);

  @override
  String toString() => 'GalleryVirtualSlot(page: $pageIndex, half: $half)';
}

/// Builds the ordered list of virtual gallery slots for single-page gallery
/// mode. When [splitWidePages] is enabled, each known wide page expands into
/// two sequential half-page slots ordered according to [direction] and
/// [invertSplit].
List<GalleryVirtualSlot> buildSinglePageGallerySlots({
  required int pageCount,
  required Set<int> widePages,
  required bool splitWidePages,
  required ReaderDirection direction,
  required bool invertSplit,
}) {
  if (pageCount <= 0) return const <GalleryVirtualSlot>[];
  if (!splitWidePages || widePages.isEmpty) {
    return List<GalleryVirtualSlot>.generate(
      pageCount,
      (int i) => GalleryVirtualSlot(pageIndex: i, half: WidePageHalf.full),
      growable: false,
    );
  }
  final rightFirstDefault = direction == ReaderDirection.rightToLeft;
  final rightFirst = invertSplit ? !rightFirstDefault : rightFirstDefault;
  final firstHalf = rightFirst ? WidePageHalf.right : WidePageHalf.left;
  final secondHalf = rightFirst ? WidePageHalf.left : WidePageHalf.right;

  final slots = <GalleryVirtualSlot>[];
  for (var i = 0; i < pageCount; i++) {
    if (widePages.contains(i)) {
      slots.add(GalleryVirtualSlot(pageIndex: i, half: firstHalf));
      slots.add(GalleryVirtualSlot(pageIndex: i, half: secondHalf));
    } else {
      slots.add(GalleryVirtualSlot(pageIndex: i, half: WidePageHalf.full));
    }
  }
  return slots;
}

/// Finds the virtual slot index corresponding to [canonicalPage]. If
/// [preferredHalf] is specified and present for [canonicalPage], that exact
/// half is returned; otherwise the first slot for [canonicalPage] is returned.
int gallerySlotIndexForCanonicalPage(
  List<GalleryVirtualSlot> slots,
  int canonicalPage, {
  WidePageHalf? preferredHalf,
}) {
  if (slots.isEmpty) return 0;
  int? firstMatch;
  for (var i = 0; i < slots.length; i++) {
    final slot = slots[i];
    if (slot.pageIndex == canonicalPage) {
      firstMatch ??= i;
      if (preferredHalf != null && slot.half == preferredHalf) {
        return i;
      }
    }
  }
  if (firstMatch != null) return firstMatch;
  if (canonicalPage <= 0) return 0;
  return slots.length - 1;
}

String? widePageHalfBadgeLabel(WidePageHalf half) {
  switch (half) {
    case WidePageHalf.full:
      return null;
    case WidePageHalf.left:
      return '跨页左半';
    case WidePageHalf.right:
      return '跨页右半';
  }
}

bool shouldRotateWidePageInPortrait({
  required bool rotateWidePages,
  required bool splitWidePages,
  required bool isWide,
  required Size viewport,
}) {
  if (!rotateWidePages || splitWidePages || !isWide) return false;
  return viewport.height > viewport.width && viewport.width > 0;
}
