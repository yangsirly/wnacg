import 'package:flutter/material.dart';

import '../../configs/reader_direction.dart';
import 'reader_tap_zone_engine.dart';

const Key kReaderTapZoneOverlayKey = ValueKey<String>(
  'reader_tap_zone_overlay',
);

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

  Color _fillColorFor(ReaderTapZoneAction action) {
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

  Color _borderColorFor(ReaderTapZoneAction action) {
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

  @override
  Widget build(BuildContext context) {
    if (!visible) {
      return const SizedBox.shrink();
    }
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
                            color: _fillColorFor(region.action),
                            border: Border.all(
                              color: _borderColorFor(region.action),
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
