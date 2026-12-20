import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../configs/themes.dart' show appShouldReduceMotion;

/// Stable key for the collapsed last-row fade overlay that expands overflowing
/// tags in place when tapped.
const Key comicDetailTagsFadeRevealKey = Key('COMIC_DETAIL_TAGS_FADE_REVEAL');

/// Stable key for the unobtrusive bottom collapse action rendered when
/// overflowing tags are expanded.
const Key comicDetailTagsToggleKey = Key('COMIC_DETAIL_TAGS_TOGGLE');

/// Stable key for the unobtrusive top collapse action rendered only when an
/// expanded tag list is taller than the remaining viewport.
const Key comicDetailTagsTopToggleKey = Key('COMIC_DETAIL_TAGS_TOP_TOGGLE');

// Matches DetailPreview in lib/screens/components/detail_preview.dart:
// Padding(fromLTRB(20, 10, 20, 0)), 3 columns, 8px gap, height = width * 1.38.
const double _detailPreviewHorizontalPadding = 20.0;
const double _detailPreviewTopPadding = 10.0;
const int _detailPreviewColumns = 3;
const double _detailPreviewGap = 8.0;
const double _detailPreviewTileAspectRatio = 1.38;

// Standard FAB height (56) + bottom padding (24) + subtle breathing margin (4).
const double _floatingActionClearance = 84.0;
const double _tagSliverHorizontalPadding = 20.0;
const double _tagSliverTopPadding = 8.0;
const int _defaultMaxCollapsedRows = 3;
const int _compactViewportMaxCollapsedRows = 2;
const double _compactViewportHeightThreshold = 420.0;
const double _minEstimatedChipWidth = 20.0;
const int _minCollapsedCandidates = 16;
const double _minTallExpandThreshold = 160.0;
const double _singleLineBudgetThreshold = 96.0;
const double _minFadeTargetHeight = 36.0;
const double _fallbackFadeTargetHeight = 44.0;
const double _fadeDissolveProgressEnd = 0.65;
const double _layoutEpsilon = 0.01;
const double _geometryCacheTolerance = 0.5;

/// Displays detail tags directly inside a [CustomScrollView] sliver, folding
/// overflowing tags into a compact height that keeps the first preview row
/// visible when [reservePreview] is true.
class ComicDetailTagSliver extends StatefulWidget {
  const ComicDetailTagSliver({
    super.key,
    required this.tags,
    required this.tagBuilder,
    required this.reservePreview,
  });

  final List<String> tags;
  final Widget Function(String) tagBuilder;
  final bool reservePreview;

  @override
  State<ComicDetailTagSliver> createState() => _ComicDetailTagSliverState();
}

