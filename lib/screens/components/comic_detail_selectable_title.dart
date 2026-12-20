import 'dart:math' as math;
import 'dart:ui' as ui show LineMetrics, lerpDouble;

import 'package:flutter/cupertino.dart'
    show
        CupertinoColors,
        CupertinoTheme,
        cupertinoDesktopTextSelectionHandleControls,
        cupertinoTextSelectionHandleControls;
import 'package:flutter/gestures.dart'
    show
        PointerDeviceKind,
        TapDragStartDetails,
        TapDragUpDetails,
        TapDragUpdateDetails;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show BoxHitTestResult, ClipRectLayer, LayerHandle, RenderProxyBox;

import '../../configs/themes.dart' show appShouldReduceMotion;

const Key comicDetailTitleTruncationFadeKey = Key(
  'COMIC_DETAIL_TITLE_TRUNCATION_FADE',
);
const Key comicDetailTitleFloatingLayerKey = Key(
  'COMIC_DETAIL_TITLE_FLOATING_LAYER',
);
const Key comicDetailTitleFloatingBackdropKey = Key(
  'COMIC_DETAIL_TITLE_FLOATING_BACKDROP',
);

const double _baseFontSize = 18;
const double _midHighFontSize = 17;
const double _midLowFontSize = 16;
const double _minFontSize = 15;
const int _collapsedVisibleLines = 4;
// Matches RenderEditable._caretMargin (_kCaretGap 1.0 + default cursorWidth 2.0).
const double _editableCaretMargin = 3.0;
const Duration _overlayOpenDuration = Duration(milliseconds: 180);
const Duration _overlayCloseDuration = Duration(milliseconds: 140);
const double _layerPadH = 8.0;
const double _layerPadV = 6.0;
const double _viewportEdgeMargin = 8.0;

/// Displays the detail title with adaptive sizing, subtle truncation fade, an
/// anchored floating full-title layer on tap (without reflowing the header),
/// and long-press select-all that persists across hold jitter.
class ComicDetailSelectableTitle extends StatefulWidget {
  const ComicDetailSelectableTitle(this.text, {super.key});

  final String text;

  @override
  State<ComicDetailSelectableTitle> createState() =>
      _ComicDetailSelectableTitleState();
}

typedef _TitleLayoutKey = (
  String text,
  double maxWidth,
  double maxHeight,
  TextScaler textScaler,
  TextDirection textDirection,
  TextStyle baseStyle,
  TextWidthBasis textWidthBasis,
  TextHeightBehavior? textHeightBehavior,
);

class _TitleLayoutMetrics {
  const _TitleLayoutMetrics({
    required this.fontSize,
    required this.fullHeight,
    required this.collapsedHeight,
    required this.lastVisibleLineHeight,
    required this.visibleLineCount,
    required this.isTruncated,
  });

  final double fontSize;
  final double fullHeight;
  final double collapsedHeight;
  final double lastVisibleLineHeight;
  final int visibleLineCount;
  final bool isTruncated;
}

