import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../configs/pager_view_mode.dart';
import '../../configs/themes.dart'
    show appShouldReduceMotion, simpleModeEnabled;
import 'comic_list.dart'
    show
        comicListInfoRowHeight,
        comicListTitleAndCoverTitleHeight,
        resolveComicListCrossAxisCount;
import 'images.dart' show coverHeight, coverWidth;

const Key comicFeedSkeletonKey = Key('COMIC_FEED_SKELETON');
const Key homeScreenSkeletonKey = Key('HOME_SCREEN_SKELETON');
const Key shelfListSkeletonKey = Key('SHELF_LIST_SKELETON');

const double _kInfoModeMaxReadableWidth = 840.0;
const Duration _kSkeletonShimmerPeriod = Duration(milliseconds: 1350);
const Duration _kSkeletonFadeDuration = Duration(milliseconds: 180);

/// Resolves theme-aware tonal base and highlight colors for skeleton
/// placeholders across light, dark, monochrome, and pure-black themes.
({Color base, Color highlight}) skeletonPaletteOf(BuildContext context) {
  final theme = Theme.of(context);
  final scheme = theme.colorScheme;
  final isDark = theme.brightness == Brightness.dark;
  if (isDark) {
    return (
      base: Color.alphaBlend(
        scheme.onSurface.withValues(alpha: 0.09),
        scheme.surface,
      ),
      highlight: Color.alphaBlend(
        scheme.onSurface.withValues(alpha: 0.17),
        scheme.surface,
      ),
    );
  }
  return (
    base: Color.alphaBlend(
      scheme.onSurface.withValues(alpha: 0.09),
      scheme.surface,
    ),
    highlight: Color.alphaBlend(
      scheme.onSurface.withValues(alpha: 0.03),
      scheme.surface,
    ),
  );
}

/// Provides a single shared horizontal shimmer animation to descendant
/// [SkeletonBox] widgets. Automatically stops animation when
/// [appShouldReduceMotion] is true.
class SkeletonShimmerScope extends StatefulWidget {
  final Widget child;
  final String semanticLabel;

  const SkeletonShimmerScope({
    super.key,
    required this.child,
    this.semanticLabel = '加载中',
  });

  /// Returns the active shimmer animation (0.0..1.0) or null when reduced
  /// motion is active or no scope is present.
  static Animation<double>? maybeAnimationOf(BuildContext context) {
    return context
        .dependOnInheritedWidgetOfExactType<_SkeletonShimmerInherited>()
        ?.animation;
  }

  /// Whether shimmer animation is currently enabled in this scope.
  static bool isAnimatingOf(BuildContext context) {
    return maybeAnimationOf(context) != null;
  }

  @override
  State<SkeletonShimmerScope> createState() => _SkeletonShimmerScopeState();
}

class _SkeletonShimmerScopeState extends State<SkeletonShimmerScope>
    with SingleTickerProviderStateMixin {
  AnimationController? _controller;
  bool _reduceMotion = false;

  void _syncMotion(bool reduceMotion) {
    _reduceMotion = reduceMotion;
    if (reduceMotion) {
      _controller?.stop();
      _controller?.dispose();
      _controller = null;
      return;
    }
    _controller ??= AnimationController(
      vsync: this,
      duration: _kSkeletonShimmerPeriod,
    )..repeat();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncMotion(appShouldReduceMotion(context));
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final animation = _reduceMotion ? null : _controller;
    return Semantics(
      label: widget.semanticLabel,
      excludeSemantics: true,
      child: _SkeletonShimmerInherited(
        animation: animation,
        child: widget.child,
      ),
    );
  }
}

class _SkeletonShimmerInherited extends InheritedWidget {
  final Animation<double>? animation;

  const _SkeletonShimmerInherited({
    required this.animation,
    required super.child,
  });

  @override
  bool updateShouldNotify(_SkeletonShimmerInherited oldWidget) {
    return oldWidget.animation != animation;
  }
}

/// Switches between a skeleton placeholder and loaded content with a short
/// cross-fade when motion is enabled, or an instant swap when reduced motion
/// is active.
class SkeletonContentSwitcher extends StatelessWidget {
  final Widget child;