class _ComicDetailTagSliverState extends State<ComicDetailTagSliver>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final CurvedAnimation _expandAnimation;
  late final FocusNode _fadeRevealFocusNode;
  late final FocusNode _topCollapseFocusNode;
  bool _expanded = false;
  bool _pendingFadeFocusable = false;
  bool _pendingTopCollapseFocusable = false;
  bool _focusSyncScheduled = false;
  double? _scrollOffsetBeforeExpand;
  int _buildRevision = 0;
  int _cachedRevision = -1;
  double? _cachedCrossAxisExtent;
  double? _cachedViewportMainAxisExtent;
  double? _cachedPrecedingScrollExtent;
  Widget? _cachedSliver;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
      reverseDuration: const Duration(milliseconds: 180),
    );
    _expandAnimation = CurvedAnimation(
      parent: _controller,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    _fadeRevealFocusNode = FocusNode(
      debugLabel: 'comic_detail_tags_fade_reveal',
    );
    _topCollapseFocusNode = FocusNode(
      debugLabel: 'comic_detail_tags_top_collapse',
    );
    _controller.addStatusListener(_handleAnimationStatus);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_controller.isAnimating && appShouldReduceMotion(context)) {
      _controller.value = _expanded ? 1.0 : 0.0;
    }
  }

  @override
  void didUpdateWidget(covariant ComicDetailTagSliver oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.tags.isEmpty && (_expanded || _controller.value != 0.0)) {
      _expanded = false;
      _scrollOffsetBeforeExpand = null;
      _controller.value = 0.0;
    }
    _cachedSliver = null;
  }

  @override
  void dispose() {
    _controller.removeStatusListener(_handleAnimationStatus);
    _expandAnimation.dispose();
    _controller.dispose();
    _fadeRevealFocusNode.dispose();
    _topCollapseFocusNode.dispose();
    super.dispose();
  }

  void _handleAnimationStatus(AnimationStatus status) {
    if (!mounted) return;
    if (status == AnimationStatus.dismissed && !_expanded) {
      setState(() {});
    }
  }

  void _handleInteractiveFlagsChanged(bool fadeActive, bool topCollapseActive) {
    _pendingFadeFocusable = fadeActive;
    _pendingTopCollapseFocusable = topCollapseActive;
    if (_focusSyncScheduled) return;
    _focusSyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _focusSyncScheduled = false;
      if (!mounted) return;
      if (_fadeRevealFocusNode.canRequestFocus != _pendingFadeFocusable) {
        _fadeRevealFocusNode.canRequestFocus = _pendingFadeFocusable;
        if (!_pendingFadeFocusable && _fadeRevealFocusNode.hasFocus) {
          _fadeRevealFocusNode.unfocus();
        }
      }
      if (_topCollapseFocusNode.canRequestFocus !=
          _pendingTopCollapseFocusable) {
        _topCollapseFocusNode.canRequestFocus = _pendingTopCollapseFocusable;
        if (!_pendingTopCollapseFocusable && _topCollapseFocusNode.hasFocus) {
          _topCollapseFocusNode.unfocus();
        }
      }
    });
  }

  ScrollPosition? _currentScrollPosition() {
    final position = Scrollable.maybeOf(context)?.position;
    if (position == null || !position.hasPixels) return null;
    return position;
  }

  void _restoreScrollAfterCollapse(bool reduceMotion) {
    final position = _currentScrollPosition();
    final savedOffset = _scrollOffsetBeforeExpand;
    _scrollOffsetBeforeExpand = null;
    if (position == null) return;
    final preceding = _cachedPrecedingScrollExtent ?? 0.0;
    final tagsAnchor = math.max(0.0, preceding - 16.0);
    final desired = savedOffset ?? tagsAnchor;
    final minExtent = position.hasContentDimensions
        ? position.minScrollExtent
        : 0.0;
    final target = desired.clamp(minExtent, position.pixels);
    if (position.pixels <= target + _geometryCacheTolerance) {
      return;
    }
    if (reduceMotion) {
      position.jumpTo(target);
      return;
    }
    position
        .animateTo(
          target,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
        )
        .ignore();
  }

  void _toggleExpanded(bool reduceMotion) {
    final nextExpanded = !_expanded;
    if (nextExpanded) {
      _scrollOffsetBeforeExpand = _currentScrollPosition()?.pixels;
    } else {
      _restoreScrollAfterCollapse(reduceMotion);
    }
    if (reduceMotion) {
      _expanded = nextExpanded;
      _controller.value = nextExpanded ? 1.0 : 0.0;
      setState(() {});
      return;
    }
    setState(() {
      _expanded = nextExpanded;
    });
    if (nextExpanded) {
      _controller.forward();
    } else {
      _controller.reverse();
    }
  }

  bool _sameLayoutGeometry(
    double crossAxisExtent,
    double viewportMainAxisExtent,
    double precedingScrollExtent,
  ) {
    final cachedCross = _cachedCrossAxisExtent;
    final cachedViewport = _cachedViewportMainAxisExtent;
    final cachedPreceding = _cachedPrecedingScrollExtent;
    if (cachedCross == null ||
        cachedViewport == null ||
        cachedPreceding == null) {
      return false;
    }
    return (cachedCross - crossAxisExtent).abs() < _geometryCacheTolerance &&
        (cachedViewport - viewportMainAxisExtent).abs() <
            _geometryCacheTolerance &&
        (cachedPreceding - precedingScrollExtent).abs() <
            _geometryCacheTolerance;
  }

  double _estimateFirstPreviewRowExtent(double crossAxisExtent) {
    final gridWidth = math.max(
      0.0,
      crossAxisExtent - _detailPreviewHorizontalPadding * 2,
    );
    final tileWidth = math.max(
      1.0,
      (gridWidth - (_detailPreviewColumns - 1) * _detailPreviewGap) /
          _detailPreviewColumns,
    );
    return _detailPreviewTopPadding + tileWidth * _detailPreviewTileAspectRatio;
  }

  ({double wrapHeightBudget, int maxCollapsedRows}) _computeCollapsedBudget({
    required double crossAxisExtent,
    required double viewportMainAxisExtent,
    required double precedingScrollExtent,
    required double bottomInset,
  }) {
    if (!widget.reservePreview) {
      final maxRows =
          viewportMainAxisExtent > 0 &&
              viewportMainAxisExtent < _compactViewportHeightThreshold
          ? _compactViewportMaxCollapsedRows
          : _defaultMaxCollapsedRows;
      return (wrapHeightBudget: double.infinity, maxCollapsedRows: maxRows);
    }
    final firstPreviewRowExtent = _estimateFirstPreviewRowExtent(
      crossAxisExtent,
    );
    final availableForSliver =
        viewportMainAxisExtent -
        precedingScrollExtent -
        firstPreviewRowExtent -
        bottomInset -
        _floatingActionClearance;
    final wrapHeightBudget = math.max(
      0.0,
      availableForSliver - _tagSliverTopPadding,
    );
    return (
      wrapHeightBudget: wrapHeightBudget,
      maxCollapsedRows: _defaultMaxCollapsedRows,
    );
  }

  int _collapsedCandidateCount(double innerWidth, int maxCollapsedRows) {
    final maxPerRow = math.max(1, (innerWidth / _minEstimatedChipWidth).ceil());
    final conservative = math.max(
      _minCollapsedCandidates,
      maxPerRow * maxCollapsedRows + 1,
    );
    return math.min(widget.tags.length, conservative);
  }

  @override
  Widget build(BuildContext context) {
    if (widget.tags.isEmpty) {
      return const SliverToBoxAdapter(child: SizedBox.shrink());
    }
    _buildRevision++;
    final revision = _buildRevision;
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final textScaler = MediaQuery.textScalerOf(context);
    final textScaleFactor = math.max(1.0, textScaler.scale(14.0) / 14.0);
    final textDirection = Directionality.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final surfaceColor = theme.scaffoldBackgroundColor;
    final reduceMotion = appShouldReduceMotion(context);
    final buildFullList = _expanded || !_controller.isDismissed;

    return SliverLayoutBuilder(
      builder: (BuildContext context, SliverConstraints constraints) {
        final crossAxisExtent = constraints.crossAxisExtent.isFinite
            ? math.max(0.0, constraints.crossAxisExtent)
            : 0.0;
        final viewportMainAxisExtent =
            constraints.viewportMainAxisExtent.isFinite
            ? math.max(0.0, constraints.viewportMainAxisExtent)
            : 0.0;
        final precedingScrollExtent = constraints.precedingScrollExtent.isFinite
            ? math.max(0.0, constraints.precedingScrollExtent)
            : 0.0;

        if (_cachedSliver != null &&
            _cachedRevision == revision &&
            _sameLayoutGeometry(
              crossAxisExtent,
              viewportMainAxisExtent,
              precedingScrollExtent,
            )) {
          return _cachedSliver!;
        }

        final horizontalPadding = math.min(
          _tagSliverHorizontalPadding,
          math.max(0.0, (crossAxisExtent - 120.0) / 2.0),
        );
        final innerWidth = math.max(
          0.0,
          crossAxisExtent - horizontalPadding * 2.0,
        );
        final budget = _computeCollapsedBudget(
          crossAxisExtent: crossAxisExtent,
          viewportMainAxisExtent: viewportMainAxisExtent,
          precedingScrollExtent: precedingScrollExtent,
          bottomInset: bottomInset,
        );
        final visibleTagLimit = buildFullList
            ? widget.tags.length
            : _collapsedCandidateCount(innerWidth, budget.maxCollapsedRows);
        final remainingViewport =
            viewportMainAxisExtent -
            precedingScrollExtent -
            bottomInset -
            _floatingActionClearance;
        final tallExpandThreshold = math.max(
          _minTallExpandThreshold,
          remainingViewport,
        );
        final compactSingleLineChips =
            !_expanded &&
            widget.tags.length > 1 &&
            widget.reservePreview &&
            budget.wrapHeightBudget <
                _singleLineBudgetThreshold * textScaleFactor;

        final children = <Widget>[
          for (var i = 0; i < visibleTagLimit; i++)
            if (compactSingleLineChips)
              // Keep every collapsed chip to one line on tight viewports so at
              // least one clear row stays actionable above the fade reveal row
              // while the first preview row remains visible.
              DefaultTextStyle.merge(
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.ellipsis,
                child: ClipRect(child: widget.tagBuilder(widget.tags[i])),
              )
            else
              widget.tagBuilder(widget.tags[i]),
          if (buildFullList) ...<Widget>[
            _TagCollapseAction(
              key: comicDetailTagsTopToggleKey,
              colorScheme: colorScheme,
              focusNode: _topCollapseFocusNode,
              minWidth: 72.0,
              minHeight: 36.0,
              onPressed: () => _toggleExpanded(reduceMotion),
            ),
            _TagCollapseAction(
              key: comicDetailTagsToggleKey,
              colorScheme: colorScheme,
              minWidth: 96.0,
              minHeight: 36.0,
              onPressed: () => _toggleExpanded(reduceMotion),
            ),
          ],
          _TagFadeRevealOverlay(
            key: comicDetailTagsFadeRevealKey,
            surfaceColor: surfaceColor,
            colorScheme: colorScheme,
            expandAnimation: _expandAnimation,
            focusNode: _fadeRevealFocusNode,
            interactive: !_expanded,
            onTap: () => _toggleExpanded(reduceMotion),
          ),
        ];

        final sliver = SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              horizontalPadding,
              _tagSliverTopPadding,
              horizontalPadding,
              0.0,
            ),
            child: _CollapsibleTagWrap(
              collapsedHeightBudget: budget.wrapHeightBudget,
              maxCollapsedRows: budget.maxCollapsedRows,
              totalTagCount: widget.tags.length,
              tallExpandThreshold: tallExpandThreshold,
              hasCollapseControls: buildFullList,
              isExpanded: _expanded,
              textDirection: textDirection,
              expandAnimation: _expandAnimation,
              onInteractiveFlagsChanged: _handleInteractiveFlagsChanged,
              children: children,
            ),
          ),
        );

        _cachedRevision = revision;
        _cachedCrossAxisExtent = crossAxisExtent;
        _cachedViewportMainAxisExtent = viewportMainAxisExtent;
        _cachedPrecedingScrollExtent = precedingScrollExtent;
        _cachedSliver = sliver;
        return sliver;
      },
    );
  }
}