class _ComicDetailSelectableTitleState extends State<ComicDetailSelectableTitle>
    with SingleTickerProviderStateMixin {
  final TextPainter _measurePainter = TextPainter(
    textAlign: TextAlign.start,
    strutStyle: const StrutStyle(),
  );
  final GlobalKey _anchorKey = GlobalKey();
  final GlobalKey<_SelectableTitleEditableState> _floatingEditableKey =
      GlobalKey<_SelectableTitleEditableState>();

  AnimationController? _overlayAnimController;
  CurvedAnimation? _overlayCurve;
  OverlayEntry? _overlayEntry;
  LocalHistoryEntry? _localHistoryEntry;
  ModalRoute<dynamic>? _localHistoryRoute;
  ScrollPosition? _observedScrollPosition;
  double _openScrollPixels = 0.0;

  bool _overlayOpen = false;
  bool _overlayClosing = false;
  bool _overlaySelectAllOnMount = false;
  bool _overlayFromSemantics = false;
  bool _suppressLocalHistoryCallback = false;
  bool _overlaySyncScheduled = false;

  _TitleLayoutKey? _cachedLayoutKey;
  _TitleLayoutMetrics? _cachedMetrics;
  Rect? _lastAnchorRect;
  double _lastMaxWidth = 0.0;
  TextStyle _lastEffectiveStyle = const TextStyle(
    fontSize: _baseFontSize,
    fontWeight: FontWeight.bold,
  );
  TextWidthBasis _lastTextWidthBasis = TextWidthBasis.parent;
  TextHeightBehavior? _lastTextHeightBehavior;
  MediaQueryData? _hostMedia;
  ThemeData? _hostTheme;
  TextDirection? _hostDirection;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final AnimationController? controller = _overlayAnimController;
    if (_overlayOpen &&
        controller != null &&
        controller.isAnimating &&
        appShouldReduceMotion(context)) {
      if (_overlayClosing) {
        _finishCloseOverlay(notifyState: false);
      } else {
        controller.value = 1.0;
      }
    }
    if (_overlayOpen && !_overlayClosing) {
      _scheduleOverlaySync();
    }
  }

  @override
  void didUpdateWidget(covariant ComicDetailSelectableTitle oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text) {
      _cachedLayoutKey = null;
      _cachedMetrics = null;
      _dismissFloatingLayer(immediate: true, notifyState: false);
    }
  }

  @override
  void dispose() {
    _detachScrollObserver();
    _overlayEntry?.remove();
    _overlayEntry = null;
    _overlayOpen = false;
    _overlayClosing = false;
    final LocalHistoryEntry? pendingHistory = _localHistoryEntry;
    final ModalRoute<dynamic>? pendingRoute = _localHistoryRoute;
    _localHistoryEntry = null;
    _localHistoryRoute = null;
    if (pendingHistory != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (pendingRoute != null && pendingRoute.isActive) {
          pendingHistory.remove();
        }
      });
    }
    _overlayCurve?.dispose();
    _overlayAnimController?.dispose();
    _measurePainter.dispose();
    super.dispose();
  }

  void _ensureAnimationController() {
    if (_overlayAnimController != null) {
      return;
    }
    final AnimationController controller = AnimationController(
      vsync: this,
      duration: _overlayOpenDuration,
      reverseDuration: _overlayCloseDuration,
    );
    _overlayAnimController = controller;
    _overlayCurve = CurvedAnimation(
      parent: controller,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
  }

  void _attachScrollObserver() {
    _detachScrollObserver();
    final ScrollPosition? position = Scrollable.maybeOf(context)?.position;
    if (position == null) {
      return;
    }
    _observedScrollPosition = position;
    _openScrollPixels = position.hasPixels ? position.pixels : 0.0;
    position.addListener(_handleScrollPositionChanged);
  }

  void _detachScrollObserver() {
    _observedScrollPosition?.removeListener(_handleScrollPositionChanged);
    _observedScrollPosition = null;
  }

  void _handleScrollPositionChanged() {
    final ScrollPosition? position = _observedScrollPosition;
    if (!_overlayOpen || _overlayClosing || position == null) {
      return;
    }
    if (!position.hasPixels) {
      return;
    }
    if ((position.pixels - _openScrollPixels).abs() > 4.0) {
      _dismissFloatingLayer();
    }
  }

  void _scheduleOverlaySync() {
    if (_overlaySyncScheduled) {
      return;
    }
    _overlaySyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _overlaySyncScheduled = false;
      if (!mounted || !_overlayOpen) {
        return;
      }
      if (_cachedMetrics?.isTruncated != true) {
        _dismissFloatingLayer(immediate: true);
        return;
      }
      _overlayEntry?.markNeedsBuild();
    });
  }

  Rect? _resolveAnchorRect(OverlayState overlay) {
    final RenderObject? anchorObj = _anchorKey.currentContext
        ?.findRenderObject();
    final RenderObject? overlayObj = overlay.context.findRenderObject();
    if (anchorObj is! RenderBox ||
        overlayObj is! RenderBox ||
        !anchorObj.attached ||
        !overlayObj.attached ||
        !anchorObj.hasSize ||
        !overlayObj.hasSize) {
      return null;
    }
    final Offset topLeft = anchorObj.localToGlobal(
      Offset.zero,
      ancestor: overlayObj,
    );
    return topLeft & anchorObj.size;
  }

  void _openFloatingLayer({
    required bool selectAll,
    required bool fromSemantics,
  }) {
    if (!mounted || widget.text.isEmpty) {
      return;
    }
    if (_overlayOpen && !_overlayClosing) {
      if (selectAll) {
        _overlayAnimController?.value = 1.0;
        _floatingEditableKey.currentState?.selectAllFromExternal(
          fromSemantics: fromSemantics,
        );
      }
      return;
    }
    if (_overlayClosing) {
      _finishCloseOverlay(notifyState: false);
    }

    final OverlayState? overlay = Overlay.maybeOf(context);
    if (overlay == null) {
      return;
    }
    final Rect? anchorRect = _resolveAnchorRect(overlay);
    if (anchorRect == null) {
      return;
    }

    _ensureAnimationController();
    _lastAnchorRect = anchorRect;
    _overlayOpen = true;
    _overlayClosing = false;
    _overlaySelectAllOnMount = selectAll;
    _overlayFromSemantics = fromSemantics;

    final ModalRoute<dynamic>? route = ModalRoute.of<dynamic>(context);
    if (route != null) {
      final LocalHistoryEntry historyEntry = LocalHistoryEntry(
        onRemove: _handleLocalHistoryRemoved,
      );
      _localHistoryEntry = historyEntry;
      _localHistoryRoute = route;
      route.addLocalHistoryEntry(historyEntry);
    }

    _attachScrollObserver();

    final OverlayEntry entry = OverlayEntry(
      builder: (BuildContext overlayContext) =>
          _buildOverlayLayer(overlayContext, overlay),
    );
    _overlayEntry = entry;
    overlay.insert(entry);

    if (selectAll || appShouldReduceMotion(context)) {
      _overlayAnimController!.value = 1.0;
    } else {
      _overlayAnimController!.forward(from: 0.0);
    }
    setState(() {});
  }

  void _handleLocalHistoryRemoved() {
    if (_suppressLocalHistoryCallback) {
      return;
    }
    _localHistoryEntry = null;
    _localHistoryRoute = null;
    if (!mounted) {
      return;
    }
    _dismissFloatingLayer(fromLocalHistory: true);
  }

  void _dismissFloatingLayer({
    bool immediate = false,
    bool fromLocalHistory = false,
    bool notifyState = true,
  }) {
    if (!_overlayOpen && _overlayEntry == null) {
      return;
    }
    _floatingEditableKey.currentState?.dismissSelection(notify: notifyState);
    _detachScrollObserver();

    if (!fromLocalHistory && _localHistoryEntry != null) {
      final LocalHistoryEntry entry = _localHistoryEntry!;
      final ModalRoute<dynamic>? route = _localHistoryRoute;
      _localHistoryEntry = null;
      _localHistoryRoute = null;
      if (notifyState) {
        _suppressLocalHistoryCallback = true;
        try {
          entry.remove();
        } finally {
          _suppressLocalHistoryCallback = false;
        }
      } else {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (route != null && route.isActive) {
            _suppressLocalHistoryCallback = true;
            try {
              entry.remove();
            } finally {
              _suppressLocalHistoryCallback = false;
            }
          }
        });
      }
    }

    final AnimationController? controller = _overlayAnimController;
    if (immediate ||
        !mounted ||
        controller == null ||
        appShouldReduceMotion(context)) {
      _finishCloseOverlay(notifyState: notifyState);
      return;
    }

    if (_overlayClosing) {
      return;
    }
    _overlayClosing = true;
    controller.reverse().whenCompleteOrCancel(() {
      if (_overlayClosing) {
        _finishCloseOverlay();
      }
    });
  }

  void _finishCloseOverlay({bool notifyState = true}) {
    _detachScrollObserver();
    _overlayAnimController?.value = 0.0;
    _overlayEntry?.remove();
    _overlayEntry = null;
    _overlayOpen = false;
    _overlayClosing = false;
    _overlaySelectAllOnMount = false;
    _overlayFromSemantics = false;
    if (notifyState && mounted) {
      setState(() {});
    }
  }

  _TitleLayoutMetrics _resolveMetrics(
    BuildContext context,
    double maxWidth,
    double maxHeight,
  ) {
    final DefaultTextStyle defaultTextStyle = DefaultTextStyle.of(context);
    final double normalizedMaxHeight =
        maxHeight.isFinite && maxHeight > 0 ? maxHeight : double.infinity;
    final _TitleLayoutKey key = (
      widget.text,
      maxWidth,
      normalizedMaxHeight,
      MediaQuery.textScalerOf(context),
      Directionality.of(context),
      defaultTextStyle.style,
      defaultTextStyle.textWidthBasis,
      defaultTextStyle.textHeightBehavior,
    );
    final _TitleLayoutMetrics? cached = _cachedMetrics;
    if (cached != null && _cachedLayoutKey == key) {
      return cached;
    }
    final _TitleLayoutMetrics measured = _measureMetrics(key);
    _cachedLayoutKey = key;
    _cachedMetrics = measured;
    return measured;
  }

  _TitleLayoutMetrics _measureMetrics(_TitleLayoutKey key) {
    final (
      text,
      maxWidth,
      maxHeight,
      textScaler,
      textDirection,
      baseStyle,
      textWidthBasis,
      textHeightBehavior,
    ) = key;
    if (text.isEmpty || !maxWidth.isFinite || maxWidth <= 0) {
      return const _TitleLayoutMetrics(
        fontSize: _baseFontSize,
        fullHeight: 0,
        collapsedHeight: 0,
        lastVisibleLineHeight: 0,
        visibleLineCount: 0,
        isTruncated: false,
      );
    }

    final double effectiveWidth = math.max(
      0.0,
      maxWidth - _editableCaretMargin,
    );
    final bool hasHeightBudget = maxHeight.isFinite && maxHeight > 0;

    List<ui.LineMetrics> layoutAt(double fontSize) {
      _measurePainter
        ..text = TextSpan(
          text: text,
          style: baseStyle.merge(
            TextStyle(fontSize: fontSize, fontWeight: FontWeight.bold),
          ),
        )
        ..textDirection = textDirection
        ..textScaler = textScaler
        ..textWidthBasis = textWidthBasis
        ..textHeightBehavior = textHeightBehavior
        ..layout(maxWidth: effectiveWidth);
      return _measurePainter.computeLineMetrics();
    }

    double fontSize = _baseFontSize;
    List<ui.LineMetrics> lines = layoutAt(_baseFontSize);
    if (lines.length == 2 &&
        !text.contains('\n') &&
        lines.last.width <= textScaler.scale(_baseFontSize) * 1.5) {
      // A single trailing glyph can often fit with just one or two size steps.
      // Keep the user's TextScaler; only retain a step that removes the wrap.
      for (final double candidate in <double>[
        _midHighFontSize,
        _midLowFontSize,
      ]) {
        final List<ui.LineMetrics> candidateLines = layoutAt(candidate);
        if (candidateLines.length == 1) {
          fontSize = candidate;
          break;
        }
      }
      lines = layoutAt(fontSize);
    }

    bool exceedsTarget(int lineLimit) {
      return lines.length > lineLimit ||
          (hasHeightBudget && _measurePainter.height > maxHeight + 0.5);
    }

    if (exceedsTarget(3)) {
      fontSize = _midHighFontSize;
      lines = layoutAt(_midHighFontSize);
    }
    if (exceedsTarget(3)) {
      fontSize = _midLowFontSize;
      lines = layoutAt(_midLowFontSize);
    }
    if (exceedsTarget(4)) {
      fontSize = _minFontSize;
      lines = layoutAt(_minFontSize);
    }

    final double fullHeight = _measurePainter.height;
    final double fallbackLineHeight = lines.isNotEmpty ? lines.last.height : 0;
    // Decide collapse from measured layout only: text that wraps beyond the
    // visible preview lines is clipped to that preview (or fewer whole lines
    // when a finite height budget is tighter).
    final int previewLineCount = math.min(_collapsedVisibleLines, lines.length);
    double previewHeight = 0;
    for (int i = 0; i < previewLineCount; i++) {
      previewHeight += lines[i].height;
    }
    previewHeight = math.min(previewHeight, fullHeight);
    final double previewLastLineHeight = previewLineCount > 0
        ? lines[previewLineCount - 1].height
        : fallbackLineHeight;
    final bool exceedsPreview =
        lines.length > _collapsedVisibleLines &&
        fullHeight > previewHeight + 0.5;
    final bool qualifiesForCollapse = exceedsPreview;

    // A finite height budget only clips text that exceeds it. Text longer than
    // the preview still collapses to the preview even when it happens to fit in
    // a generous finite height (e.g. a bounded screen without a scroll view).
    if (!hasHeightBudget || fullHeight <= maxHeight + 0.5) {
      if (!qualifiesForCollapse) {
        return _TitleLayoutMetrics(
          fontSize: fontSize,
          fullHeight: fullHeight,
          collapsedHeight: fullHeight,
          lastVisibleLineHeight: fallbackLineHeight,
          visibleLineCount: lines.length,
          isTruncated: false,
        );
      }
      final int visibleCount = previewLineCount;
      final double collapsedHeight = previewHeight;
      final bool isTruncated = fullHeight > collapsedHeight + 1.0;
      return _TitleLayoutMetrics(
        fontSize: fontSize,
        fullHeight: fullHeight,
        collapsedHeight: isTruncated ? collapsedHeight : fullHeight,
        lastVisibleLineHeight: previewLastLineHeight,
        visibleLineCount: isTruncated ? visibleCount : lines.length,
        isTruncated: isTruncated,
      );
    }

    // fullHeight exceeds maxHeight: clip only whole lines that fit the budget,
    // and still cap very long titles at the four-line preview.
    double collapsedHeight = 0;
    double lastVisibleLineHeight = 0;
    int visibleLines = 0;
    for (final ui.LineMetrics line in lines) {
      if (collapsedHeight + line.height <= maxHeight + 0.01) {
        collapsedHeight += line.height;
        lastVisibleLineHeight = line.height;
        visibleLines++;
      } else {
        break;
      }
    }
    if (qualifiesForCollapse && visibleLines > _collapsedVisibleLines) {
      collapsedHeight = 0;
      visibleLines = math.min(_collapsedVisibleLines, lines.length);
      for (int i = 0; i < visibleLines; i++) {
        collapsedHeight += lines[i].height;
        lastVisibleLineHeight = lines[i].height;
      }
    }
    if (visibleLines == 0 && lines.isNotEmpty) {
      collapsedHeight = math.min(lines.first.height, maxHeight);
      lastVisibleLineHeight = collapsedHeight;
      visibleLines = 1;
    }
    collapsedHeight = math.min(
      math.min(collapsedHeight, maxHeight),
      fullHeight,
    );
    final bool isTruncated =
        visibleLines < lines.length && fullHeight > collapsedHeight + 1.0;
    return _TitleLayoutMetrics(
      fontSize: fontSize,
      fullHeight: fullHeight,
      collapsedHeight: isTruncated ? collapsedHeight : fullHeight,
      lastVisibleLineHeight: lastVisibleLineHeight,
      visibleLineCount: isTruncated ? visibleLines : lines.length,
      isTruncated: isTruncated,
    );
  }

  Widget _buildOverlayLayer(
    BuildContext overlayContext,
    OverlayState overlay,
  ) {
    if (!mounted) {
      return const SizedBox.shrink();
    }
    final _TitleLayoutMetrics? metrics = _cachedMetrics;
    final RenderObject? overlayObj = overlay.context.findRenderObject();
    final Rect? anchorRect = _resolveAnchorRect(overlay) ?? _lastAnchorRect;
    if (metrics == null ||
        anchorRect == null ||
        overlayObj is! RenderBox ||
        !overlayObj.hasSize) {
      return const SizedBox.shrink();
    }
    _lastAnchorRect = anchorRect;

    final MediaQueryData hostMedia =
        _hostMedia ?? MediaQuery.of(overlayContext);
    final ThemeData hostTheme = _hostTheme ?? Theme.of(overlayContext);
    final TextDirection hostDirection =
        _hostDirection ?? Directionality.of(overlayContext);
    final Size overlaySize = overlayObj.size;
    final EdgeInsets mediaPadding = hostMedia.padding;
    final EdgeInsets viewInsets = hostMedia.viewInsets;

    final double safeLeft = mediaPadding.left + _viewportEdgeMargin;
    final double safeRight = math.max(
      safeLeft,
      overlaySize.width - mediaPadding.right - _viewportEdgeMargin,
    );
    final double safeTop = mediaPadding.top + _viewportEdgeMargin;
    final double safeBottom = math.max(
      safeTop,
      overlaySize.height -
          math.max(mediaPadding.bottom, viewInsets.bottom) -
          _viewportEdgeMargin,
    );
    final double maxAvailWidth = math.max(0.0, safeRight - safeLeft);
    final double maxAvailHeight = math.max(0.0, safeBottom - safeTop);

    final double desiredWidth = anchorRect.width + _layerPadH * 2;
    final double cardWidth = math.min(desiredWidth, maxAvailWidth);
    final double desiredLeft = anchorRect.left - _layerPadH;
    final double cardLeft = desiredLeft.clamp(
      safeLeft,
      math.max(safeLeft, safeRight - cardWidth),
    );

    final double fullCardHeight = metrics.fullHeight + _layerPadV * 2;
    final double targetCardHeight = math.min(fullCardHeight, maxAvailHeight);
    final double collapsedCardHeight = math.min(
      metrics.collapsedHeight + _layerPadV * 2,
      targetCardHeight,
    );
    final double desiredTop = anchorRect.top - _layerPadV;
    final double maxCardTop = math.max(safeTop, safeBottom - targetCardHeight);
    final double cardTop = desiredTop.clamp(safeTop, maxCardTop);

    final bool widthWasClamped = cardWidth < desiredWidth - 0.5;
    final bool needsInternalScroll =
        widthWasClamped || fullCardHeight > maxAvailHeight + 0.5;
    final double innerTextWidth = math.max(0.0, cardWidth - _layerPadH * 2);

    final bool isDark = hostTheme.brightness == Brightness.dark;
    final Color surfaceColor = isDark
        ? Color.alphaBlend(
            Colors.white.withValues(alpha: 0.08),
            hostTheme.colorScheme.surface,
          )
        : (hostTheme.useMaterial3
              ? hostTheme.colorScheme.surfaceContainerHigh
              : hostTheme.cardColor);
    final Color borderColor = hostTheme.colorScheme.onSurface.withValues(
      alpha: isDark ? 0.16 : 0.10,
    );
    final Color shadowColor = Colors.black.withValues(
      alpha: isDark ? 0.44 : 0.14,
    );

    final Widget floatingEditable = _SelectableTitleEditable(
      key: _floatingEditableKey,
      text: widget.text,
      style: _lastEffectiveStyle,
      textWidthBasis: _lastTextWidthBasis,
      textHeightBehavior: _lastTextHeightBehavior,
      initialSelectAll: _overlaySelectAllOnMount,
      initialFromSemantics: _overlayFromSemantics,
      onTapWithoutSelection: () => _dismissFloatingLayer(),
    );

    return Directionality(
      textDirection: hostDirection,
      child: MediaQuery(
        data: hostMedia,
        child: Theme(
          data: hostTheme,
          child: Stack(
            children: [
              Positioned.fill(
                child: GestureDetector(
                  key: comicDetailTitleFloatingBackdropKey,
                  behavior: HitTestBehavior.opaque,
                  onTap: () => _dismissFloatingLayer(),
                  child: const SizedBox.expand(),
                ),
              ),
              Positioned(
                left: cardLeft,
                top: cardTop,
                width: cardWidth,
                child: AnimatedBuilder(
                  animation: _overlayCurve!,
                    child: floatingEditable,
                    builder: (BuildContext animContext, Widget? child) {
                      final double t = _overlayCurve!.value.clamp(0.0, 1.0);
                      final double surfaceOpacity = (t / 0.7).clamp(0.0, 1.0);
                      final double currentHeight = ui.lerpDouble(
                        collapsedCardHeight,
                        targetCardHeight,
                        t,
                      )!;
                      final double innerHeight = math.max(
                        0.0,
                        currentHeight - _layerPadV * 2,
                      );

                      final Widget body;
                      if (t < 1.0) {
                        body = SizedBox(
                          width: innerTextWidth,
                          height: innerHeight,
                          child: ClipRect(
                            child: OverflowBox(
                              alignment: AlignmentDirectional.topStart,
                              minWidth: innerTextWidth,
                              maxWidth: innerTextWidth,
                              minHeight: 0.0,
                              maxHeight: double.infinity,
                              child: child,
                            ),
                          ),
                        );
                      } else if (needsInternalScroll) {
                        body = SizedBox(
                          width: innerTextWidth,
                          height: innerHeight,
                          child: SingleChildScrollView(child: child),
                        );
                      } else {
                        body = SizedBox(width: innerTextWidth, child: child);
                      }

                      return DecoratedBox(
                        key: comicDetailTitleFloatingLayerKey,
                        decoration: BoxDecoration(
                          color: surfaceColor.withValues(
                            alpha: surfaceColor.a * surfaceOpacity,
                          ),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: borderColor.withValues(
                              alpha: borderColor.a * surfaceOpacity,
                            ),
                          ),
                          boxShadow: surfaceOpacity <= 0.01
                              ? const <BoxShadow>[]
                              : <BoxShadow>[
                                  BoxShadow(
                                    color: shadowColor.withValues(
                                      alpha: shadowColor.a * surfaceOpacity,
                                    ),
                                    blurRadius: 16,
                                    offset: const Offset(0, 6),
                                  ),
                                ],
                        ),
                        child: Material(
                          type: MaterialType.transparency,
                          borderRadius: BorderRadius.circular(10),
                          clipBehavior: Clip.none,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: _layerPadH,
                              vertical: _layerPadV,
                            ),
                            child: body,
                          ),
                        ),
                      );
                    },
                  ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  static bool _neverSuppress() => false;

  @override
  Widget build(BuildContext context) {
    _hostMedia = MediaQuery.of(context);
    _hostTheme = Theme.of(context);
    _hostDirection = Directionality.of(context);
    final DefaultTextStyle defaultTextStyle = DefaultTextStyle.of(context);
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final _TitleLayoutMetrics metrics = _resolveMetrics(
          context,
          constraints.maxWidth,
          constraints.maxHeight,
        );
        final TextStyle effectiveTextStyle = defaultTextStyle.style.merge(
          TextStyle(fontSize: metrics.fontSize, fontWeight: FontWeight.bold),
        );
        final bool geometryChanged =
            (_lastMaxWidth - constraints.maxWidth).abs() > 0.5 ||
            _lastEffectiveStyle != effectiveTextStyle;
        _lastMaxWidth = constraints.maxWidth;
        _lastEffectiveStyle = effectiveTextStyle;
        _lastTextWidthBasis = defaultTextStyle.textWidthBasis;
        _lastTextHeightBehavior = defaultTextStyle.textHeightBehavior;

        if (!metrics.isTruncated) {
          if (_overlayOpen) {
            _scheduleOverlaySync();
          }
          return _SelectableTitleEditable(
            text: widget.text,
            style: effectiveTextStyle,
            textWidthBasis: defaultTextStyle.textWidthBasis,
            textHeightBehavior: defaultTextStyle.textHeightBehavior,
          );
        }

        if (_overlayOpen && !_overlayClosing && geometryChanged) {
          _scheduleOverlaySync();
        }

        final Widget collapsedPreview = _TitleViewport(
          maxHeight: metrics.collapsedHeight,
          suppressSelectionReveal: _neverSuppress,
          child: Padding(
            padding: const EdgeInsetsDirectional.only(
              end: _editableCaretMargin,
            ),
            child: Text(
              widget.text,
              style: effectiveTextStyle,
              strutStyle: const StrutStyle(),
              textAlign: TextAlign.start,
              textWidthBasis: defaultTextStyle.textWidthBasis,
              textHeightBehavior: defaultTextStyle.textHeightBehavior,
            ),
          ),
        );

        final Widget fadedPreview = _TruncatedTitleFade(
          collapsedHeight: metrics.collapsedHeight,
          lastLineHeight: metrics.lastVisibleLineHeight,
          visibleLineCount: metrics.visibleLineCount,
          child: collapsedPreview,
        );

        return ExcludeSemantics(
          excluding: _overlayOpen,
          child: Semantics(
            container: true,
            excludeSemantics: true,
            label: widget.text,
            onTapHint: '查看完整标题',
            onTap: () =>
                _openFloatingLayer(selectAll: false, fromSemantics: true),
            onLongPress: () =>
                _openFloatingLayer(selectAll: true, fromSemantics: true),
            child: GestureDetector(
              key: _anchorKey,
              behavior: HitTestBehavior.opaque,
              onTap: () =>
                  _openFloatingLayer(selectAll: false, fromSemantics: false),
              onLongPressStart: (_) =>
                  _openFloatingLayer(selectAll: true, fromSemantics: false),
              onLongPressMoveUpdate: (_) {},
              child: fadedPreview,
            ),
          ),
        );
      },
    );
  }
}

class _TruncatedTitleFade extends StatelessWidget {
  const _TruncatedTitleFade({
    required this.collapsedHeight,
    required this.lastLineHeight,
    required this.visibleLineCount,
    required this.child,
  });

  final double collapsedHeight;
  final double lastLineHeight;
  final int visibleLineCount;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final TextDirection direction = Directionality.of(context);
    return ShaderMask(
      key: comicDetailTitleTruncationFadeKey,
      blendMode: BlendMode.dstIn,
      shaderCallback: (Rect bounds) {
        if (visibleLineCount <= 1 || collapsedHeight <= lastLineHeight + 1.0) {
          final bool isRtl = direction == TextDirection.rtl;
          return LinearGradient(
            begin: isRtl ? Alignment.centerRight : Alignment.centerLeft,
            end: isRtl ? Alignment.centerLeft : Alignment.centerRight,
            stops: const <double>[0.0, 0.72, 1.0],
            colors: const <Color>[
              Color(0xFFFFFFFF),
              Color(0xFFFFFFFF),
              Color(0x18FFFFFF),
            ],
          ).createShader(bounds);
        }
        final double fadeStart =
            ((collapsedHeight - lastLineHeight * 1.05) / collapsedHeight).clamp(
              0.0,
              0.92,
            );
        final double fadeMid = fadeStart + (1.0 - fadeStart) * 0.55;
        return LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          stops: <double>[0.0, fadeStart, fadeMid, 1.0],
          colors: const <Color>[
            Color(0xFFFFFFFF),
            Color(0xFFFFFFFF),
            Color(0xD2FFFFFF),
            Color(0x28FFFFFF),
          ],
        ).createShader(bounds);
      },
      child: child,
    );
  }
}

