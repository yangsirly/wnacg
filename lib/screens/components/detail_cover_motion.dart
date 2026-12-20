import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport;

import '../../configs/themes.dart' show appShouldReduceMotion;
import 'images.dart' show ComicImage;

const Duration kComicDetailCoverPushDuration = Duration(milliseconds: 300);
const Duration kComicDetailCoverPopDuration = Duration(milliseconds: 260);
const double kComicDetailPopContentFadeEnd = 0.28;
const double kComicDetailPopCoverGlideStart = kComicDetailPopContentFadeEnd;
const BorderRadius kComicDetailCoverTargetRadius = BorderRadius.all(
  Radius.circular(4),
);

const Key comicDetailCoverShuttleKey = Key('COMIC_DETAIL_COVER_SHUTTLE');
const Key comicDetailCoverProxyMaskKey = Key('COMIC_DETAIL_COVER_PROXY_MASK');
const Key comicDetailPopContentKey = Key('COMIC_DETAIL_POP_CONTENT');
const Key comicDetailPopFallbackKey = Key('COMIC_DETAIL_POP_FALLBACK');
const Key comicDetailPushSurfaceKey = Key('COMIC_DETAIL_PUSH_SURFACE');
const Key comicDetailPushContentKey = Key('COMIC_DETAIL_PUSH_CONTENT');

final Animatable<double> _pushSurfaceOpacityTween = CurveTween(
  curve: const Interval(0.0, 0.42, curve: Curves.easeOut),
);
final Animatable<double> _pushContentOpacityTween = CurveTween(
  curve: const Interval(0.28, 0.88, curve: Curves.easeOutCubic),
);
final Animatable<double> _popContentOpacityTween = CurveTween(
  curve: Interval(
    1.0 - kComicDetailPopContentFadeEnd,
    1.0,
    curve: Curves.easeOut.flipped,
  ),
);
final Animatable<double> _popFallbackOpacityTween = CurveTween(
  curve: Curves.easeOutCubic,
);
final Animatable<Offset> _popFallbackOffsetTween = Tween<Offset>(
  begin: const Offset(0.0, 0.025),
  end: Offset.zero,
).chain(CurveTween(curve: Curves.easeOutCubic));

/// Pure timing snapshot for the staged reverse transition: non-cover detail
/// content and background fade out in place first, then only the detail cover
/// glides back into the exact tapped card with no whole-page scaling.
class ComicDetailPopTransitionState {
  const ComicDetailPopTransitionState({
    required this.contentOpacity,
    required this.coverGlideProgress,
  });

  final double contentOpacity;
  final double coverGlideProgress;
}

/// Computes the in-place opacity for non-cover detail content/background as
/// [routeAnimationValue] moves from `1.0` down to `0.0`.
double computeComicDetailPopContentOpacity(double routeAnimationValue) {
  final v = routeAnimationValue.clamp(0.0, 1.0);
  final progress = 1.0 - v;
  final fadeT = (progress / kComicDetailPopContentFadeEnd).clamp(0.0, 1.0);
  return (1.0 - Curves.easeOut.transform(fadeT)).clamp(0.0, 1.0);
}

/// Computes the staged cover glide progress (`0.0` at detail cover to `1.0` at
/// tapped source card) for raw reverse [popProgress] (`1.0 - animation.value`).
double computeComicDetailPopCoverProgress(double popProgress) {
  final p = popProgress.clamp(0.0, 1.0);
  if (p <= kComicDetailPopCoverGlideStart) {
    return 0.0;
  }
  final glideT =
      ((p - kComicDetailPopCoverGlideStart) /
              (1.0 - kComicDetailPopCoverGlideStart))
          .clamp(0.0, 1.0);
  return const Cubic(0.3, 0.0, 0.2, 1.0).transform(glideT);
}

/// Computes both staged reverse channels for [routeAnimationValue] moving from
/// `1.0` down to `0.0`.
ComicDetailPopTransitionState computeComicDetailPopTransition({
  required double routeAnimationValue,
}) {
  final v = routeAnimationValue.clamp(0.0, 1.0);
  return ComicDetailPopTransitionState(
    contentOpacity: computeComicDetailPopContentOpacity(v),
    coverGlideProgress: computeComicDetailPopCoverProgress(1.0 - v),
  );
}

class _StagedPopCoverRectTween extends RectTween {
  _StagedPopCoverRectTween({
    super.begin,
    super.end,
    required this.readPopProgress,
  });

  final double? Function() readPopProgress;

  @override
  Rect? lerp(double t) {
    final rawPopProgress = readPopProgress();
    if (rawPopProgress == null) {
      return super.lerp(t);
    }
    final staged = computeComicDetailPopCoverProgress(rawPopProgress);
    return Rect.lerp(begin, end, staged);
  }
}

RectTween _createLinearRectTween(Rect? begin, Rect? end) {
  return RectTween(begin: begin, end: end);
}

RectTween _createStagedPopRectTween(
  Rect? begin,
  Rect? end, {
  required double? Function() readPopProgress,
}) {
  return _StagedPopCoverRectTween(
    begin: begin,
    end: end,
    readPopProgress: readPopProgress,
  );
}

bool _isRectVisibleInViewport(Rect rect, Size viewportSize) {
  if (!rect.isFinite || rect.isEmpty || viewportSize.isEmpty) {
    return false;
  }
  final viewportRect = Offset.zero & viewportSize;
  final intersection = rect.intersect(viewportRect);
  return !intersection.isEmpty &&
      intersection.width >= 2.0 &&
      intersection.height >= 2.0;
}

class _CapturedCoverVisual {
  const _CapturedCoverVisual({
    required this.imageProvider,
    required this.fit,
    required this.containsComicImage,
  });