class _TagFadeRevealOverlay extends StatelessWidget {
  const _TagFadeRevealOverlay({
    super.key,
    required this.surfaceColor,
    required this.colorScheme,
    required this.expandAnimation,
    required this.focusNode,
    required this.interactive,
    required this.onTap,
  });

  final Color surfaceColor;
  final ColorScheme colorScheme;
  final Animation<double> expandAnimation;
  final FocusNode focusNode;
  final bool interactive;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      container: true,
      button: true,
      expanded: false,
      label: '展开全部标签',
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          focusNode: focusNode,
          canRequestFocus: interactive,
          onTap: interactive ? onTap : null,
          borderRadius: const BorderRadius.all(Radius.circular(8.0)),
          focusColor: colorScheme.primary.withValues(alpha: 0.12),
          hoverColor: colorScheme.onSurface.withValues(alpha: 0.04),
          splashColor: colorScheme.onSurface.withValues(alpha: 0.08),
          highlightColor: colorScheme.onSurface.withValues(alpha: 0.05),
          child: AnimatedBuilder(
            animation: expandAnimation,
            builder: (BuildContext context, Widget? child) {
              final strength =
                  (1.0 - expandAnimation.value / _fadeDissolveProgressEnd)
                      .clamp(0.0, 1.0);
              return DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: const <double>[0.0, 0.32, 0.68, 1.0],
                    colors: <Color>[
                      surfaceColor.withValues(alpha: 0.0),
                      surfaceColor.withValues(alpha: 0.16 * strength),
                      surfaceColor.withValues(alpha: 0.72 * strength),
                      surfaceColor.withValues(alpha: strength),
                    ],
                  ),
                ),
                child: const SizedBox.expand(),
              );
            },
          ),
        ),
      ),
    );
  }
}