class _TitleSelectionGestureDetectorBuilder
    extends TextSelectionGestureDetectorBuilder {
  _TitleSelectionGestureDetectorBuilder({
    required _SelectableTitleEditableState state,
  }) : _state = state,
       super(delegate: state);

  final _SelectableTitleEditableState _state;

  bool _isTouchSingleDrag(PointerDeviceKind? kind, int consecutiveTapCount) {
    final bool isTouch =
        kind == null ||
        kind == PointerDeviceKind.touch ||
        kind == PointerDeviceKind.unknown;
    return isTouch && consecutiveTapCount <= 1;
  }

  @override
  void onSingleTapUp(TapDragUpDetails details) {
    if (!delegate.selectionEnabled) {
      return;
    }
    if (!_state._controller.selection.isCollapsed) {
      _state.dismissSelection();
      return;
    }
    _state._handlePlainTap();
  }

  @override
  void onSingleLongTapStart(LongPressStartDetails details) {
    if (!delegate.selectionEnabled) {
      return;
    }
    _state._selectAllFromLongPress();
  }

  @override
  void onSingleLongTapMoveUpdate(LongPressMoveUpdateDetails details) {
    // Keep the full-title selection intact across touchscreen micro-jitter or
    // slight drift while holding the same contact; handles adjust after lift.
  }

  @override
  void onDragSelectionStart(TapDragStartDetails details) {
    if (_isTouchSingleDrag(details.kind, details.consecutiveTapCount)) {
      return;
    }
    super.onDragSelectionStart(details);
  }

  @override
  void onDragSelectionUpdate(TapDragUpdateDetails details) {
    if (_isTouchSingleDrag(details.kind, details.consecutiveTapCount)) {
      return;
    }
    super.onDragSelectionUpdate(details);
  }
}