  final ImageProvider<Object>? imageProvider;
  final BoxFit fit;
  final bool containsComicImage;
}

bool _hasDecodedRawImage(Element imageElement) {
  var decoded = false;
  void visit(Element element) {
    if (decoded) {
      return;
    }
    final widget = element.widget;
    if (widget is RawImage) {
      if (widget.image != null) {
        decoded = true;
      }
      return;
    }
    element.visitChildren(visit);
  }

  imageElement.visitChildren(visit);
  return decoded;
}

_CapturedCoverVisual _captureCoverVisual(BuildContext? rootContext) {
  if (rootContext is! Element || !rootContext.mounted) {
    return const _CapturedCoverVisual(
      imageProvider: null,
      fit: BoxFit.cover,
      containsComicImage: false,
    );
  }
  ImageProvider<Object>? foundProvider;
  var foundFit = BoxFit.cover;
  var sawComicImage = false;

  void visit(Element element) {
    final widget = element.widget;
    if (widget is ComicImage) {
      sawComicImage = true;
    }
    if (foundProvider == null && widget is Image) {
      if (_hasDecodedRawImage(element)) {
        foundProvider = widget.image;
        foundFit = widget.fit ?? BoxFit.cover;
      }
    }
    if (foundProvider != null && sawComicImage) {
      return;
    }
    element.visitChildren(visit);
  }

  visit(rootContext);
  return _CapturedCoverVisual(
    imageProvider: foundProvider,
    fit: foundFit,
    containsComicImage: sawComicImage,
  );
}

bool _isOffstageBelowAncestor(
  BuildContext elementContext,
  BuildContext ancestorContext,
) {
  var offstage = false;
  elementContext.visitAncestorElements((Element ancestor) {
    if (identical(ancestor, ancestorContext)) {
      return false;
    }
    final widget = ancestor.widget;
    if (widget is Offstage && widget.offstage) {
      offstage = true;
      return false;
    }
    return true;
  });
  return offstage;
}

Rect? _measureElementRectInNavigator(
  BuildContext? elementContext,
  BuildContext? ancestorContext,
) {
  if (elementContext == null ||
      !elementContext.mounted ||
      ancestorContext == null ||
      !ancestorContext.mounted ||
      _isOffstageBelowAncestor(elementContext, ancestorContext)) {
    return null;
  }
  final box = elementContext.findRenderObject();
  final ancestorBox = ancestorContext.findRenderObject();
  if (box is! RenderBox ||
      ancestorBox is! RenderBox ||
      !box.attached ||
      !ancestorBox.attached ||
      !box.hasSize ||
      !ancestorBox.hasSize ||
      box.size.isEmpty ||
      ancestorBox.size.isEmpty) {
    return null;
  }
  final rect = MatrixUtils.transformRect(
    box.getTransformTo(ancestorBox),
    Offset.zero & box.size,
  );
  if (!_isRectVisibleInViewport(rect, ancestorBox.size)) {
    return null;
  }
  // A cached sliver child can intersect the screen but sit behind the app bar.
  // Check the actual scroll viewport only on navigation, never on scroll ticks.
  final Object? viewport = RenderAbstractViewport.maybeOf(box);
  if (viewport is RenderBox && viewport.hasSize) {
    final visibleRect = MatrixUtils.transformRect(
      viewport.getTransformTo(ancestorBox),
      Offset.zero & viewport.size,
    );
    final intersection = rect.intersect(visibleRect);
    if (intersection.isEmpty ||
        intersection.width < 2.0 ||
        intersection.height < 2.0) {
      return null;
    }
  }
  return rect;
}

abstract interface class _ComicDetailCoverSourceBinding {
  BorderRadius get coverBorderRadius;
  bool get isProxySource;
  Object? get activeHeroTag;
  Rect? measureLiveRectInNavigator(BuildContext navigatorContext);
  _CapturedCoverVisual captureVisual();
  bool arm(Object heroTag, BuildContext navigatorContext);
  void disarm(Object heroTag);
}

class _ArmedCoverSession {
  const _ArmedCoverSession({
    required this.heroTag,
    required this.borderRadius,
    required this.capturedVisual,
    required this.isProxySource,
    required this.handle,
  });

  final Object heroTag;
  final BorderRadius borderRadius;
  final _CapturedCoverVisual capturedVisual;
  final bool isProxySource;
  final ComicDetailCoverSourceHandle handle;
}

/// Lightweight per-tile handle connecting a cover widget to [pushComicDetailRoute].
///
/// Only the single tapped tile arms a unique Hero tag for the lifetime of the
/// pushed route, preventing duplicate Hero tags across tabs, sections, and
/// offstage lists.
class ComicDetailCoverSourceHandle {
  _ComicDetailCoverSourceBinding? _binding;
  bool _pushPending = false;
  double? Function()? _rawPopProgressReader;

  double? get _rawPopProgress => _rawPopProgressReader?.call();

  void _setRawPopProgressReader(double? Function()? reader) {
    _rawPopProgressReader = reader;
  }

  void _clearRawPopProgressReader(double? Function()? reader) {
    if (identical(_rawPopProgressReader, reader)) {
      _rawPopProgressReader = null;
    }
  }

  void _attach(_ComicDetailCoverSourceBinding binding) {
    _binding = binding;
  }

  void _detach(_ComicDetailCoverSourceBinding binding) {
    if (identical(_binding, binding)) {
      _binding = null;
    }
  }

