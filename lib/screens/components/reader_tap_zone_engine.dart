import 'dart:ui' show Rect;

import '../../configs/reader_direction.dart';

enum ReaderTapZonePreset {
  defaultPreset,
  lShaped,
  kindleIsh,
  edge,
  rightAndLeft,
  disabled,
}

enum ReaderTapZoneInvert { none, horizontal, vertical, both }

enum ReaderTapZoneAction { prev, next, menu, none }

class TapZoneRegion {
  final Rect rect;
  final ReaderTapZoneAction action;

  const TapZoneRegion({required this.rect, required this.action});

  @override
  bool operator ==(Object other) =>
      other is TapZoneRegion && other.rect == rect && other.action == action;

  @override
  int get hashCode => Object.hash(rect, action);
}

String readerTapZonePresetName(ReaderTapZonePreset preset) {
  switch (preset) {
    case ReaderTapZonePreset.defaultPreset:
      return '默认三分';
    case ReaderTapZonePreset.lShaped:
      return 'L 形单手';
    case ReaderTapZonePreset.kindleIsh:
      return 'Kindle 风格';
    case ReaderTapZonePreset.edge:
      return '边缘翻页';
    case ReaderTapZonePreset.rightAndLeft:
      return '左右分区';
    case ReaderTapZonePreset.disabled:
      return '仅菜单（禁用翻页）';
  }
}

String readerTapZonePresetDescription(ReaderTapZonePreset preset) {
  switch (preset) {
    case ReaderTapZonePreset.defaultPreset:
      return '随阅读方向三等分，中间呼出菜单';
    case ReaderTapZonePreset.lShaped:
      return '顶部与左中为上一页，底部与右中为下一页';
    case ReaderTapZonePreset.kindleIsh:
      return '右侧与底部大面积下一页，左侧上一页，顶部菜单';
    case ReaderTapZonePreset.edge:
      return '左右边缘均为下一页，底部中间上一页，中心菜单';
    case ReaderTapZonePreset.rightAndLeft:
      return '固定左右三分翻页，不受竖向滚动方向影响';
    case ReaderTapZonePreset.disabled:
      return '关闭点击翻页，仅点击中心区域呼出菜单';
  }
}

String readerTapZoneInvertName(ReaderTapZoneInvert invert) {
  switch (invert) {
    case ReaderTapZoneInvert.none:
      return '不反转';
    case ReaderTapZoneInvert.horizontal:
      return '水平反转';
    case ReaderTapZoneInvert.vertical:
      return '垂直反转';
    case ReaderTapZoneInvert.both:
      return '双向反转';
  }
}

String readerTapZoneActionLabel(ReaderTapZoneAction action) {
  switch (action) {
    case ReaderTapZoneAction.prev:
      return '上一页';
    case ReaderTapZoneAction.next:
      return '下一页';
    case ReaderTapZoneAction.menu:
      return '菜单';
    case ReaderTapZoneAction.none:
      return '';
  }
}

const double _t1 = 1.0 / 3.0;
const double _t2 = 2.0 / 3.0;

List<TapZoneRegion> _baseRegionsForPreset(
  ReaderTapZonePreset preset,
  ReaderDirection direction,
) {
  switch (preset) {
    case ReaderTapZonePreset.defaultPreset:
      if (direction == ReaderDirection.topToBottom) {
        return const <TapZoneRegion>[
          TapZoneRegion(
            rect: Rect.fromLTRB(0, 0, 1, _t1),
            action: ReaderTapZoneAction.prev,
          ),
          TapZoneRegion(
            rect: Rect.fromLTRB(0, _t1, 1, _t2),
            action: ReaderTapZoneAction.menu,
          ),
          TapZoneRegion(
            rect: Rect.fromLTRB(0, _t2, 1, 1),
            action: ReaderTapZoneAction.next,
          ),
        ];
      }
      return const <TapZoneRegion>[
        TapZoneRegion(
          rect: Rect.fromLTRB(0, 0, _t1, 1),
          action: ReaderTapZoneAction.prev,
        ),
        TapZoneRegion(
          rect: Rect.fromLTRB(_t1, 0, _t2, 1),
          action: ReaderTapZoneAction.menu,
        ),
        TapZoneRegion(
          rect: Rect.fromLTRB(_t2, 0, 1, 1),
          action: ReaderTapZoneAction.next,
        ),
      ];
    case ReaderTapZonePreset.lShaped:
      return const <TapZoneRegion>[
        TapZoneRegion(
          rect: Rect.fromLTRB(0, 0, 1, _t1),
          action: ReaderTapZoneAction.prev,
        ),
        TapZoneRegion(
          rect: Rect.fromLTRB(0, _t1, _t1, _t2),
          action: ReaderTapZoneAction.prev,
        ),
        TapZoneRegion(
          rect: Rect.fromLTRB(_t1, _t1, _t2, _t2),
          action: ReaderTapZoneAction.menu,
        ),
        TapZoneRegion(
          rect: Rect.fromLTRB(_t2, _t1, 1, _t2),
          action: ReaderTapZoneAction.next,
        ),
        TapZoneRegion(
          rect: Rect.fromLTRB(0, _t2, 1, 1),
          action: ReaderTapZoneAction.next,
        ),
      ];
    case ReaderTapZonePreset.kindleIsh:
      return const <TapZoneRegion>[
        TapZoneRegion(
          rect: Rect.fromLTRB(0, 0, 1, _t1),
          action: ReaderTapZoneAction.menu,
        ),
        TapZoneRegion(
          rect: Rect.fromLTRB(0, _t1, _t1, 1),
          action: ReaderTapZoneAction.prev,
        ),
        TapZoneRegion(
          rect: Rect.fromLTRB(_t1, _t1, 1, 1),
          action: ReaderTapZoneAction.next,
        ),
      ];
    case ReaderTapZonePreset.edge:
      return const <TapZoneRegion>[
        TapZoneRegion(
          rect: Rect.fromLTRB(0, 0, 1, _t1),
          action: ReaderTapZoneAction.menu,
        ),
        TapZoneRegion(
          rect: Rect.fromLTRB(0, _t1, _t1, 1),
          action: ReaderTapZoneAction.next,
        ),
        TapZoneRegion(
          rect: Rect.fromLTRB(_t1, _t1, _t2, _t2),
          action: ReaderTapZoneAction.menu,
        ),
        TapZoneRegion(
          rect: Rect.fromLTRB(_t2, _t1, 1, 1),
          action: ReaderTapZoneAction.next,
        ),
        TapZoneRegion(
          rect: Rect.fromLTRB(_t1, _t2, _t2, 1),
          action: ReaderTapZoneAction.prev,
        ),
      ];
    case ReaderTapZonePreset.rightAndLeft:
      return const <TapZoneRegion>[
        TapZoneRegion(
          rect: Rect.fromLTRB(0, 0, _t1, 1),
          action: ReaderTapZoneAction.prev,
        ),
        TapZoneRegion(
          rect: Rect.fromLTRB(_t1, 0, _t2, 1),
          action: ReaderTapZoneAction.menu,
        ),
        TapZoneRegion(
          rect: Rect.fromLTRB(_t2, 0, 1, 1),
          action: ReaderTapZoneAction.next,
        ),
      ];
    case ReaderTapZonePreset.disabled:
      return const <TapZoneRegion>[
        TapZoneRegion(
          rect: Rect.fromLTRB(_t1, _t1, _t2, _t2),
          action: ReaderTapZoneAction.menu,
        ),
      ];
  }
}