class _SelectableTitleEditable extends StatefulWidget {
  const _SelectableTitleEditable({
    super.key,
    required this.text,
    required this.style,
    required this.textWidthBasis,
    required this.textHeightBehavior,
    this.initialSelectAll = false,
    this.initialFromSemantics = false,
    this.onTapWithoutSelection,
  });

  final String text;
  final TextStyle style;
  final TextWidthBasis textWidthBasis;
  final TextHeightBehavior? textHeightBehavior;
  final bool initialSelectAll;
  final bool initialFromSemantics;
  final VoidCallback? onTapWithoutSelection;

  @override
  State<_SelectableTitleEditable> createState() =>
      _SelectableTitleEditableState();
}

class _SelectableTitleEditableState extends State<_SelectableTitleEditable>
    implements TextSelectionGestureDetectorBuilderDelegate {
  final FocusNode _focusNode = FocusNode();
  late final TextEditingController _controller;
  late final _TitleSelectionGestureDetectorBuilder
  _selectionGestureDetectorBuilder;

  bool _showSelectionHandles = false;
  // Only pointer selection suppresses caret reveal; accessibility may scroll.
  bool _suppressSelectionReveal = false;
  bool _pendingInitialSelectAll = false;

  EditableTextState? get _editableText => editableTextKey.currentState;

  @override
  late bool forcePressEnabled;

  @override
  final GlobalKey<EditableTextState> editableTextKey =
      GlobalKey<EditableTextState>();

  @override
  bool get selectionEnabled => true;

  @override
  void initState() {
    super.initState();
    _selectionGestureDetectorBuilder = _TitleSelectionGestureDetectorBuilder(
      state: this,
    );
    _controller = TextEditingController(text: widget.text);
    _focusNode.addListener(_handleFocusChanged);
    if (widget.initialSelectAll && widget.text.isNotEmpty) {
      _suppressSelectionReveal = !widget.initialFromSemantics;
      // Do not pre-seed selection or handles before the floating EditableText
      // has been laid out; wait for the post-frame selectAll below.
      _pendingInitialSelectAll = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _applyInitialSelectAll();
      });
    }
  }

  @override
  void didUpdateWidget(covariant _SelectableTitleEditable oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text) {
      _editableText?.hideToolbar(false);
      _showSelectionHandles = false;
      _suppressSelectionReveal = false;
      _pendingInitialSelectAll = false;
      _controller.value = TextEditingValue(text: widget.text);
    }
  }

  @override
  void dispose() {
    _focusNode.removeListener(_handleFocusChanged);
    _focusNode.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _applyInitialSelectAll() {
    if (!mounted || !_pendingInitialSelectAll) {
      return;
    }
    _pendingInitialSelectAll = false;
    final EditableTextState? editable = _editableText;
    if (editable == null ||
        widget.text.isEmpty ||
        _controller.text != widget.text) {
      return;
    }
    _suppressSelectionReveal = !widget.initialFromSemantics;
    if (!_focusNode.hasFocus) {
      _focusNode.requestFocus();
    }
    editable.selectAll(SelectionChangedCause.longPress);
    if (editable.context.mounted) {
      Feedback.forLongPress(editable.context);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !_controller.selection.isValid ||
          _controller.selection.isCollapsed) {
        return;
      }
      if (!_showSelectionHandles) {
        setState(() => _showSelectionHandles = true);
      }
      _editableText?.showToolbar();
    });
  }

  void _handleFocusChanged() {
    final AppLifecycleState? lifecycle = WidgetsBinding.instance.lifecycleState;
    if (!_focusNode.hasFocus &&
        (lifecycle == null || lifecycle == AppLifecycleState.resumed)) {
      _suppressSelectionReveal = false;
      _pendingInitialSelectAll = false;
      _controller.value = TextEditingValue(text: _controller.value.text);
      if (_showSelectionHandles) {
        setState(() => _showSelectionHandles = false);
      }
    }
  }

  void _handleSelectionChanged(
    TextSelection selection,
    SelectionChangedCause? cause,
  ) {
    if (selection.isCollapsed || cause == SelectionChangedCause.keyboard) {
      _suppressSelectionReveal = false;
    }
    final bool willShowSelectionHandles = _shouldShowSelectionHandles(cause);
    if (willShowSelectionHandles != _showSelectionHandles) {
      setState(() {
        _showSelectionHandles = willShowSelectionHandles;
      });
    }
  }

  void _handleSelectionHandleTapped() {
    if (_controller.selection.isCollapsed) {
      _editableText?.toggleToolbar();
    }
  }

  bool _shouldShowSelectionHandles(SelectionChangedCause? cause) {
    if (_controller.selection.isCollapsed ||
        cause == SelectionChangedCause.keyboard) {
      return false;
    }
    return cause == SelectionChangedCause.longPress ||
        _showSelectionHandles ||
        _selectionGestureDetectorBuilder.shouldShowSelectionHandles;
  }

  void _handlePlainTap() {
    widget.onTapWithoutSelection?.call();
  }

  void dismissSelection({bool notify = true}) {
    _suppressSelectionReveal = false;
    _pendingInitialSelectAll = false;
    if (_showSelectionHandles) {
      if (notify && mounted) {
        setState(() => _showSelectionHandles = false);
      } else {
        _showSelectionHandles = false;
      }
    }
    _editableText?.hideToolbar(false);
    if (_controller.selection.isValid) {
      _controller.value = TextEditingValue(text: _controller.value.text);
    }
    if (_focusNode.hasFocus) {
      _focusNode.unfocus();
    }
  }

  void selectAllFromExternal({required bool fromSemantics}) {
    _selectAllFromLongPress(fromSemantics: fromSemantics);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_controller.selection.isCollapsed) {
        _editableText?.showToolbar();
      }
    });
  }

  void _selectAllFromLongPress({bool fromSemantics = false}) {
    final EditableTextState? editable = _editableText;
    if (editable == null || widget.text.isEmpty) {
      return;
    }
    _suppressSelectionReveal = !fromSemantics;
    if (!_focusNode.hasFocus) {
      _focusNode.requestFocus();
    }
    editable.selectAll(SelectionChangedCause.longPress);
    if (editable.context.mounted) {
      Feedback.forLongPress(editable.context);
    }
  }

  void _selectAllFromSemantics() {
    _selectAllFromLongPress(fromSemantics: true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_controller.selection.isCollapsed) {
        _editableText?.showToolbar();
      }
    });
  }

  static Widget _buildContextMenu(
    BuildContext context,
    EditableTextState editableTextState,
  ) {
    return AdaptiveTextSelectionToolbar.editableText(
      editableTextState: editableTextState,
    );
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final DefaultSelectionStyle selectionStyle = DefaultSelectionStyle.of(
      context,
    );
    final bool isApple =
        theme.platform == TargetPlatform.iOS ||
        theme.platform == TargetPlatform.macOS;
    final Color defaultAccent = isApple
        ? CupertinoTheme.of(context).primaryColor
        : theme.colorScheme.primary;
    final TextSelectionControls textSelectionControls =
        switch (theme.platform) {
          TargetPlatform.iOS => cupertinoTextSelectionHandleControls,
          TargetPlatform.macOS => cupertinoDesktopTextSelectionHandleControls,
          TargetPlatform.android ||
          TargetPlatform.fuchsia => materialTextSelectionHandleControls,
          TargetPlatform.linux ||
          TargetPlatform.windows => desktopTextSelectionHandleControls,
        };
    forcePressEnabled = theme.platform == TargetPlatform.iOS;
    final Color cursorColor = selectionStyle.cursorColor ?? defaultAccent;
    final Color selectionColor =
        selectionStyle.selectionColor ?? defaultAccent.withValues(alpha: 0.40);
    final Radius? cursorRadius = isApple ? const Radius.circular(2.0) : null;
    final Offset? cursorOffset = isApple
        ? Offset(-2 / MediaQuery.devicePixelRatioOf(context), 0)
        : null;

    return _TitleViewport(
      maxHeight: null,
      suppressSelectionReveal: () => _suppressSelectionReveal,
      child: Semantics(
        container: true,
        onLongPress: _selectAllFromSemantics,
        child: _selectionGestureDetectorBuilder.buildGestureDetector(
          behavior: HitTestBehavior.translucent,
          child: RepaintBoundary(
            child: EditableText(
              key: editableTextKey,
              controller: _controller,
              focusNode: _focusNode,
              readOnly: true,
              style: widget.style,
              strutStyle: const StrutStyle(),
              textAlign: TextAlign.start,
              textWidthBasis: widget.textWidthBasis,
              textHeightBehavior: widget.textHeightBehavior,
              showSelectionHandles: _showSelectionHandles,
              showCursor: false,
              forceLine: false,
              maxLines: null,
              cursorColor: cursorColor,
              cursorRadius: cursorRadius,
              cursorOffset: cursorOffset,
              cursorOpacityAnimates: isApple,
              paintCursorAboveText: isApple,
              backgroundCursorColor: CupertinoColors.inactiveGray,
              selectionColor: selectionColor,
              selectionControls: textSelectionControls,
              onSelectionChanged: _handleSelectionChanged,
              onSelectionHandleTapped: _handleSelectionHandleTapped,
              rendererIgnoresPointer: true,
              enableInteractiveSelection: true,
              magnifierConfiguration:
                  TextMagnifier.adaptiveMagnifierConfiguration,
              scrollPhysics: const NeverScrollableScrollPhysics(),
              scrollPadding: EdgeInsets.zero,
              autofillHints: null,
              contextMenuBuilder: _buildContextMenu,
            ),
          ),
        ),
      ),
    );
  }
}