class _TagCollapseAction extends StatelessWidget {
  const _TagCollapseAction({
    super.key,
    required this.colorScheme,
    this.focusNode,
    required this.minWidth,
    required this.minHeight,
    required this.onPressed,
  });

  final ColorScheme colorScheme;
  final FocusNode? focusNode;
  final double minWidth;
  final double minHeight;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final foreground = colorScheme.onSurfaceVariant.withValues(alpha: 0.78);
    return Semantics(
      container: true,
      button: true,
      expanded: true,
      label: '收起标签',
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          focusNode: focusNode,
          onTap: onPressed,
          borderRadius: const BorderRadius.all(Radius.circular(16.0)),
          focusColor: colorScheme.primary.withValues(alpha: 0.12),
          hoverColor: colorScheme.onSurface.withValues(alpha: 0.05),
          splashColor: colorScheme.onSurface.withValues(alpha: 0.08),
          highlightColor: colorScheme.onSurface.withValues(alpha: 0.04),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minWidth: minWidth,
              minHeight: minHeight,
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: 12.0,
                vertical: 6.0,
              ),
              child: ExcludeSemantics(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      Icons.keyboard_arrow_up_rounded,
                      size: 18.0,
                      color: foreground,
                    ),
                    const SizedBox(width: 2.0),
                    Flexible(
                      child: Text(
                        '收起',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        softWrap: false,
                        style: TextStyle(
                          fontSize: 12.0,
                          fontWeight: FontWeight.w500,
                          color: foreground,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

typedef _InteractiveFlagsCallback =
    void Function(bool fadeActive, bool topCollapseActive);

class _CollapsibleTagWrap extends MultiChildRenderObjectWidget {
  const _CollapsibleTagWrap({
    required this.collapsedHeightBudget,
    required this.maxCollapsedRows,
    required this.totalTagCount,
    required this.tallExpandThreshold,
    required this.hasCollapseControls,
    required this.isExpanded,
    required this.textDirection,
    required this.expandAnimation,
    required this.onInteractiveFlagsChanged,
    required super.children,
  });

  final double collapsedHeightBudget;
  final int maxCollapsedRows;
  final int totalTagCount;
  final double tallExpandThreshold;
  final bool hasCollapseControls;
  final bool isExpanded;
  final TextDirection textDirection;
  final Animation<double> expandAnimation;
  final _InteractiveFlagsCallback onInteractiveFlagsChanged;

  @override
  _RenderCollapsibleTagWrap createRenderObject(BuildContext context) {
    return _RenderCollapsibleTagWrap(
      collapsedHeightBudget: collapsedHeightBudget,
      maxCollapsedRows: maxCollapsedRows,
      totalTagCount: totalTagCount,
      tallExpandThreshold: tallExpandThreshold,
      hasCollapseControls: hasCollapseControls,
      isExpanded: isExpanded,
      textDirection: textDirection,
      expandAnimation: expandAnimation,
      onInteractiveFlagsChanged: onInteractiveFlagsChanged,
    );
  }

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderCollapsibleTagWrap renderObject,
  ) {
    renderObject
      ..collapsedHeightBudget = collapsedHeightBudget
      ..maxCollapsedRows = maxCollapsedRows
      ..totalTagCount = totalTagCount
      ..tallExpandThreshold = tallExpandThreshold
      ..hasCollapseControls = hasCollapseControls
      ..isExpanded = isExpanded
      ..textDirection = textDirection
      ..expandAnimation = expandAnimation
      ..onInteractiveFlagsChanged = onInteractiveFlagsChanged;
  }
}

class _TagWrapParentData extends ContainerBoxParentData<RenderBox> {}

class _TagRow {
  _TagRow(this.top);

  final double top;
  final List<RenderBox> items = <RenderBox>[];
  double width = 0.0;
  double height = 0.0;
}

class _RenderCollapsibleTagWrap extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _TagWrapParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _TagWrapParentData> {
  _RenderCollapsibleTagWrap({
    required double collapsedHeightBudget,
    required int maxCollapsedRows,
    required int totalTagCount,
    required double tallExpandThreshold,
    required bool hasCollapseControls,
    required bool isExpanded,
    required TextDirection textDirection,
    required Animation<double> expandAnimation,
    required this.onInteractiveFlagsChanged,
  }) : _collapsedHeightBudget = collapsedHeightBudget,
       _maxCollapsedRows = maxCollapsedRows,
       _totalTagCount = totalTagCount,
       _tallExpandThreshold = tallExpandThreshold,
       _hasCollapseControls = hasCollapseControls,
       _isExpanded = isExpanded,
       _textDirection = textDirection,
       _expandAnimation = expandAnimation;

  double _collapsedHeightBudget;
  double get collapsedHeightBudget => _collapsedHeightBudget;
  set collapsedHeightBudget(double value) {
    if (_collapsedHeightBudget == value) return;
    _collapsedHeightBudget = value;
    markNeedsLayout();
  }

  int _maxCollapsedRows;
  int get maxCollapsedRows => _maxCollapsedRows;
  set maxCollapsedRows(int value) {
    if (_maxCollapsedRows == value) return;
    _maxCollapsedRows = value;
    markNeedsLayout();
  }

  int _totalTagCount;
  int get totalTagCount => _totalTagCount;
  set totalTagCount(int value) {
    if (_totalTagCount == value) return;
    _totalTagCount = value;
    markNeedsLayout();
  }

  double _tallExpandThreshold;
  double get tallExpandThreshold => _tallExpandThreshold;
  set tallExpandThreshold(double value) {
    if (_tallExpandThreshold == value) return;
    _tallExpandThreshold = value;
    markNeedsLayout();
  }

  bool _hasCollapseControls;
  bool get hasCollapseControls => _hasCollapseControls;
  set hasCollapseControls(bool value) {
    if (_hasCollapseControls == value) return;
    _hasCollapseControls = value;
    markNeedsLayout();
  }

  bool _isExpanded;
  bool get isExpanded => _isExpanded;
  set isExpanded(bool value) {
    if (_isExpanded == value) return;
    _isExpanded = value;
    markNeedsLayout();
  }

  TextDirection _textDirection;
  TextDirection get textDirection => _textDirection;
  set textDirection(TextDirection value) {
    if (_textDirection == value) return;
    _textDirection = value;
    markNeedsLayout();
  }

  Animation<double> _expandAnimation;
  Animation<double> get expandAnimation => _expandAnimation;
  set expandAnimation(Animation<double> value) {
    if (identical(_expandAnimation, value)) return;
    if (attached) {
      _expandAnimation.removeListener(_handleAnimationTick);
    }
    _expandAnimation = value;
    if (attached) {
      _expandAnimation.addListener(_handleAnimationTick);
    }
    markNeedsLayout();
  }

  _InteractiveFlagsCallback onInteractiveFlagsChanged;

  final LayerHandle<ClipRectLayer> _clipRectLayer =
      LayerHandle<ClipRectLayer>();
  final List<RenderBox> _paintChildren = <RenderBox>[];
  final List<RenderBox> _interactiveChildren = <RenderBox>[];
  bool _needsClip = false;
  bool? _lastReportedFadeActive;
  bool? _lastReportedTopCollapseActive;

  void _handleAnimationTick() {
    markNeedsLayout();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _expandAnimation.addListener(_handleAnimationTick);
  }

  @override
  void detach() {
    _expandAnimation.removeListener(_handleAnimationTick);
    super.detach();
  }

  @override
  void dispose() {
    _clipRectLayer.layer = null;
    super.dispose();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _TagWrapParentData) {
      child.parentData = _TagWrapParentData();
    }
  }

  @override
  void performLayout() {
    final maxWidth = constraints.maxWidth.isFinite
        ? math.max(0.0, constraints.maxWidth)
        : 0.0;
    final childConstraints = BoxConstraints(
      minWidth: 0.0,
      maxWidth: maxWidth,
      minHeight: 0.0,
      maxHeight: double.infinity,
    );
    const zeroConstraints = BoxConstraints.tightFor(width: 0.0, height: 0.0);

    final allChildren = <RenderBox>[];
    var child = firstChild;
    while (child != null) {
      allChildren.add(child);
      child = childAfter(child);
    }

    RenderBox? fadeOverlay;
    RenderBox? bottomCollapse;
    RenderBox? topCollapse;
    final List<RenderBox> chips;
    if (_hasCollapseControls && allChildren.length >= 3) {
      fadeOverlay = allChildren[allChildren.length - 1];
      bottomCollapse = allChildren[allChildren.length - 2];
      topCollapse = allChildren[allChildren.length - 3];
      chips = allChildren.sublist(0, allChildren.length - 3);
    } else if (allChildren.isNotEmpty) {
      fadeOverlay = allChildren.last;
      chips = allChildren.sublist(0, allChildren.length - 1);
    } else {
      chips = const <RenderBox>[];
    }

    if (chips.isEmpty) {
      topCollapse?.layout(zeroConstraints, parentUsesSize: true);
      bottomCollapse?.layout(zeroConstraints, parentUsesSize: true);
      fadeOverlay?.layout(zeroConstraints, parentUsesSize: true);
      _updateRenderLists(
        paint: const <RenderBox>[],
        interactive: const <RenderBox>[],
        needsClip: false,
      );
      _reportInteractiveFlags(fadeActive: false, topCollapseActive: false);
      size = constraints.constrain(Size(maxWidth, 0.0));
      return;
    }

    for (final chip in chips) {
      chip.layout(childConstraints, parentUsesSize: true);
    }

    final naturalRows = _packRows(chips, maxWidth);
    final naturalTotalHeight = naturalRows.last.top + naturalRows.last.height;
    final hasUnbuiltTags = chips.length < _totalTagCount;
    final exceedsRows = naturalRows.length > _maxCollapsedRows;
    final exceedsBudget =
        naturalRows.length > 1 &&
        naturalTotalHeight > _collapsedHeightBudget + _layoutEpsilon;
    final hasOverflow = hasUnbuiltTags || exceedsRows || exceedsBudget;

    if (!hasOverflow) {
      topCollapse?.layout(zeroConstraints, parentUsesSize: true);
      bottomCollapse?.layout(zeroConstraints, parentUsesSize: true);
      fadeOverlay?.layout(zeroConstraints, parentUsesSize: true);
      _positionRows(naturalRows, maxWidth);
      _updateRenderLists(paint: chips, interactive: chips, needsClip: false);
      _reportInteractiveFlags(fadeActive: false, topCollapseActive: false);
      size = constraints.constrain(Size(maxWidth, naturalTotalHeight));
      return;
    }

    final collapsedRows = _selectCollapsedRows(naturalRows);
    final lastCollapsedRow = collapsedRows.last;
    final collapsedHeight = lastCollapsedRow.top + lastCollapsedRow.height;
    final fadeHeight = lastCollapsedRow.height >= _minFadeTargetHeight
        ? lastCollapsedRow.height
        : math.min(collapsedHeight, _fallbackFadeTargetHeight);
    final progress = _expandAnimation.value.clamp(0.0, 1.0);

    if (progress <= 0.0) {
      topCollapse?.layout(zeroConstraints, parentUsesSize: true);
      bottomCollapse?.layout(zeroConstraints, parentUsesSize: true);
      _positionRows(collapsedRows, maxWidth);
      if (fadeOverlay != null) {
        fadeOverlay.layout(
          BoxConstraints.tightFor(width: maxWidth, height: fadeHeight),
          parentUsesSize: true,
        );
        (fadeOverlay.parentData! as _TagWrapParentData).offset = Offset(
          0.0,
          math.max(0.0, collapsedHeight - fadeHeight),
        );
      }
      final collapsedChips = _flattenRows(collapsedRows);
      final clearChips = collapsedRows.length > 1
          ? _flattenRows(collapsedRows.sublist(0, collapsedRows.length - 1))
          : const <RenderBox>[];
      final fadeActive = fadeOverlay != null && !_isExpanded;
      _updateRenderLists(
        paint: <RenderBox>[
          ...collapsedChips,
          ?fadeOverlay,
        ],
        interactive: <RenderBox>[...clearChips, if (fadeActive) fadeOverlay],
        needsClip: false,
      );
      _reportInteractiveFlags(fadeActive: fadeActive, topCollapseActive: false);
      size = constraints.constrain(Size(maxWidth, collapsedHeight));
      return;
    }

    bottomCollapse?.layout(childConstraints, parentUsesSize: true);
    topCollapse?.layout(childConstraints, parentUsesSize: true);
    final bottomHeight = bottomCollapse?.size.height ?? 0.0;
    final baseExpandedHeight = naturalTotalHeight + bottomHeight;
    final showTopCollapse =
        topCollapse != null &&
        baseExpandedHeight > _tallExpandThreshold + _layoutEpsilon;
    final topHeight = showTopCollapse ? topCollapse.size.height : 0.0;
    final expandedHeight = baseExpandedHeight + topHeight;
    final currentTopOffset = topHeight * progress;

    _positionRows(naturalRows, maxWidth, yOffset: currentTopOffset);
    if (showTopCollapse) {
      final isRtl = _textDirection == TextDirection.rtl;
      final topX = isRtl
          ? 0.0
          : math.max(0.0, maxWidth - topCollapse.size.width);
      (topCollapse.parentData! as _TagWrapParentData).offset = Offset(
        topX,
        currentTopOffset - topHeight,
      );
    }
    if (bottomCollapse != null) {
      final bottomX = math.max(
        0.0,
        (maxWidth - bottomCollapse.size.width) / 2.0,
      );
      (bottomCollapse.parentData! as _TagWrapParentData).offset = Offset(
        bottomX,
        currentTopOffset + naturalTotalHeight,
      );
    }

    final expandedChildren = <RenderBox>[
      if (showTopCollapse) topCollapse,
      ...chips,
      ?bottomCollapse,
    ];

    if (progress >= 1.0) {
      fadeOverlay?.layout(zeroConstraints, parentUsesSize: true);
      _updateRenderLists(
        paint: expandedChildren,
        interactive: expandedChildren,
        needsClip: false,
      );
      _reportInteractiveFlags(
        fadeActive: false,
        topCollapseActive: showTopCollapse,
      );
      size = constraints.constrain(Size(maxWidth, expandedHeight));
      return;
    }

    final currentHeight =
        lerpDouble(collapsedHeight, expandedHeight, progress) ?? expandedHeight;
    final clampedHeight = math.max(0.0, currentHeight);
    final showFade =
        fadeOverlay != null && progress < _fadeDissolveProgressEnd;
    if (fadeOverlay != null) {
      if (showFade) {
        final activeFadeHeight = math.min(clampedHeight, fadeHeight);
        fadeOverlay.layout(
          BoxConstraints.tightFor(width: maxWidth, height: activeFadeHeight),
          parentUsesSize: true,
        );
        (fadeOverlay.parentData! as _TagWrapParentData).offset = Offset(
          0.0,
          math.max(0.0, clampedHeight - activeFadeHeight),
        );
      } else {
        fadeOverlay.layout(zeroConstraints, parentUsesSize: true);
      }
    }

    _updateRenderLists(
      paint: <RenderBox>[...expandedChildren, if (showFade) fadeOverlay],
      interactive: expandedChildren,
      needsClip: true,
    );
    _reportInteractiveFlags(
      fadeActive: false,
      topCollapseActive: showTopCollapse && _isExpanded,
    );
    size = constraints.constrain(Size(maxWidth, clampedHeight));
  }

  List<_TagRow> _packRows(List<RenderBox> chips, double maxWidth) {
    final rows = <_TagRow>[];
    var y = 0.0;
    var currentRow = _TagRow(0.0);
    for (final chip in chips) {
      final chipSize = chip.size;
      if (currentRow.items.isNotEmpty &&
          currentRow.width + chipSize.width > maxWidth + _layoutEpsilon) {
        rows.add(currentRow);
        y += currentRow.height;
        currentRow = _TagRow(y);
      }
      currentRow.items.add(chip);
      currentRow.width += chipSize.width;
      if (chipSize.height > currentRow.height) {
        currentRow.height = chipSize.height;
      }
    }
    if (currentRow.items.isNotEmpty) {
      rows.add(currentRow);
    }
    return rows;
  }

  List<_TagRow> _selectCollapsedRows(List<_TagRow> naturalRows) {
    final maxRowIndex = math.min(naturalRows.length, _maxCollapsedRows) - 1;
    var lastRowIndex = 0;
    for (var i = 1; i <= maxRowIndex; i++) {
      final row = naturalRows[i];
      if (row.top + row.height <= _collapsedHeightBudget + _layoutEpsilon) {
        lastRowIndex = i;
      } else {
        break;
      }
    }
    return naturalRows.sublist(0, lastRowIndex + 1);
  }

  List<RenderBox> _flattenRows(List<_TagRow> rows) {
    return <RenderBox>[for (final row in rows) ...row.items];
  }

  void _updateRenderLists({
    required List<RenderBox> paint,
    required List<RenderBox> interactive,
    required bool needsClip,
  }) {
    var semanticsChanged =
        _needsClip != needsClip ||
        _interactiveChildren.length != interactive.length;
    if (!semanticsChanged) {
      for (var i = 0; i < interactive.length; i++) {
        if (!identical(_interactiveChildren[i], interactive[i])) {
          semanticsChanged = true;
          break;
        }
      }
    }
    _paintChildren
      ..clear()
      ..addAll(paint);
    _interactiveChildren
      ..clear()
      ..addAll(interactive);
    _needsClip = needsClip;
    if (semanticsChanged || _needsClip) {
      markNeedsSemanticsUpdate();
    }
  }

  void _reportInteractiveFlags({
    required bool fadeActive,
    required bool topCollapseActive,
  }) {
    if (_lastReportedFadeActive == fadeActive &&
        _lastReportedTopCollapseActive == topCollapseActive) {
      return;
    }
    _lastReportedFadeActive = fadeActive;
    _lastReportedTopCollapseActive = topCollapseActive;
    onInteractiveFlagsChanged(fadeActive, topCollapseActive);
  }

  void _positionRows(
    List<_TagRow> rows,
    double maxWidth, {
    double yOffset = 0.0,
  }) {
    final isRtl = _textDirection == TextDirection.rtl;
    for (final row in rows) {
      var x = isRtl ? maxWidth : 0.0;
      for (final item in row.items) {
        final itemSize = item.size;
        final dx = isRtl ? x - itemSize.width : x;
        final dy = yOffset + row.top + (row.height - itemSize.height) / 2.0;
        (item.parentData! as _TagWrapParentData).offset = Offset(dx, dy);
        x = isRtl ? dx : dx + itemSize.width;
      }
    }
  }

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) {
    return defaultComputeDistanceToFirstActualBaseline(baseline);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    void paintVisible(PaintingContext context, Offset offset) {
      for (final child in _paintChildren) {
        final parentData = child.parentData! as _TagWrapParentData;
        context.paintChild(child, parentData.offset + offset);
      }
    }

    if (_needsClip) {
      _clipRectLayer.layer = context.pushClipRect(
        needsCompositing,
        offset,
        Offset.zero & size,
        paintVisible,
        oldLayer: _clipRectLayer.layer,
      );
    } else {
      _clipRectLayer.layer = null;
      paintVisible(context, offset);
    }
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    final bounds = Offset.zero & size;
    if (!bounds.contains(position)) {
      return false;
    }
    for (var i = _interactiveChildren.length - 1; i >= 0; i--) {
      final child = _interactiveChildren[i];
      final parentData = child.parentData! as _TagWrapParentData;
      if (_needsClip && !(parentData.offset & child.size).overlaps(bounds)) {
        continue;
      }
      final isHit = result.addWithPaintOffset(
        offset: parentData.offset,
        position: position,
        hitTest: (BoxHitTestResult result, Offset transformed) {
          return child.hitTest(result, position: transformed);
        },
      );
      if (isHit) {
        return true;
      }
    }
    return false;
  }

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    final bounds = Offset.zero & size;
    for (final child in _interactiveChildren) {
      if (_needsClip) {
        final parentData = child.parentData! as _TagWrapParentData;
        final rect = parentData.offset & child.size;
        if (!rect.overlaps(bounds)) {
          continue;
        }
      }
      visitor(child);
    }
  }
}
