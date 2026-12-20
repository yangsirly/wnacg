import 'dart:convert';

import '../../configs/reader_direction.dart';
import '../../configs/reader_type.dart';

class ReaderPosition {
  final int chapterId;
  final int page;
  final double fraction;

  const ReaderPosition({
    required this.chapterId,
    required this.page,
    required this.fraction,
  });

  String encode() => jsonEncode(<String, Object>{
        'v': 1,
        'chapter': chapterId,
        'page': page,
        'fraction': fraction,
      });

  static ReaderPosition? decode(String raw) {
    try {
      final value = jsonDecode(raw);
      if (value is! Map || value['v'] != 1) return null;
      final chapter = value['chapter'];
      final page = value['page'];
      final fraction = value['fraction'];
      if (chapter is! int || chapter < 0 || page is! int || page < 0) {
        return null;
      }
      if (fraction is! num || !fraction.isFinite) return null;
      return ReaderPosition(
        chapterId: chapter,
        page: page,
        fraction: fraction.toDouble().clamp(0.0, 1.0).toDouble(),
      );
    } catch (_) {
      return null;
    }
  }

  @override
  bool operator ==(Object other) =>
      other is ReaderPosition &&
      other.chapterId == chapterId &&
      other.page == page &&
      other.fraction == fraction;

  @override
  int get hashCode => Object.hash(chapterId, page, fraction);
}

bool readerPositionModeEligible({
  required ReaderType readerType,
  required ReaderDirection readerDirection,
}) =>
    readerDirection == ReaderDirection.topToBottom &&
    (readerType == ReaderType.webtoon || readerType == ReaderType.webToonFreeZoom);

bool shouldRestoreReaderPosition({
  required ReaderPosition? saved,
  required int chapterId,
  required int startPage,
  required bool modeEligible,
  required bool explicitPageJump,
}) =>
    modeEligible &&
    !explicitPageJump &&
    saved != null &&
    saved.chapterId == chapterId &&
    saved.page == startPage;

/// Converts the leading edge of a visible page into the page-local fraction.
///
/// [leadingEdge] is relative to the viewport, while [pageExtent] is the true
/// laid-out page extent. Invalid dimensions intentionally resolve to the safe
/// top of the page rather than producing a negative alignment or offset.
double readerPositionFraction({
  required double leadingEdge,
  required double viewportExtent,
  required double pageExtent,
}) {
  if (!leadingEdge.isFinite ||
      !viewportExtent.isFinite ||
      !pageExtent.isFinite ||
      viewportExtent <= 0 ||
      pageExtent <= 0) {
    return 0.0;
  }
  return ((-leadingEdge) * viewportExtent / pageExtent)
      .clamp(0.0, 1.0)
      .toDouble();
}

/// Restores with an absolute pixel offset, never an invalid negative item
/// alignment. Recompute against the final page extent after true-size layout.
double? readerPositionOffset({
  required double pixels,
  required double leadingEdge,
  required double viewportExtent,
  required double pageExtent,
  required double fraction,
  required double minExtent,
  required double maxExtent,
}) {
  if (!pixels.isFinite ||
      !leadingEdge.isFinite ||
      !viewportExtent.isFinite ||
      !pageExtent.isFinite ||
      !fraction.isFinite ||
      !minExtent.isFinite ||
      maxExtent.isNaN ||
      maxExtent < minExtent ||
      viewportExtent <= 0 ||
      pageExtent <= 0) {
    return null;
  }
  final target = pixels +
      leadingEdge * viewportExtent +
      fraction.clamp(0.0, 1.0) * pageExtent;
  return target.clamp(minExtent, maxExtent).toDouble();
}

/// One-shot gate for async preview preparation and route pushes.
class ReaderPreviewGate {
  bool _busy = false;

  bool get isBusy => _busy;

  bool tryEnter() {
    if (_busy) return false;
    _busy = true;
    return true;
  }

  void leave() {
    _busy = false;
  }
}
