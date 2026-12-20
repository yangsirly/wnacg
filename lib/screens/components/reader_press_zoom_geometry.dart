import 'dart:math' as math;

import 'package:flutter/painting.dart';

/// Preferred fingertip-to-target visual clearance (in logical dp).
/// Sits centered in the 64–88dp ergonomic avoidance band.
const double kReaderPressZoomPreferredAvoidance = 76.0;

/// Minimum vertical clearance above the fingertip before flipping below.
const double kReaderPressZoomMinVerticalAvoidance = 64.0;

/// Upper bound of the preferred fingertip avoidance band.
const double kReaderPressZoomMaxVerticalAvoidance = 88.0;

/// Comfortable visual margin kept from unobstructed viewport edges when
/// geometry permits without exposing blank overscroll.
const double kReaderPressZoomEdgeMargin = 16.0;

/// Computed target placement for a temporary press-zoom session.
class ReaderPressZoomPlacement {
  /// Clamped viewport translation `(tx, ty)` in logical pixels for [scale].
  final Offset translation;

  /// Screen-space position of the inspected focal point (`focal * scale + translation`).
  final Offset targetScreenPosition;

  /// Actual screen-space displacement (`targetScreenPosition - clampedFocal`).
  final Offset avoidanceOffset;

  /// Whether vertical placement flipped below the fingertip due to limited top space.
  final bool placedBelow;

  /// Whether lateral avoidance was applied because 2x vertical geometry or
  /// viewport height constrained vertical separation below preferred clearance.
  final bool usedHorizontalAvoidance;

  const ReaderPressZoomPlacement({
    required this.translation,
    required this.targetScreenPosition,
    required this.avoidanceOffset,
    required this.placedBelow,
    required this.usedHorizontalAvoidance,
  });

  static const ReaderPressZoomPlacement identity = ReaderPressZoomPlacement(
    translation: Offset.zero,
    targetScreenPosition: Offset.zero,
    avoidanceOffset: Offset.zero,
    placedBelow: false,
    usedHorizontalAvoidance: false,
  );

  /// Euclidean distance between the fingertip and the displayed target detail.
  double get clearanceDistance => avoidanceOffset.distance;
}

/// Clamps [translation] so a [viewport] scaled by [scale] around `Alignment.topLeft`
/// covers 100% of `[0, width] × [0, height]` with zero exposed blank margin.
Offset clampReaderPressZoomTranslation({
  required Size viewport,
  required double scale,
  required Offset translation,
}) {
  if (!viewport.width.isFinite ||
      !viewport.height.isFinite ||
      viewport.width <= 0.0 ||
      viewport.height <= 0.0 ||
      !scale.isFinite ||
      scale <= 1.0) {
    return Offset.zero;
  }
  final minTx = viewport.width * (1.0 - scale);
  final minTy = viewport.height * (1.0 - scale);
  final tx = translation.dx.isFinite ? translation.dx.clamp(minTx, 0.0) : 0.0;
  final ty = translation.dy.isFinite ? translation.dy.clamp(minTy, 0.0) : 0.0;
  return Offset(tx, ty);
}