  _ArmedCoverSession? _armForPush(BuildContext navigatorContext) {
    final binding = _binding;
    if (binding == null || binding.activeHeroTag != null) {
      return null;
    }
    final rect = binding.measureLiveRectInNavigator(navigatorContext);
    if (rect == null) {
      return null;
    }
    final visual = binding.captureVisual();
    final heroTag = Object();
    if (!binding.arm(heroTag, navigatorContext)) {
      return null;
    }
    return _ArmedCoverSession(
      heroTag: heroTag,
      borderRadius: binding.coverBorderRadius,
      capturedVisual: visual,
      isProxySource: binding.isProxySource,
      handle: this,
    );
  }

  Rect? _prepareForPop(BuildContext navigatorContext, Object heroTag) {
    final binding = _binding;
    if (binding == null || !identical(binding.activeHeroTag, heroTag)) {
      return null;
    }
    final liveRect = binding.measureLiveRectInNavigator(navigatorContext);
    if (liveRect == null) {
      binding.disarm(heroTag);
      return null;
    }
    // Keep proxy rect synced if the tile shifted before pop.
    if (!binding.arm(heroTag, navigatorContext)) {
      binding.disarm(heroTag);
      return null;
    }
    return liveRect;
  }

  bool _hasVisibleSource(BuildContext navigatorContext, Object heroTag) {
    final binding = _binding;
    if (binding == null || !identical(binding.activeHeroTag, heroTag)) {
      return false;
    }
    return binding.measureLiveRectInNavigator(navigatorContext) != null;
  }

  void _rearmAfterGestureCancel(BuildContext navigatorContext, Object heroTag) {
    final binding = _binding;
    if (binding == null || binding.activeHeroTag != null) {
      return;
    }
    binding.arm(heroTag, navigatorContext);
  }

  void _disarm(Object heroTag) {
    _binding?.disarm(heroTag);
  }
}

/// Scopes a stable [ComicDetailCoverSourceHandle] for stateless tile builders.
class ComicDetailCoverRegion extends StatefulWidget {
  const ComicDetailCoverRegion({super.key, required this.builder});

  final Widget Function(
    BuildContext context,
    ComicDetailCoverSourceHandle coverHandle,
  )
  builder;

  @override
  State<ComicDetailCoverRegion> createState() => _ComicDetailCoverRegionState();
}

class _ComicDetailCoverRegionState extends State<ComicDetailCoverRegion> {
  final ComicDetailCoverSourceHandle _handle = ComicDetailCoverSourceHandle();

  @override
  Widget build(BuildContext context) {
    return widget.builder(context, _handle);
  }
}

/// Wraps a cover widget directly so tapping its tile can expand the actual
/// cover into [ComicDetailCoverTarget] and shrink back into it on pop.
class ComicDetailCoverSource extends StatefulWidget {
  const ComicDetailCoverSource({
    super.key,
    required this.handle,
    required this.child,
    this.borderRadius = kComicDetailCoverTargetRadius,
  });

  final ComicDetailCoverSourceHandle handle;
  final Widget child;
  final BorderRadius borderRadius;

  @override
  State<ComicDetailCoverSource> createState() => _ComicDetailCoverSourceState();
}

class _ComicDetailCoverSourceState extends State<ComicDetailCoverSource>
    implements _ComicDetailCoverSourceBinding {
  final Object _idleTag = Object();
  final GlobalKey _coverChildKey = GlobalKey();
  Object? _activeTag;

  @override
  BorderRadius get coverBorderRadius => widget.borderRadius;

  @override
  bool get isProxySource => false;

  @override
  Object? get activeHeroTag => _activeTag;

  @override
  void initState() {
    super.initState();
    widget.handle._attach(this);
  }

  @override
  void didUpdateWidget(covariant ComicDetailCoverSource oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.handle, widget.handle)) {
      oldWidget.handle._detach(this);
      _activeTag = null;
      widget.handle._attach(this);
    }
  }

  @override
  void dispose() {
    widget.handle._detach(this);
    _activeTag = null;
    super.dispose();
  }

  @override
  Rect? measureLiveRectInNavigator(BuildContext navigatorContext) {
    if (!mounted) {
      return null;
    }
    return _measureElementRectInNavigator(context, navigatorContext);
  }

  @override
  _CapturedCoverVisual captureVisual() {
    if (!mounted) {
      return const _CapturedCoverVisual(
        imageProvider: null,
        fit: BoxFit.cover,
        containsComicImage: false,
      );
    }
    return _captureCoverVisual(context);
  }

  @override
  bool arm(Object heroTag, BuildContext navigatorContext) {
    if (!mounted) {
      return false;
    }
    if (_activeTag != null && !identical(_activeTag, heroTag)) {
      return false;
    }
    if (!identical(_activeTag, heroTag)) {
      setState(() {
        _activeTag = heroTag;
      });
    }
    return true;
  }

  @override
  void disarm(Object heroTag) {
    if (!identical(_activeTag, heroTag)) {
      return;
    }
    _activeTag = null;
    if (mounted) {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final tag = _activeTag;
    // Keep the image subtree at a stable depth: inserting a Hero on tap would
    // dispose ComicImage and could start a second image request.
    return HeroMode(
      enabled: tag != null,
      child: Hero(
        tag: tag ?? _idleTag,
        transitionOnUserGestures: false,
        createRectTween: (Rect? begin, Rect? end) =>
            _createStagedPopRectTween(
              begin,
              end,
              readPopProgress: () => widget.handle._rawPopProgress,
            ),
        placeholderBuilder: _keepCoverMounted,
        child: KeyedSubtree(key: _coverChildKey, child: widget.child),
      ),
    );
  }
}

// Reparent the same keyed image subtree into the flight placeholder rather than
// constructing a second ComicImage or disposing its in-flight request.
Widget _keepCoverMounted(BuildContext context, Size size, Widget child) {
  return SizedBox(
    width: size.width,
    height: size.height,
    child: Offstage(child: IgnorePointer(child: child)),
  );
}

