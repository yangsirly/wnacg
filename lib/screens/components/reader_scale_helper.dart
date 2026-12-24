import 'dart:math' as math;

import 'package:flutter/painting.dart';

import '../../configs/reader_direction.dart';
import '../../configs/reader_zoom_scale.dart';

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
}) {
  if (viewport.width <= 0 || viewport.height <= 0) {
    return ReaderInitialTransform.identity;
  }
  if (scaleType == ReaderScaleType.fitScreen ||
      scaleType == ReaderScaleType.stretch) {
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