  const SkeletonContentSwitcher({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final reduceMotion = appShouldReduceMotion(context);
    return AnimatedSwitcher(
      duration: reduceMotion ? Duration.zero : _kSkeletonFadeDuration,
      reverseDuration: reduceMotion ? Duration.zero : _kSkeletonFadeDuration,
      switchInCurve: Curves.easeOut,
      switchOutCurve: Curves.easeIn,
      child: child,
    );
  }
}

/// Rounded rectangular (or circular) tonal placeholder with optional
/// motion-aware horizontal shimmer sweep driven by [SkeletonShimmerScope].
class SkeletonBox extends StatelessWidget {
  final double? width;
  final double? height;
  final BorderRadiusGeometry borderRadius;
  final BoxShape shape;

  const SkeletonBox({
    super.key,
    this.width,
    this.height,
    this.borderRadius = const BorderRadius.all(Radius.circular(8)),
    this.shape = BoxShape.rectangle,
  });

  @override
  Widget build(BuildContext context) {
    final palette = skeletonPaletteOf(context);
    final animation = SkeletonShimmerScope.maybeAnimationOf(context);
    final effectiveRadius = shape == BoxShape.circle ? null : borderRadius;

    if (animation == null) {
      return SizedBox(
        width: width,
        height: height,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: palette.base,
            shape: shape,
            borderRadius: effectiveRadius,
          ),
        ),
      );
    }

