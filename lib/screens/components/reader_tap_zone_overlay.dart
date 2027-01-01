import 'package:flutter/material.dart';

import '../../configs/appearance.dart' show AppAppearanceTheme;
import '../../configs/reader_direction.dart';
import 'reader_tap_zone_engine.dart';

const Key kReaderTapZoneOverlayKey = ValueKey<String>(
  'reader_tap_zone_overlay',
);

Color _tapZoneFillColor(ReaderTapZoneAction action) {
  switch (action) {
    case ReaderTapZoneAction.prev:
      return const Color(0x664CAF50);
    case ReaderTapZoneAction.next:
      return const Color(0x662196F3);
    case ReaderTapZoneAction.menu:
      return const Color(0x55424242);
    case ReaderTapZoneAction.none:
      return Colors.transparent;
  }
}

Color _tapZoneBorderColor(ReaderTapZoneAction action) {
  switch (action) {
    case ReaderTapZoneAction.prev:
      return const Color(0xCC81C784);
    case ReaderTapZoneAction.next:
      return const Color(0xCC64B5F6);
    case ReaderTapZoneAction.menu:
      return const Color(0xAAFFFFFF);
    case ReaderTapZoneAction.none:
      return Colors.transparent;
  }
}

/// Non-blocking translucent guide overlay rendering labeled tap-zone regions
/// (`上一页`, `菜单`, `下一页`) on reader open or during preset preview.
class ReaderTapZoneOverlay extends StatelessWidget {
  final bool visible;
  final ReaderTapZonePreset preset;
  final ReaderTapZoneInvert invert;
  final ReaderDirection direction;
  final bool reduceMotion;

  const ReaderTapZoneOverlay({
    super.key,
    required this.visible,
    required this.preset,
    required this.invert,
    required this.direction,
    this.reduceMotion = false,
  });

  @override
  Widget build(BuildContext context) {
    final regions = resolveTapZoneRegions(
      preset: preset,
      invert: invert,
      direction: direction,
    );
    return Positioned.fill(
      child: IgnorePointer(
        child: AnimatedOpacity(
          key: kReaderTapZoneOverlayKey,
          opacity: visible ? 1.0 : 0.0,
          duration: reduceMotion
              ? Duration.zero
              : const Duration(milliseconds: 220),
          child: LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              final width = constraints.maxWidth;
              final height = constraints.maxHeight;
              if (width <= 0 || height <= 0) {
                return const SizedBox.shrink();
              }
              return Stack(
                children: [
                  for (final region in regions)
                    if (region.action != ReaderTapZoneAction.none)
                      Positioned(
                        left: region.rect.left * width,
                        top: region.rect.top * height,
                        width: region.rect.width * width,
                        height: region.rect.height * height,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: _tapZoneFillColor(region.action),
                            border: Border.all(
                              color: _tapZoneBorderColor(region.action),
                              width: 1.0,
                            ),
                          ),
                          child: Center(
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0x99000000),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                readerTapZoneActionLabel(region.action),
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

/// Compact inline miniature diagram showing the active tap-zone layout inside
/// the reader settings sheet without bottom-sheet occlusion.
class ReaderTapZoneMiniPreview extends StatelessWidget {
  final ReaderTapZonePreset preset;
  final ReaderTapZoneInvert invert;
  final ReaderDirection direction;
  final bool enabled;
  final double width;
  final double height;

  const ReaderTapZoneMiniPreview({
    super.key,
    required this.preset,
    required this.invert,
    required this.direction,
    this.enabled = true,
    this.width = 76,
    this.height = 108,
  });

  @override
  Widget build(BuildContext context) {
    final isPureBlack =
        Theme.of(context).extension<AppAppearanceTheme>()?.pureBlackDarkMode ??
        false;
    final regions = resolveTapZoneRegions(
      preset: preset,
      invert: invert,
      direction: direction,
    );
    return Opacity(
      opacity: enabled ? 1.0 : 0.45,
      child: Container(
        width: width,
        height: height,
        decoration: BoxDecoration(
          color: isPureBlack ? Colors.black : const Color(0xFF141416),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: Colors.white24),
        ),
        clipBehavior: Clip.antiAlias,
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            final w = constraints.maxWidth;
            final h = constraints.maxHeight;
            if (w <= 0 || h <= 0) {
              return const SizedBox.shrink();
            }
            return Stack(
              children: [
                for (final region in regions)
                  if (region.action != ReaderTapZoneAction.none)
                    Positioned(
                      left: region.rect.left * w,
                      top: region.rect.top * h,
                      width: region.rect.width * w,
                      height: region.rect.height * h,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: _tapZoneFillColor(region.action),
                          border: Border.all(
                            color: _tapZoneBorderColor(region.action),
                            width: 0.75,
                          ),
                        ),
                        child: Center(
                          child: Padding(
                            padding: const EdgeInsets.all(2),
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                readerTapZoneActionLabel(region.action),
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 9,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
              ],
            );
          },
        ),
      ),
    );
  }
}