Rect _transformRect(Rect r, {required bool flipX, required bool flipY}) {
  final left = flipX ? 1.0 - r.right : r.left;
  final right = flipX ? 1.0 - r.left : r.right;
  final top = flipY ? 1.0 - r.bottom : r.top;
  final bottom = flipY ? 1.0 - r.top : r.bottom;
  return Rect.fromLTRB(left, top, right, bottom);
}

bool _effectiveFlipX(ReaderTapZoneInvert invert, ReaderDirection direction) {
  final invertX =
      invert == ReaderTapZoneInvert.horizontal ||
      invert == ReaderTapZoneInvert.both;
  final rtlMirror = direction == ReaderDirection.rightToLeft;
  // Inversion is applied before reading-direction resolution; two horizontal
  // reflections compose via XOR.
  return invertX ^ rtlMirror;
}

bool _effectiveFlipY(ReaderTapZoneInvert invert) {
  return invert == ReaderTapZoneInvert.vertical ||
      invert == ReaderTapZoneInvert.both;
}

/// Returns the normalized `[0, 1] x [0, 1]` tap-zone regions for display in
/// the guide overlay and for hit testing.
List<TapZoneRegion> resolveTapZoneRegions({
  required ReaderTapZonePreset preset,
  required ReaderTapZoneInvert invert,
  required ReaderDirection direction,
}) {
  final base = _baseRegionsForPreset(preset, direction);
  final flipX = _effectiveFlipX(invert, direction);
  final flipY = _effectiveFlipY(invert);
  if (!flipX && !flipY) {
    return base;
  }
  return base
      .map(
        (region) => TapZoneRegion(
          rect: _transformRect(region.rect, flipX: flipX, flipY: flipY),
          action: region.action,
        ),
      )
      .toList(growable: false);
}

/// Maps normalized tap coordinates `(nx, ny)` in `[0, 1] x [0, 1]` to a
/// [ReaderTapZoneAction]. Inversion is applied before reading-direction
/// resolution.
ReaderTapZoneAction resolveTapZoneAction({
  required double nx,
  required double ny,
  required ReaderTapZonePreset preset,
  required ReaderTapZoneInvert invert,
  required ReaderDirection direction,
}) {
  if (!nx.isFinite || !ny.isFinite) {
    return ReaderTapZoneAction.none;
  }
  var x = nx.clamp(0.0, 1.0).toDouble();
  var y = ny.clamp(0.0, 1.0).toDouble();

  // Apply inversion before reading-direction resolution.
  if (invert == ReaderTapZoneInvert.horizontal ||
      invert == ReaderTapZoneInvert.both) {
    x = 1.0 - x;
  }
  if (invert == ReaderTapZoneInvert.vertical ||
      invert == ReaderTapZoneInvert.both) {
    y = 1.0 - y;
  }

  // Apply reading-direction horizontal mirror for RTL.
  if (direction == ReaderDirection.rightToLeft) {
    x = 1.0 - x;
  }

  final regions = _baseRegionsForPreset(preset, direction);
  for (final region in regions) {
    final r = region.rect;
    final inX = x >= r.left && (x < r.right || (r.right >= 1.0 && x <= 1.0));
    final inY = y >= r.top && (y < r.bottom || (r.bottom >= 1.0 && y <= 1.0));
    if (inX && inY) {
      return region.action;
    }
  }
  return ReaderTapZoneAction.none;
}