    return AnimatedBuilder(
      animation: animation,
      builder: (BuildContext context, Widget? _) {
        final slide = -1.5 + (animation.value * 3.0);
        return SizedBox(
          width: width,
          height: height,
          child: DecoratedBox(
            decoration: BoxDecoration(
              shape: shape,
              borderRadius: effectiveRadius,
              gradient: LinearGradient(
                begin: Alignment(slide - 0.8, -0.15),
                end: Alignment(slide + 0.8, 0.15),
                colors: <Color>[palette.base, palette.highlight, palette.base],
                stops: const <double>[0.15, 0.5, 0.85],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Convenience placeholder for a single line of text.
class SkeletonTextBar extends StatelessWidget {
  final double? width;
  final double height;
  final double radius;

  const SkeletonTextBar({
    super.key,
    this.width,
    this.height = 12,
    this.radius = 6,
  });

  @override
  Widget build(BuildContext context) {
    return SkeletonBox(
      width: width,
      height: height,
      borderRadius: BorderRadius.circular(radius),
    );
  }
}

/// Layout-matched skeleton preset for [ComicPager] stream and paged modes,
/// mirroring [ComicList] grid and list view modes.
class ComicFeedSkeleton extends StatelessWidget {
  const ComicFeedSkeleton({super.key = comicFeedSkeletonKey});

  @override
  Widget build(BuildContext context) {
    return SkeletonShimmerScope(
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final maxWidth =
              constraints.maxWidth.isFinite && constraints.maxWidth > 0
              ? constraints.maxWidth
              : MediaQuery.sizeOf(context).width;
          final maxHeight =
              constraints.maxHeight.isFinite && constraints.maxHeight > 0
              ? constraints.maxHeight
              : MediaQuery.sizeOf(context).height;
          final viewMode = currentPagerViewMode;
          final cardRadius = BorderRadius.circular(simpleModeEnabled ? 6 : 10);

          if (viewMode == PagerViewMode.info) {
            final rowHeight = comicListInfoRowHeight(context);
            final thumbWidth = 100.0 * coverWidth / coverHeight;
            final visibleRows = math.max(5, (maxHeight / rowHeight).ceil() + 1);
            final list = ListView.builder(
              physics: const NeverScrollableScrollPhysics(),
              padding: const EdgeInsets.only(top: 10, bottom: 16),
              itemCount: visibleRows,
              itemBuilder: (BuildContext context, int index) {
                return Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SkeletonBox(
                        width: thumbWidth,
                        height: 100,
                        borderRadius: cardRadius,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const SizedBox(height: 4),
                            const SkeletonTextBar(height: 15),
                            const SizedBox(height: 8),
                            FractionallySizedBox(
                              widthFactor: index.isEven ? 0.72 : 0.62,
                              alignment: Alignment.centerLeft,
                              child: const SkeletonTextBar(height: 14),
                            ),
                            const SizedBox(height: 14),
                            const Row(
                              children: [
                                SkeletonTextBar(width: 64, height: 11),
                                SizedBox(width: 10),
                                SkeletonTextBar(width: 48, height: 11),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                );
              },
            );
            if (maxWidth > _kInfoModeMaxReadableWidth) {
              return Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    maxWidth: _kInfoModeMaxReadableWidth,
                  ),
                  child: list,
                ),
              );
            }
            return list;
          }

          final cols = resolveComicListCrossAxisCount(
            context,
            containerWidth: maxWidth,
          );
          final isTitleAndCover = viewMode == PagerViewMode.titleAndCover;
          final horizontalPadding = isTitleAndCover ? 10.0 : 0.0;
          final tileW = math.max(
            1.0,
            (maxWidth - horizontalPadding * 2) / cols,
          );
          final coverH = tileW * coverHeight / coverWidth;
          final titleH = isTitleAndCover
              ? comicListTitleAndCoverTitleHeight(context)
              : 0.0;
          final rowHeight = math.max(1.0, coverH + titleH);
          final rowCount = math.max(3, (maxHeight / rowHeight).ceil());
          final itemCount = rowCount * cols;

          return GridView.builder(
            physics: const NeverScrollableScrollPhysics(),
            padding: isTitleAndCover
                ? const EdgeInsets.all(10.0)
                : EdgeInsets.zero,
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: cols,
              mainAxisExtent: rowHeight,
            ),
            itemCount: itemCount,
            itemBuilder: (BuildContext context, int index) {
              final coverWidget = Padding(
                padding: const EdgeInsets.all(4.0),
                child: SkeletonBox(borderRadius: cardRadius),
              );
              if (!isTitleAndCover) {
                return coverWidget;
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(height: coverH, child: coverWidget),
                  SizedBox(
                    height: titleH,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(6, 4, 6, 8),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.start,
                        children: [
                          const SkeletonTextBar(height: 12),
                          const SizedBox(height: 6),
                          FractionallySizedBox(
                            widthFactor: index % 3 == 0 ? 0.65 : 0.78,
                            child: const SkeletonTextBar(height: 12),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              );
            },
          );
        },
      ),
    );
  }
}

/// Layout-matched skeleton preset for [HomeScreen], mirroring the discovery
/// entry card and horizontal cover rails.
class HomeScreenSkeleton extends StatelessWidget {
  const HomeScreenSkeleton({super.key = homeScreenSkeletonKey});

  @override
  Widget build(BuildContext context) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final cardWidth = screenWidth < 360
        ? 106.0
        : screenWidth < 440
        ? 120.0
        : 130.0;
    final coverH = (cardWidth * coverHeight / coverWidth).roundToDouble();
    final textScale = MediaQuery.textScalerOf(context);
    final titleHeight = (textScale.scale(13) * 2 * 1.3).ceilToDouble() + 8;
    final railHeight = coverH + titleHeight + 8;
    final discoveryRadius = BorderRadius.circular(simpleModeEnabled ? 8 : 12);
    final coverRadius = BorderRadius.circular(simpleModeEnabled ? 6 : 10);
    final colors = Theme.of(context).colorScheme;

    return SkeletonShimmerScope(
      child: ListView(
        physics: const NeverScrollableScrollPhysics(),
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: colors.surfaceContainerLow,
                borderRadius: discoveryRadius,
              ),
              child: const Padding(
                padding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                child: Row(
                  children: [
                    SkeletonBox(
                      width: 34,
                      height: 34,
                      borderRadius: BorderRadius.all(Radius.circular(10)),
                    ),
                    SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Row(
                            children: [
                              SkeletonTextBar(width: 72, height: 14),
                              SizedBox(width: 8),
                              SkeletonTextBar(width: 54, height: 14, radius: 8),
                            ],
                          ),
                          SizedBox(height: 6),
                          FractionallySizedBox(
                            widthFactor: 0.82,
                            alignment: Alignment.centerLeft,
                            child: SkeletonTextBar(height: 11),
                          ),
                        ],
                      ),
                    ),
                    SizedBox(width: 8),
                    SkeletonBox(
                      width: 16,
                      height: 16,
                      borderRadius: BorderRadius.all(Radius.circular(4)),
                    ),
                  ],
                ),
              ),
            ),
          ),
          for (var sectionIndex = 0; sectionIndex < 3; sectionIndex++) ...[
            if (sectionIndex > 0)
              Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: simpleModeEnabled ? 0 : 14,
                ),
                child: const Divider(height: 1),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
              child: Row(
                children: [
                  SkeletonTextBar(
                    width: sectionIndex == 0 ? 96 : 112,
                    height: 16,
                  ),
                  const Spacer(),
                  const SkeletonTextBar(width: 44, height: 14),
                ],
              ),
            ),
            SizedBox(
              height: railHeight,
              child: ListView.separated(
                physics: const NeverScrollableScrollPhysics(),
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                itemCount: 4,
                separatorBuilder: (_, _) => const SizedBox(width: 10),
                itemBuilder: (BuildContext context, int index) {
                  return SizedBox(
                    width: cardWidth,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SkeletonBox(
                          width: cardWidth,
                          height: coverH,
                          borderRadius: coverRadius,
                        ),
                        const SizedBox(height: 8),
                        const SkeletonTextBar(height: 12),
                        const SizedBox(height: 5),
                        FractionallySizedBox(
                          widthFactor: index.isEven ? 0.68 : 0.78,
                          alignment: Alignment.centerLeft,
                          child: const SkeletonTextBar(height: 12),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Layout-matched skeleton preset for [ShelfScreen], mirroring the local
/// notice strip, filter chip row, and cover-thumbnail list rows.
class ShelfListSkeleton extends StatelessWidget {
  const ShelfListSkeleton({super.key = shelfListSkeletonKey});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isNarrow = MediaQuery.sizeOf(context).width < 380;
    final thumbWidth = isNarrow ? 58.0 : 68.0;
    final thumbHeight = isNarrow ? 78.0 : 90.0;
    final thumbRadius = BorderRadius.circular(simpleModeEnabled ? 6 : 8);

    return SkeletonShimmerScope(
      child: Column(
        children: [
          ColoredBox(
            color: colors.surfaceContainerLow,
            child: const Padding(
              padding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(
                children: [
                  SkeletonBox(width: 16, height: 16, shape: BoxShape.circle),
                  SizedBox(width: 8),
                  Expanded(
                    child: FractionallySizedBox(
                      widthFactor: 0.76,
                      alignment: Alignment.centerLeft,
                      child: SkeletonTextBar(height: 12),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(
            width: double.infinity,
            child: SingleChildScrollView(
              physics: NeverScrollableScrollPhysics(),
              scrollDirection: Axis.horizontal,
              padding: EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                children: [
                  SkeletonBox(
                    width: 68,
                    height: 32,
                    borderRadius: BorderRadius.all(Radius.circular(16)),
                  ),
                  SizedBox(width: 8),
                  SkeletonBox(
                    width: 82,
                    height: 32,
                    borderRadius: BorderRadius.all(Radius.circular(16)),
                  ),
                  SizedBox(width: 8),
                  SkeletonBox(
                    width: 74,
                    height: 32,
                    borderRadius: BorderRadius.all(Radius.circular(16)),
                  ),
                  SizedBox(width: 8),
                  SkeletonBox(
                    width: 88,
                    height: 32,
                    borderRadius: BorderRadius.all(Radius.circular(16)),
                  ),
                ],
              ),
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: ListView.builder(
              physics: const NeverScrollableScrollPhysics(),
              padding: const EdgeInsets.only(bottom: 24),
              itemCount: 6,
              itemBuilder: (BuildContext context, int index) {
                return DecoratedBox(
                  decoration: BoxDecoration(
                    border: Border(
                      bottom: BorderSide(
                        color: theme.dividerColor.withAlpha(140),
                      ),
                    ),
                  ),
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: isNarrow ? 10 : 12,
                      vertical: 10,
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SkeletonBox(
                          width: thumbWidth,
                          height: thumbHeight,
                          borderRadius: thumbRadius,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const SizedBox(height: 2),
                              FractionallySizedBox(
                                widthFactor: index.isEven ? 0.88 : 0.78,
                                alignment: Alignment.centerLeft,
                                child: const SkeletonTextBar(height: 15),
                              ),
                              const SizedBox(height: 8),
                              FractionallySizedBox(
                                widthFactor: 0.56,
                                alignment: Alignment.centerLeft,
                                child: const SkeletonTextBar(height: 12),
                              ),
                              const SizedBox(height: 10),
                              const Row(
                                children: [
                                  SkeletonBox(
                                    width: 52,
                                    height: 20,
                                    borderRadius: BorderRadius.all(
                                      Radius.circular(10),
                                    ),
                                  ),
                                  SizedBox(width: 6),
                                  SkeletonBox(
                                    width: 62,
                                    height: 20,
                                    borderRadius: BorderRadius.all(
                                      Radius.circular(10),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