class _TitleViewport extends SingleChildRenderObjectWidget {
  const _TitleViewport({
    required this.maxHeight,
    required this.suppressSelectionReveal,
    required super.child,
  });

  final double? maxHeight;
  final bool Function() suppressSelectionReveal;

  @override
  _RenderTitleViewport createRenderObject(BuildContext context) {
    return _RenderTitleViewport(
      maxHeight: maxHeight,
      suppressSelectionReveal: suppressSelectionReveal,
    );
  }

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderTitleViewport renderObject,
  ) {
    renderObject
      ..maxHeight = maxHeight
      ..suppressSelectionReveal = suppressSelectionReveal;
  }
}

class _RenderTitleViewport extends RenderProxyBox {
  _RenderTitleViewport({
    double? maxHeight,
    required this.suppressSelectionReveal,
  }) : _maxHeight = maxHeight;

  bool Function() suppressSelectionReveal;

  double? _maxHeight;
  double? get maxHeight => _maxHeight;
  set maxHeight(double? value) {
    if (_maxHeight == value) {
      return;
    }
    _maxHeight = value;
    markNeedsLayout();
  }

  final LayerHandle<ClipRectLayer> _clipRectLayer =
      LayerHandle<ClipRectLayer>();

  @override
  void dispose() {
    _clipRectLayer.layer = null;
    super.dispose();
  }