/// Computes an ergonomic, zero-blank 2x (or general [scale] > 1) translation
/// that moves the inspected [focal] detail away from the fingertip:
///
/// 1. Prefers placing the target above the fingertip by ~[preferredOffset]
///    (default 76dp, within 64–88dp).
/// 2. When unobstructed top space (accounting for [visibleInsets] such as an
///    overlaying AppBar or status bar) cannot provide [minVerticalClearance]
///    and downward space is larger, flips the target below the fingertip.
/// 3. Under 2x no-blank geometry (`tx ∈ [(1-s)W, 0]`, `ty ∈ [(1-s)H, 0]`),
///    vertical separation near the top/bottom edges is inherently bounded by
///    `(s-1)*y` and `(s-1)*(H-y)`. Whenever achievable vertical separation falls
///    below [preferredOffset], smoothly ramps horizontal avoidance
///    `h = D * (1 - (|dy|/D)^2)` toward the screen interior (C∞ smooth, finite
///    slope everywhere, maintaining >= `D * sqrt(3)/2` ≈ 65.8dp clearance
///    wherever lateral space permits).
/// 4. At the four corners and edges, gracefully clamps to the exact maximum
///    geometrically reachable inward offset while strictly guaranteeing:
///    - Zero exposed blank margin (`tx ∈ [(1-s)W, 0]`, `ty ∈ [(1-s)H, 0]`)
///    - Target always visible inside `[0, W] × [0, H]`.
ReaderPressZoomPlacement computeReaderPressZoomPlacement({
  required Size viewport,
  required Offset focal,
  double scale = 2.0,
  EdgeInsets visibleInsets = EdgeInsets.zero,
  double preferredOffset = kReaderPressZoomPreferredAvoidance,
  double minVerticalClearance = kReaderPressZoomMinVerticalAvoidance,
  double edgeMargin = kReaderPressZoomEdgeMargin,
}) {
  final w = viewport.width;
  final h = viewport.height;
  if (!w.isFinite ||
      !h.isFinite ||
      w <= 0.0 ||
      h <= 0.0 ||
      !scale.isFinite ||
      scale <= 1.0) {
    return ReaderPressZoomPlacement.identity;
  }

  final fx = focal.dx.isFinite ? focal.dx.clamp(0.0, w) : w * 0.5;
  final fy = focal.dy.isFinite ? focal.dy.clamp(0.0, h) : h * 0.5;
  final clampedFocal = Offset(fx, fy);

  final preferred =
      preferredOffset.isFinite && preferredOffset > 0.0 ? preferredOffset : 0.0;
  final minAbove = math.min(
    preferred,
    minVerticalClearance.isFinite && minVerticalClearance > 0.0
        ? minVerticalClearance
        : preferred,
  );

  // Sanitize overlay/safe insets so even degenerate layouts keep a positive
  // visible region inside the viewport.
  final rawLeft =
      visibleInsets.left.isFinite ? math.max(0.0, visibleInsets.left) : 0.0;
  final rawRight =
      visibleInsets.right.isFinite ? math.max(0.0, visibleInsets.right) : 0.0;
  final rawTop =
      visibleInsets.top.isFinite ? math.max(0.0, visibleInsets.top) : 0.0;
  final rawBottom =
      visibleInsets.bottom.isFinite ? math.max(0.0, visibleInsets.bottom) : 0.0;

  final horizInsetScale =
      (rawLeft + rawRight) > w * 0.8 ? (w * 0.8) / (rawLeft + rawRight) : 1.0;
  final vertInsetScale =
      (rawTop + rawBottom) > h * 0.8 ? (h * 0.8) / (rawTop + rawBottom) : 1.0;

  final visLeft = rawLeft * horizInsetScale;
  final visRight = w - rawRight * horizInsetScale;
  final visTop = rawTop * vertInsetScale;
  final visBottom = h - rawBottom * vertInsetScale;

  final visW = math.max(0.0, visRight - visLeft);
  final visH = math.max(0.0, visBottom - visTop);
  final safeMarginX = math.min(
    edgeMargin.isFinite && edgeMargin > 0.0 ? edgeMargin : 0.0,
    visW * 0.15,
  );
  final safeMarginY = math.min(
    edgeMargin.isFinite && edgeMargin > 0.0 ? edgeMargin : 0.0,
    visH * 0.15,
  );

  final safeLeft = visLeft + safeMarginX;
  final safeRight = visRight - safeMarginX;
  final safeTop = visTop + safeMarginY;
  final safeBottom = visBottom - safeMarginY;

  final sMinus1 = scale - 1.0;
  final minTx = w * (1.0 - scale);

  // Maximum feasible clearances in each cardinal direction that simultaneously
  // satisfy no-blank geometry and comfortable target visibility.
  final uMax = math.max(0.0, math.min(sMinus1 * (h - fy), fy - safeTop));
  final dMax = math.max(0.0, math.min(sMinus1 * fy, safeBottom - fy));
  final lMax = math.max(0.0, math.min(sMinus1 * (w - fx), fx - safeLeft));
  final rMax = math.max(0.0, math.min(sMinus1 * fx, safeRight - fx));

  // 1. Vertical placement: prefer above fingertip; flip below if top space is
  // insufficient and downward space offers more clearance.
  final bool placedBelow;
  final double dy;
  if (uMax >= minAbove) {
    placedBelow = false;
    dy = -math.min(preferred, uMax);
  } else if (dMax > uMax) {
    placedBelow = true;
    dy = math.min(preferred, dMax);
  } else {
    placedBelow = false;
    dy = -math.min(preferred, uMax);
  }

  // 2. Horizontal placement:
  // When vertical clearance falls short of [preferred] (notably inside the top
  // and bottom 2x geometric strips or short viewports), smoothly ramp lateral
  // avoidance toward the screen interior using a C∞ quadratic profile so the
  // slope stays bounded everywhere (no sudden lateral jerk at |dy| == preferred).
  var dx = 0.0;
  var usedHorizontalAvoidance = false;
  final absDy = dy.abs();
  if (preferred > 0.0 && absDy < preferred) {
    final ratio = (absDy / preferred).clamp(0.0, 1.0);
    final hNeed = preferred * (1.0 - ratio * ratio);
    if (hNeed > 0.0) {
      final midX = (visLeft + visRight) * 0.5;
      final rightClearance = math.min(hNeed, rMax);
      final leftClearance = math.min(hNeed, lMax);

      final bool shiftRight;
      if ((rightClearance - leftClearance).abs() > 1e-6) {
        shiftRight = rightClearance > leftClearance;
      } else {
        // Both sides satisfy full hNeed: shift inward toward viewport center
        // (left half shifts right; center/right half shifts left).
        shiftRight = fx < midX;
      }

      dx = shiftRight ? rightClearance : -leftClearance;
      usedHorizontalAvoidance = dx.abs() > 0.01;
    }
  } else {
    // Full vertical clearance is already met. If the finger is right on the
    // left/right bezel outside [safeLeft, safeRight], gently pull the target
    // inward without ever exposing blank margin.
    if (fx < safeLeft) {
      final maxScreenX = scale * fx; // at tx = 0
      final nudgedX = math.min(safeLeft, maxScreenX);
      dx = math.max(0.0, nudgedX - fx);
    } else if (fx > safeRight) {
      final minScreenX = scale * fx + minTx; // at tx = minTx
      final nudgedX = math.max(safeRight, minScreenX);
      dx = math.min(0.0, nudgedX - fx);
    }
  }

  // Convert desired screen position (fx + dx, fy + dy) to translation and apply
  // the unbreakable no-blank clamp.
  final rawTranslation = Offset(
    (fx + dx) - scale * fx,
    (fy + dy) - scale * fy,
  );
  final clampedTranslation = clampReaderPressZoomTranslation(
    viewport: viewport,
    scale: scale,
    translation: rawTranslation,
  );
  final actualTargetScreen = Offset(
    scale * fx + clampedTranslation.dx,
    scale * fy + clampedTranslation.dy,
  );
  final actualAvoidance = actualTargetScreen - clampedFocal;

  return ReaderPressZoomPlacement(
    translation: clampedTranslation,
    targetScreenPosition: actualTargetScreen,
    avoidanceOffset: actualAvoidance,
    placedBelow: placedBelow,
    usedHorizontalAvoidance: usedHorizontalAvoidance,
  );
}
