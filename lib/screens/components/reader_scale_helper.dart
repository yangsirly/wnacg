import 'dart:math' as math;

import 'package:flutter/painting.dart';

import '../../configs/reader_direction.dart';
import '../../configs/reader_zoom_scale.dart';
import 'reader_wide_page_layout.dart';

class ReaderInitialTransform {
  /// Scale multiplier relative to the contained (fit-screen) child size.
  /// Always `>= 1.0` for zoomed modes, or `1.0` for fit-screen / stretch.
  final double scaleMultiplier;

  /// Initial pan offset in logical pixels applied via `PhotoViewController`.
  final Offset position;

  const ReaderInitialTransform({
    required this.scaleMultiplier,
    required this.position,
  });

  static const ReaderInitialTransform identity = ReaderInitialTransform(
    scaleMultiplier: 1.0,
    position: Offset.zero,
  );
}

BoxFit boxFitForReaderScaleType(ReaderScaleType scaleType) {
  switch (scaleType) {
    case ReaderScaleType.stretch:
      return BoxFit.fill;
    case ReaderScaleType.fitScreen:
    case ReaderScaleType.fitWidth:
    case ReaderScaleType.fitHeight:
    case ReaderScaleType.smartFit:
    case ReaderScaleType.originalSize:
      return BoxFit.contain;
  }
}

/// Computes the initial scale multiplier (relative to `BoxFit.contain` inside
/// [viewport]) and initial pan [Offset] for a paged gallery item.
ReaderInitialTransform computeReaderInitialTransform({
  required ReaderScaleType scaleType,
  required ReaderZoomStart zoomStart,
  required ReaderDirection direction,
  required Size viewport,
  required Size? imageSize,
  required double maxScaleMultiplier,
  double devicePixelRatio = 1.0,
  bool landscapeZoom = false,
}) {
  if (viewport.width <= 0 || viewport.height <= 0) {
    return ReaderInitialTransform.identity;
  }
  if (scaleType == ReaderScaleType.stretch) {
    return ReaderInitialTransform.identity;
  }
  if (scaleType == ReaderScaleType.fitScreen && !landscapeZoom) {
    return ReaderInitialTransform.identity;
  }
  if (imageSize == null || imageSize.width <= 0 || imageSize.height <= 0) {
    return ReaderInitialTransform.identity;
  }

  final fitted = applyBoxFit(BoxFit.contain, imageSize, viewport).destination;
  if (fitted.width <= 0 || fitted.height <= 0) {
    return ReaderInitialTransform.identity;
  }

  final widthScale = viewport.width / fitted.width;
  final heightScale = viewport.height / fitted.height;
  final safeMax = math.max(1.0, maxScaleMultiplier);

  double multiplier = 1.0;
  switch (scaleType) {
    case ReaderScaleType.fitScreen:
      multiplier =
          (landscapeZoom &&
              viewport.height > viewport.width &&
              isWidePageSize(imageSize))
          ? heightScale
          : 1.0;
      break;
    case ReaderScaleType.stretch:
      multiplier = 1.0;
      break;
    case ReaderScaleType.fitWidth:
      multiplier = widthScale;
      break;
    case ReaderScaleType.fitHeight:
      multiplier = heightScale;
      break;
    case ReaderScaleType.smartFit:
      final imageAspect = imageSize.width / imageSize.height;
      final viewportAspect = viewport.width / viewport.height;
      multiplier = imageAspect >= viewportAspect ? heightScale : widthScale;
      break;
    case ReaderScaleType.originalSize:
      final dpr = devicePixelRatio > 0 ? devicePixelRatio : 1.0;
      final logicalImgW = imageSize.width / dpr;
      multiplier = logicalImgW / fitted.width;
      break;
  }

  multiplier = multiplier.clamp(1.0, safeMax).toDouble();
  if ((multiplier - 1.0).abs() < 1e-4) {
    return ReaderInitialTransform.identity;
  }

  final scaledW = fitted.width * multiplier;
  final scaledH = fitted.height * multiplier;
  final overflowX = math.max(0.0, (scaledW - viewport.width) / 2.0);
  final overflowY = math.max(0.0, (scaledH - viewport.height) / 2.0);

  final effectiveStart = resolveEffectiveZoomStart(zoomStart, direction);
  double dx = 0.0;
  switch (effectiveStart) {
    case ReaderZoomStart.left:
      // Positive translation moves content right, revealing the left edge.
      dx = overflowX;
      break;
    case ReaderZoomStart.right:
      // Negative translation moves content left, revealing the right edge.
      dx = -overflowX;
      break;
    case ReaderZoomStart.center:
    case ReaderZoomStart.automatic:
      dx = 0.0;
      break;
  }

  // Always start near the top edge when vertically overflowing so manga panels
  // begin at the top of the page.
  final dy = overflowY;

  return ReaderInitialTransform(
    scaleMultiplier: multiplier,
    position: Offset(dx, dy),
  );
}