  @override
  void showOnScreen({
    RenderObject? descendant,
    Rect? rect,
    Duration duration = Duration.zero,
    Curve curve = Curves.ease,
  }) {
    if (suppressSelectionReveal()) {
      return;
    }
    super.showOnScreen(
      descendant: descendant,
      rect: rect,
      duration: duration,
      curve: curve,
    );
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    final RenderBox? child = this.child;
    if (child == null) {
      return constraints.smallest;
    }
    final Size childSize = child.getDryLayout(
      BoxConstraints(
        minWidth: constraints.minWidth,
        maxWidth: constraints.maxWidth,
        minHeight: 0,
        maxHeight: double.infinity,
      ),
    );
    final double targetHeight = _maxHeight == null
        ? childSize.height
        : math.min(childSize.height, _maxHeight!);
    return constraints.constrain(Size(childSize.width, targetHeight));
  }

  @override
  void performLayout() {
    final RenderBox? child = this.child;
    if (child == null) {
      size = constraints.smallest;
      return;
    }
    final BoxConstraints childConstraints = BoxConstraints(
      minWidth: constraints.minWidth,
      maxWidth: constraints.maxWidth,
      minHeight: 0,
      maxHeight: double.infinity,
    );
    child.layout(childConstraints, parentUsesSize: true);
    final double fullHeight = child.size.height;
    final double targetHeight = _maxHeight == null
        ? fullHeight
        : math.min(fullHeight, _maxHeight!);
    size = constraints.constrain(Size(child.size.width, targetHeight));
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    if (!size.contains(position)) {
      return false;
    }
    return super.hitTestChildren(result, position: position);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final RenderBox? child = this.child;
    if (child == null) {
      _clipRectLayer.layer = null;
      return;
    }
    if (child.size.height <= size.height + 0.5) {
      _clipRectLayer.layer = null;
      context.paintChild(child, offset);
      return;
    }
    _clipRectLayer.layer = context.pushClipRect(
      needsCompositing,
      offset,
      Offset.zero & size,
      super.paint,
      oldLayer: _clipRectLayer.layer,
    );
  }

  @override
  Rect? describeApproximatePaintClip(RenderObject child) {
    final RenderBox? currentChild = this.child;
    if (currentChild != null && currentChild.size.height > size.height + 0.5) {
      return Offset.zero & size;
    }
    return null;
  }
}