/// Wraps a composite list row (such as `ComicInfoCard` or `DownloadInfoCard`)
/// whose internal cover widget cannot be wrapped directly.
///
/// At rest, the row has no active [Hero]. On tap, this measures the inner
/// [ComicImage] (or [Image]) bounds and arms an ignore-pointer positioned
/// proxy [Hero] at those exact bounds without changing the row's tree depth.
class ComicDetailCoverProxySource extends StatefulWidget {
  const ComicDetailCoverProxySource({
    super.key,
    required this.builder,
    this.borderRadius = kComicDetailCoverTargetRadius,
  });

  final Widget Function(
    BuildContext context,
    ComicDetailCoverSourceHandle coverHandle,
  )
  builder;
  final BorderRadius borderRadius;

  @override
  State<ComicDetailCoverProxySource> createState() =>
      _ComicDetailCoverProxySourceState();
}

class _ComicDetailCoverProxySourceState
    extends State<ComicDetailCoverProxySource>
    implements _ComicDetailCoverSourceBinding {
  final ComicDetailCoverSourceHandle _handle = ComicDetailCoverSourceHandle();
  Object? _activeTag;
  Rect? _armedLocalRect;

  @override
  BorderRadius get coverBorderRadius => widget.borderRadius;

  @override
  bool get isProxySource => true;

  @override
  Object? get activeHeroTag => _activeTag;

  @override
  void initState() {
    super.initState();
    _handle._attach(this);
  }

  @override
  void dispose() {
    _handle._detach(this);
    _activeTag = null;
    _armedLocalRect = null;
    super.dispose();
  }

  Element? _findCoverElement() {
    if (!mounted) {
      return null;
    }
    Element? firstComicImage;
    Element? firstImage;

    void visit(Element element) {
      if (firstComicImage != null) {
        return;
      }
      final w = element.widget;
      if (w is ComicImage) {
        firstComicImage = element;
        return;
      }
      if (firstImage == null && w is Image) {
        firstImage = element;
      }
      element.visitChildren(visit);
    }

    (context as Element).visitChildren(visit);
    return firstComicImage ?? firstImage;
  }

  Rect? _measureCoverLocalRect(Element coverElement) {
    final coverBox = coverElement.findRenderObject();
    final selfBox = context.findRenderObject();
    if (coverBox is! RenderBox ||
        selfBox is! RenderBox ||
        !coverBox.attached ||
        !selfBox.attached ||
        !coverBox.hasSize ||
        !selfBox.hasSize ||
        coverBox.size.isEmpty) {
      return null;
    }
    final rect = MatrixUtils.transformRect(
      coverBox.getTransformTo(selfBox),
      Offset.zero & coverBox.size,
    );
    return rect.isFinite && !rect.isEmpty ? rect : null;
  }

  @override
  Rect? measureLiveRectInNavigator(BuildContext navigatorContext) {
    final coverElement = _findCoverElement();
    if (coverElement == null) {
      return null;
    }
    return _measureElementRectInNavigator(coverElement, navigatorContext);
  }

  @override
  _CapturedCoverVisual captureVisual() {
    final coverElement = _findCoverElement();
    if (coverElement == null) {
      return const _CapturedCoverVisual(
        imageProvider: null,
        fit: BoxFit.cover,
        containsComicImage: false,
      );
    }
    return _captureCoverVisual(coverElement);
  }

  @override
  bool arm(Object heroTag, BuildContext navigatorContext) {
    if (!mounted) {
      return false;
    }
    if (_activeTag != null && !identical(_activeTag, heroTag)) {
      return false;
    }
    final coverElement = _findCoverElement();
    if (coverElement == null) {
      return false;
    }
    final localRect = _measureCoverLocalRect(coverElement);
    if (localRect == null) {
      return false;
    }
    if (!identical(_activeTag, heroTag) || _armedLocalRect != localRect) {
      setState(() {
        _activeTag = heroTag;
        _armedLocalRect = localRect;
      });
    }
    return true;
  }

  @override
  void disarm(Object heroTag) {
    if (!identical(_activeTag, heroTag)) {
      return;
    }
    _activeTag = null;
    _armedLocalRect = null;
    if (mounted) {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final content = widget.builder(context, _handle);
    final tag = _activeTag;
    final localRect = _armedLocalRect;
    final theme = Theme.of(context);
    final maskColor =
        theme.cardTheme.color ??
        (theme.useMaterial3
            ? theme.colorScheme.surfaceContainerLow
            : theme.cardColor);
    return Stack(
      fit: StackFit.passthrough,
      children: <Widget>[
        content,
        if (tag != null && localRect != null) ...[
          Positioned.fromRect(
            rect: localRect,
            child: IgnorePointer(
              child: ColoredBox(
                key: comicDetailCoverProxyMaskKey,
                color: maskColor,
              ),
            ),
          ),
          Positioned.fromRect(
            rect: localRect,
            child: IgnorePointer(
              child: Hero(
                tag: tag,
                transitionOnUserGestures: false,
                createRectTween: (Rect? begin, Rect? end) =>
                    _createStagedPopRectTween(
                      begin,
                      end,
                      readPopProgress: () => _handle._rawPopProgress,
                    ),
                child: SizedBox(
                  width: localRect.width,
                  height: localRect.height,
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _ComicDetailCoverRouteScopeData {
  _ComicDetailCoverRouteScopeData({
    required this.heroTag,
    required this.sourceBorderRadius,
    required this.capturedSourceVisual,
    required this.isProxySource,
  });

  final Object heroTag;
  final BorderRadius sourceBorderRadius;
  final _CapturedCoverVisual capturedSourceVisual;
  final bool isProxySource;
  final GlobalKey targetHeroKey = GlobalKey(
    debugLabel: 'comic_detail_cover_target_hero',
  );
  double? Function()? _rawPopProgressReader;

  double? get _rawPopProgress => _rawPopProgressReader?.call();

  _ComicDetailCoverTargetState? _activeTarget;
  final List<_ComicDetailCoverTargetState> _standbyTargets =
      <_ComicDetailCoverTargetState>[];
  bool _promotionScheduled = false;

  bool claimTarget(_ComicDetailCoverTargetState target) {
    if (_activeTarget == null || identical(_activeTarget, target)) {
      _activeTarget = target;
      _standbyTargets.remove(target);
      return true;
    }
    if (!_standbyTargets.contains(target)) {
      _standbyTargets.add(target);
    }
    return false;
  }

  void releaseTarget(_ComicDetailCoverTargetState target) {
    _standbyTargets.remove(target);
    if (!identical(_activeTarget, target)) {
      return;
    }
    _activeTarget = null;
    if (_standbyTargets.isNotEmpty && !_promotionScheduled) {
      _promotionScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _promotionScheduled = false;
        if (_activeTarget != null) {
          return;
        }
        while (_standbyTargets.isNotEmpty) {
          final next = _standbyTargets.removeAt(0);
          if (next.mounted) {
            next._onPromotedToOwner();
            break;
          }
        }
      });
    }
  }
}

class _ComicDetailCoverScope extends InheritedWidget {
  const _ComicDetailCoverScope({required this.data, required super.child});

  final _ComicDetailCoverRouteScopeData data;

  static _ComicDetailCoverRouteScopeData? maybeOf(BuildContext context) {
    return context
        .dependOnInheritedWidgetOfExactType<_ComicDetailCoverScope>()
        ?.data;
  }

  @override
  bool updateShouldNotify(covariant _ComicDetailCoverScope oldWidget) {
    return !identical(oldWidget.data, data);
  }
}

/// Destination cover target for `ComicInfoScreen` (loading and loaded states).
///
/// Infers the active transition tag and scope automatically from
/// [ComicDetailCoverRoute] without modifying `ComicInfoScreen`'s constructor.
/// Safe to wrap both mutually exclusive loading and loaded cover trees; if the
/// state transitions mid-flight, the single route-scoped [Hero] is reparented
/// cleanly without aborting flight or creating duplicate heroes.
class ComicDetailCoverTarget extends StatefulWidget {
  const ComicDetailCoverTarget({super.key, required this.child});

  final Widget child;

  @override
  State<ComicDetailCoverTarget> createState() => _ComicDetailCoverTargetState();
}

class _ComicDetailCoverTargetState extends State<ComicDetailCoverTarget> {
  final GlobalKey _coverChildKey = GlobalKey();
  _ComicDetailCoverRouteScopeData? _scope;
  bool _ownsHero = false;

  void _syncScope(_ComicDetailCoverRouteScopeData? nextScope) {
    if (!identical(_scope, nextScope)) {
      _scope?.releaseTarget(this);
      _scope = nextScope;
    }
    _ownsHero = _scope?.claimTarget(this) ?? false;
  }

  void _onPromotedToOwner() {
    if (!mounted) {
      return;
    }
    final nextOwned = _scope?.claimTarget(this) ?? false;
    if (nextOwned != _ownsHero) {
      setState(() {
        _ownsHero = nextOwned;
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncScope(_ComicDetailCoverScope.maybeOf(context));
  }

  @override
  void activate() {
    super.activate();
    _ownsHero = _scope?.claimTarget(this) ?? false;
  }

  @override
  void deactivate() {
    _scope?.releaseTarget(this);
    _ownsHero = false;
    super.deactivate();
  }

  @override
  void dispose() {
    _scope?.releaseTarget(this);
    _scope = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scope = _scope;
    if (scope == null || !_ownsHero || appShouldReduceMotion(context)) {
      return widget.child;
    }
    return Hero(
      key: scope.targetHeroKey,
      tag: scope.heroTag,
      transitionOnUserGestures: false,
      createRectTween: _createLinearRectTween,
      flightShuttleBuilder:
          (
            BuildContext flightContext,
            Animation<double> animation,
            HeroFlightDirection flightDirection,
            BuildContext fromHeroContext,
            BuildContext toHeroContext,
          ) {
            return _buildFlightShuttle(
              flightContext: flightContext,
              animation: animation,
              flightDirection: flightDirection,
              fromHeroContext: fromHeroContext,
              toHeroContext: toHeroContext,
              scope: scope,
            );
          },
      placeholderBuilder: _keepCoverMounted,
      child: KeyedSubtree(key: _coverChildKey, child: widget.child),
    );
  }
}

Widget _unkeyedHeroContent(Hero hero) {
  final child = hero.child;
  return child is KeyedSubtree ? child.child : child;
}

Widget _buildFlightShuttle({
  required BuildContext flightContext,
  required Animation<double> animation,
  required HeroFlightDirection flightDirection,
  required BuildContext fromHeroContext,
  required BuildContext toHeroContext,
  required _ComicDetailCoverRouteScopeData scope,
}) {
  final fromVisual = _captureCoverVisual(fromHeroContext);
  final toVisual = _captureCoverVisual(toHeroContext);
  final cachedSource = scope.capturedSourceVisual;

  ImageProvider<Object>? readyProvider;
  var readyFit = BoxFit.cover;
  if (flightDirection == HeroFlightDirection.push) {
    if (cachedSource.imageProvider != null) {
      readyProvider = cachedSource.imageProvider;
      readyFit = cachedSource.fit;
    } else if (fromVisual.imageProvider != null) {
      readyProvider = fromVisual.imageProvider;
      readyFit = fromVisual.fit;
    } else if (toVisual.imageProvider != null) {
      readyProvider = toVisual.imageProvider;
      readyFit = toVisual.fit;
    }
  } else {
    if (fromVisual.imageProvider != null) {
      readyProvider = fromVisual.imageProvider;
      readyFit = fromVisual.fit;
    } else if (cachedSource.imageProvider != null) {
      readyProvider = cachedSource.imageProvider;
      readyFit = cachedSource.fit;
    } else if (toVisual.imageProvider != null) {
      readyProvider = toVisual.imageProvider;
      readyFit = toVisual.fit;
    }
  }

  final anyComicImage =
      cachedSource.containsComicImage ||
      fromVisual.containsComicImage ||
      toVisual.containsComicImage;

  final Widget staticContent;
  if (readyProvider != null) {
    staticContent = Image(
      image: readyProvider,
      fit: readyFit,
      gaplessPlayback: true,
      filterQuality: FilterQuality.low,
      excludeFromSemantics: true,
    );
  } else if (anyComicImage) {
    final surface = Theme.of(flightContext).scaffoldBackgroundColor;
    staticContent = ColoredBox(
      color: Color.alphaBlend(Colors.grey.withAlpha(28), surface),
    );
  } else {
    final fromHero = fromHeroContext.widget;
    final toHero = toHeroContext.widget;
    Widget? fallbackChild;
    if (flightDirection == HeroFlightDirection.push) {
      if (!scope.isProxySource && fromHero is Hero) {
        fallbackChild = _unkeyedHeroContent(fromHero);
      } else if (toHero is Hero) {
        fallbackChild = _unkeyedHeroContent(toHero);
      }
    } else {
      if (!scope.isProxySource && toHero is Hero) {
        fallbackChild = _unkeyedHeroContent(toHero);
      } else if (fromHero is Hero) {
        fallbackChild = _unkeyedHeroContent(fromHero);
      }
    }
    staticContent = Material(
      type: MaterialType.transparency,
      child: fallbackChild ?? const SizedBox.expand(),
    );
  }

  return AnimatedBuilder(
    key: comicDetailCoverShuttleKey,
    animation: animation,
    child: staticContent,
    builder: (BuildContext context, Widget? child) {
      final BorderRadius radius;
      if (flightDirection == HeroFlightDirection.pop) {
        final rawPopProgress =
            scope._rawPopProgress ?? animation.value.clamp(0.0, 1.0);
        final glide = computeComicDetailPopCoverProgress(rawPopProgress);
        radius = BorderRadius.lerp(
          kComicDetailCoverTargetRadius,
          scope.sourceBorderRadius,
          glide,
        )!;
      } else {
        radius = BorderRadius.lerp(
          scope.sourceBorderRadius,
          kComicDetailCoverTargetRadius,
          animation.value.clamp(0.0, 1.0),
        )!;
      }
      return ClipRRect(borderRadius: radius, child: child);
    },
  );
}

/// Shared-cover transition route for `ComicInfoScreen`.
///
/// Extends [MaterialPageRoute] so existing route type checks, return values,
/// [RouteAware] hooks, focus, and native back behavior remain intact.
class ComicDetailCoverRoute<T> extends MaterialPageRoute<T> {
  ComicDetailCoverRoute({
    required WidgetBuilder builder,
    RouteSettings? settings,
    bool? requestFocus,
    bool maintainState = true,
    bool fullscreenDialog = false,
    bool allowSnapshotting = true,
    bool barrierDismissible = false,
    bool reduceMotion = false,
  }) : this._(
         builder: builder,
         settings: settings,
         requestFocus: requestFocus,
         maintainState: maintainState,
         fullscreenDialog: fullscreenDialog,
         allowSnapshotting: allowSnapshotting,
         barrierDismissible: barrierDismissible,
         reduceMotion: reduceMotion,
       );

  ComicDetailCoverRoute._({
    required super.builder,
    super.settings,
    super.requestFocus,
    super.maintainState = true,
    super.fullscreenDialog,
    super.allowSnapshotting = true,
    super.barrierDismissible = false,
    _ArmedCoverSession? session,
    bool reduceMotion = false,
  }) : _session = session,
       _reduceMotion = reduceMotion,
       _scopeData = session != null && !reduceMotion
           ? _ComicDetailCoverRouteScopeData(
               heroTag: session.heroTag,
               sourceBorderRadius: session.borderRadius,
               capturedSourceVisual: session.capturedVisual,
               isProxySource: session.isProxySource,
             )
           : null;

  final _ArmedCoverSession? _session;
  final bool _reduceMotion;
  final _ComicDetailCoverRouteScopeData? _scopeData;

  bool _hasPushCompleted = false;
  bool _reverseInterruptedPush = false;
  bool _backGestureActive = false;
  bool _disarmedForBackGesture = false;
  Rect? _popTargetRect;
  ModalRoute<dynamic>? _previousModalRoute;
  Animation<double>? _cachedAnimationSource;
  Animation<double>? _popProgressAnimation;
  double? Function()? _popProgressReader;
  Animation<double>? _pushSurfaceOpacity;
  Animation<double>? _pushContentOpacity;
  Animation<double>? _popContentOpacity;
  Animation<double>? _popFallbackOpacity;
  Animation<Offset>? _popFallbackOffset;

  void _bindPopProgress(Animation<double>? routeAnimation) {
    if (routeAnimation == null ||
        identical(routeAnimation, _popProgressAnimation)) {
      return;
    }
    _popProgressAnimation = routeAnimation;
    double reader() => 1.0 - routeAnimation.value;
    _popProgressReader = reader;
    _scopeData?._rawPopProgressReader = reader;
    _session?.handle._setRawPopProgressReader(reader);
  }

  void _ensureTransitionAnimations(Animation<double> source) {
    _bindPopProgress(source);
    if (identical(_cachedAnimationSource, source)) {
      return;
    }
    _cachedAnimationSource = source;
    _pushSurfaceOpacity = source.drive(_pushSurfaceOpacityTween);
    _pushContentOpacity = source.drive(_pushContentOpacityTween);
    _popContentOpacity = source.drive(_popContentOpacityTween);
    _popFallbackOpacity = source.drive(_popFallbackOpacityTween);
    _popFallbackOffset = source.drive(_popFallbackOffsetTween);
  }

  BuildContext? _sourceMeasureContext() {
    final prevSubtree = _previousModalRoute?.subtreeContext;
    if (prevSubtree != null && prevSubtree.mounted) {
      return prevSubtree;
    }
    return navigator?.context;
  }

  @override
  void install() {
    super.install();
    final routeAnimation = animation;
    routeAnimation?.addStatusListener(_handleRouteAnimationStatus);
    if (routeAnimation?.status == AnimationStatus.completed &&
        routeAnimation?.value == 1.0) {
      _hasPushCompleted = true;
    }
    _bindPopProgress(routeAnimation);
  }

  void _handleRouteAnimationStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed) {
      return;
    }
    _hasPushCompleted = true;
    if (_backGestureActive) {
      _backGestureActive = false;
      _popTargetRect = null;
      if (_disarmedForBackGesture) {
        _disarmedForBackGesture = false;
        final session = _session;
        final measureContext = _sourceMeasureContext();
        if (session != null &&
            measureContext != null &&
            measureContext.mounted) {
          session.handle._rearmAfterGestureCancel(
            measureContext,
            session.heroTag,
          );
        }
      }
    }
  }

  @override
  void didChangePrevious(Route<dynamic>? previousRoute) {
    super.didChangePrevious(previousRoute);
    _previousModalRoute = previousRoute is ModalRoute<dynamic>
        ? previousRoute
        : null;
  }

  bool _isMotionReduced([BuildContext? context]) {
    if (_reduceMotion) {
      return true;
    }
    if (context != null && context.mounted && appShouldReduceMotion(context)) {
      return true;
    }
    final navContext = navigator?.context;
    if (navContext != null && navContext.mounted) {
      return appShouldReduceMotion(navContext);
    }
    return false;
  }

  @override
  Duration get transitionDuration =>
      _isMotionReduced() ? Duration.zero : kComicDetailCoverPushDuration;

  @override
  Duration get reverseTransitionDuration =>
      _isMotionReduced() ? Duration.zero : kComicDetailCoverPopDuration;

  @override
  DelegatedTransitionBuilder? get delegatedTransition => null;

  // The source page must stay in its visible Navigator coordinates throughout
  // the flight. A null delegatedTransition alone still lets its Material theme
  // move it via secondaryAnimation (for example Android's 94dp left shift).
  // Suppress that secondary transition, not Hero's independent overlay flight.
  @override
  bool canTransitionFrom(TransitionRoute<dynamic> previousRoute) => false;

  @override
  Widget buildContent(BuildContext context) {
    final content = super.buildContent(context);
    final scopeData = _scopeData;
    if (scopeData == null) {
      return content;
    }
    return _ComicDetailCoverScope(data: scopeData, child: content);
  }

  bool _isPushSettled() {
    final routeAnimation = animation;
    if (routeAnimation != null) {
      return routeAnimation.status == AnimationStatus.completed &&
          routeAnimation.value == 1.0;
    }
    return _hasPushCompleted;
  }

  void _preparePopAnchor() {
    final session = _session;
    final scopeData = _scopeData;
    final navContext = navigator?.context;
    final measureContext = _sourceMeasureContext();
    final bool canGlideCover =
        session != null &&
        scopeData != null &&
        !_isMotionReduced(navContext) &&
        _isPushSettled() &&
        navContext != null &&
        navContext.mounted &&
        measureContext != null &&
        measureContext.mounted &&
        _measureElementRectInNavigator(
              scopeData.targetHeroKey.currentContext,
              navContext,
            ) !=
            null;
    if (canGlideCover) {
      final liveRect = session.handle._prepareForPop(
        measureContext,
        session.heroTag,
      );
      if (liveRect != null) {
        _popTargetRect = liveRect;
        return;
      }
    }
    _popTargetRect = null;
    if (session != null) {
      session.handle._disarm(session.heroTag);
    }
  }

  @override
  void handleStartBackGesture({double progress = 0.0}) {
    if (_isPushSettled()) {
      _hasPushCompleted = true;
      _backGestureActive = true;
      _popTargetRect = null;
      final session = _session;
      if (session != null &&
          identical(session.handle._binding?.activeHeroTag, session.heroTag)) {
        session.handle._disarm(session.heroTag);
        _disarmedForBackGesture = true;
      }
    }
    super.handleStartBackGesture(progress: progress);
  }

  @override
  void handleCancelBackGesture() {
    super.handleCancelBackGesture();
    if (animation?.status == AnimationStatus.completed) {
      _handleRouteAnimationStatus(AnimationStatus.completed);
    }
  }

  @override
  bool didPop(T? result) {
    // A pop handled internally (for example a LocalHistoryEntry closing a
    // title overlay) must leave the detail route, source Hero and pop state
    // untouched so the later real pop can still use the staged cover glide.
    if (willHandlePopInternally) {
      return super.didPop(result);
    }
    final session = _session;
    final routeAnimation = animation;
    // Only a genuinely completed push may select the settled pop path. A
    // mid-push pop must keep reversing through the push Stack even if a status
    // or stale completion flag raced with the route animation. A committed
    // back gesture is already settled even when the drag left route.value < 1.
    final settled =
        _backGestureActive ||
        (routeAnimation != null &&
            routeAnimation.status == AnimationStatus.completed &&
            routeAnimation.value == 1.0);
    if (settled) {
      _hasPushCompleted = true;
    }
    _reverseInterruptedPush = !settled;
    if (_reverseInterruptedPush) {
      final measureContext = _sourceMeasureContext();
      if (session != null &&
          (measureContext == null ||
              !measureContext.mounted ||
              !session.handle._hasVisibleSource(
                measureContext,
                session.heroTag,
              ))) {
        session.handle._disarm(session.heroTag);
      }
      _popTargetRect = null;
    } else if (_backGestureActive) {
      _backGestureActive = false;
      _disarmedForBackGesture = false;
    } else {
      _preparePopAnchor();
    }
    return super.didPop(result);
  }

  @override
  void dispose() {
    animation?.removeStatusListener(_handleRouteAnimationStatus);
    _popProgressAnimation = null;
    final reader = _popProgressReader;
    _popProgressReader = null;
    _scopeData?._rawPopProgressReader = null;
    final session = _session;
    if (session != null) {
      session.handle._clearRawPopProgressReader(reader);
      session.handle._disarm(session.heroTag);
    }
    super.dispose();
  }

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (_isMotionReduced(context)) {
      return child;
    }
    _ensureTransitionAnimations(animation);
    if (_reverseInterruptedPush) {
      // A push that is popped before settling reverses along the same push
      // surface/content curves and must keep its subtree mounted through the
      // reverse instead of switching to the settled pop or fallback paths.
      return _buildPushTransition(context, child);
    }
    if (animation.status == AnimationStatus.completed &&
        animation.value == 1.0) {
      _hasPushCompleted = true;
      // Keep the same FadeTransition wrapper as the cover-glide pop path so
      // pop start never reparents the detail subtree via GlobalKey. At opacity
      // 1.0, RenderAnimatedOpacity is a zero-cost pass-through.
      return FadeTransition(
        key: comicDetailPopContentKey,
        opacity: _popContentOpacity!,
        child: child,
      );
    }

    final bool isPopPhase =
        _hasPushCompleted &&
        (_backGestureActive ||
            (animation.status != AnimationStatus.forward &&
                (animation.status == AnimationStatus.reverse ||
                    animation.status == AnimationStatus.dismissed ||
                    (navigator?.userGestureInProgress ?? false))));

    if (isPopPhase) {
      // Non-cover detail content & background fade out in place first so the
      // underlying list reveals cleanly before only the Hero cover glides back.
      final targetRect = _popTargetRect;
      final viewportSize = MediaQuery.sizeOf(context);
      if (targetRect != null &&
          _isRectVisibleInViewport(targetRect, viewportSize)) {
        return FadeTransition(
          key: comicDetailPopContentKey,
          opacity: _popContentOpacity!,
          child: child,
        );
      }

      // Graceful fallback when target or source is offscreen, recycled, or
      // unavailable.
      return FadeTransition(
        key: comicDetailPopFallbackKey,
        opacity: _popFallbackOpacity!,
        child: SlideTransition(position: _popFallbackOffset!, child: child),
      );
    }

    // Push (and interrupted push reversing smoothly along the same curves):
    // establish light/dark surface first, then reveal non-cover content
    // cleanly while the Hero cover expands from tapped bounds to detail bounds.
    return _buildPushTransition(context, child);
  }

  Widget _buildPushTransition(BuildContext context, Widget child) {
    final surfaceColor = Theme.of(context).scaffoldBackgroundColor;
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        IgnorePointer(
          child: FadeTransition(
            key: comicDetailPushSurfaceKey,
            opacity: _pushSurfaceOpacity!,
            child: ColoredBox(color: surfaceColor),
          ),
        ),
        FadeTransition(
          key: comicDetailPushContentKey,
          opacity: _pushContentOpacity!,
          child: child,
        ),
      ],
    );
  }
}

/// Builds a [ComicDetailCoverRoute] armed from [source] when motion is enabled.
MaterialPageRoute<T> buildComicDetailCoverRoute<T>(
  BuildContext context, {
  required WidgetBuilder builder,
  ComicDetailCoverSourceHandle? source,
  RouteSettings? settings,
}) {
  final reduceMotion = appShouldReduceMotion(context);
  _ArmedCoverSession? session;
  if (!reduceMotion && source != null) {
    final navContext = Navigator.maybeOf(context)?.context ?? context;
    session = source._armForPush(navContext);
  }
  return ComicDetailCoverRoute<T>._(
    builder: builder,
    settings: settings,
    session: session,
    reduceMotion: reduceMotion,
  );
}

/// Pushes a comic detail route with shared-cover motion from [source].
Future<T?> pushComicDetailRoute<T>(
  BuildContext context, {
  required WidgetBuilder builder,
  ComicDetailCoverSourceHandle? source,
  RouteSettings? settings,
}) {
  if (!context.mounted ||
      ModalRoute.of(context)?.isCurrent == false ||
      source?._pushPending == true ||
      source?._binding?.activeHeroTag != null) {
    return Future<T?>.value(null);
  }
  if (source != null) {
    source._pushPending = true;
  }
  try {
    final route = buildComicDetailCoverRoute<T>(
      context,
      builder: builder,
      source: source,
      settings: settings,
    );
    // Navigator.push completes at didPop, before the reverse Hero finishes.
    // Keep the tile reserved until its outgoing overlay has actually gone.
    route.completed.then((_) {
      if (source != null) {
        source._pushPending = false;
      }
    });
    return Navigator.of(context).push<T>(route);
  } catch (_) {
    if (source != null) {
      source._pushPending = false;
    }
    rethrow;
  }
}