/// Computes the next clamped pan [Offset] when stepping through a zoomed paged
/// image along [direction] (`delta > 0` for forward, `delta < 0` for backward).
///
/// Advances along the primary reading axis first (left-to-right, right-to-left,
/// or top-to-bottom), then steps across the secondary axis when both axes
/// overflow, using [stepFraction] (default 75%) of the viewport dimension per
/// step. Returns `null` when the page is unzoomed, inputs are incomplete, or
/// the viewport is already within [edgeEpsilon] of the reading edge.
Offset? computeReaderNextPanOffset({
  required double? scale,
  required Offset currentPosition,
  required Size viewport,
  required Size? imageSize,
  required ReaderDirection direction,
  required int delta,
  double stepFraction = 0.75,
  double edgeEpsilon = 2.0,
}) {
  if (delta == 0) {
    return null;
  }
  if (scale == null || !scale.isFinite || scale <= 1.0 + 1e-4) {
    return null;
  }
  if (viewport.width <= 0 || viewport.height <= 0) {
    return null;
  }
  if (imageSize == null || imageSize.width <= 0 || imageSize.height <= 0) {
    return null;
  }

  final fitted = applyBoxFit(BoxFit.contain, imageSize, viewport).destination;
  if (fitted.width <= 0 || fitted.height <= 0) {
    return null;
  }

  final scaledW = fitted.width * scale;
  final scaledH = fitted.height * scale;
  final overflowX = math.max(0.0, (scaledW - viewport.width) / 2.0);
  final overflowY = math.max(0.0, (scaledH - viewport.height) / 2.0);
  if (overflowX <= edgeEpsilon && overflowY <= edgeEpsilon) {
    return null;
  }

  final curX = currentPosition.dx.clamp(-overflowX, overflowX).toDouble();
  final curY = currentPosition.dy.clamp(-overflowY, overflowY).toDouble();
  final stepX = viewport.width * stepFraction;
  final stepY = viewport.height * stepFraction;
  final forward = delta > 0;

  switch (direction) {
    case ReaderDirection.leftToRight:
      if (forward) {
        if (curX > -overflowX + edgeEpsilon) {
          return Offset(math.max(-overflowX, curX - stepX), curY);
        }
        if (curY > -overflowY + edgeEpsilon) {
          final nextY = math.max(-overflowY, curY - stepY);
          final resetX = overflowX > edgeEpsilon ? overflowX : curX;
          return Offset(resetX, nextY);
        }
        return null;
      } else {
        if (curX < overflowX - edgeEpsilon) {
          return Offset(math.min(overflowX, curX + stepX), curY);
        }
        if (curY < overflowY - edgeEpsilon) {
          final nextY = math.min(overflowY, curY + stepY);
          final resetX = overflowX > edgeEpsilon ? -overflowX : curX;
          return Offset(resetX, nextY);
        }
        return null;
      }
    case ReaderDirection.rightToLeft:
      if (forward) {
        if (curX < overflowX - edgeEpsilon) {
          return Offset(math.min(overflowX, curX + stepX), curY);
        }
        if (curY > -overflowY + edgeEpsilon) {
          final nextY = math.max(-overflowY, curY - stepY);
          final resetX = overflowX > edgeEpsilon ? -overflowX : curX;
          return Offset(resetX, nextY);
        }
        return null;
      } else {
        if (curX > -overflowX + edgeEpsilon) {
          return Offset(math.max(-overflowX, curX - stepX), curY);
        }
        if (curY < overflowY - edgeEpsilon) {
          final nextY = math.min(overflowY, curY + stepY);
          final resetX = overflowX > edgeEpsilon ? overflowX : curX;
          return Offset(resetX, nextY);
        }
        return null;
      }
    case ReaderDirection.topToBottom:
      if (forward) {
        if (curY > -overflowY + edgeEpsilon) {
          return Offset(curX, math.max(-overflowY, curY - stepY));
        }
        if (curX > -overflowX + edgeEpsilon) {
          final nextX = math.max(-overflowX, curX - stepX);
          final resetY = overflowY > edgeEpsilon ? overflowY : curY;
          return Offset(nextX, resetY);
        }
        return null;
      } else {
        if (curY < overflowY - edgeEpsilon) {
          return Offset(curX, math.min(overflowY, curY + stepY));
        }
        if (curX < overflowX - edgeEpsilon) {
          final nextX = math.min(overflowX, curX + stepX);
          final resetY = overflowY > edgeEpsilon ? -overflowY : curY;
          return Offset(nextX, resetY);
        }
        return null;
      }
  }
}
