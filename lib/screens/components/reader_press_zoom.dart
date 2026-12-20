import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'reader_press_zoom_geometry.dart';

export 'reader_press_zoom_geometry.dart';

const Duration kReaderPressZoomHoldDuration = Duration(milliseconds: 300);
const double kReaderPressZoomScale = 2.0;
const Duration kReaderPressZoomInDuration = Duration(milliseconds: 160);
const Duration kReaderPressZoomOutDuration = Duration(milliseconds: 180);

const Key kReaderPressZoomTransformKey =
    ValueKey<String>('reader_press_zoom_transform');

/// Controller for coordinating exclusion zones (such as in-list action buttons)
/// and programmatic cancellation with [ReaderPressZoom].
class ReaderPressZoomController {
  _ReaderPressZoomState? _state;
  final Set<int> _ignoredPointers = <int>{};

  void _attach(_ReaderPressZoomState state) {
    _state = state;
  }

  void _detach(_ReaderPressZoomState state) {
    if (identical(_state, state)) {
      _state = null;
    }
    _ignoredPointers.clear();
  }

  /// Marks [pointer] as originating from a non-reading interactive control so
  /// [ReaderPressZoom] will not arm on that touch sequence.
  void ignorePointer(int pointer) {
    if (_ignoredPointers.length >= 32) {
      _ignoredPointers.clear();
    }
    _ignoredPointers.add(pointer);
  }

  bool _consumeIgnoredPointer(int pointer) {
    return _ignoredPointers.remove(pointer);
  }

  /// Cancels any armed or active press-zoom session.
  void cancel({bool immediate = false}) {
    _state?._cancelExternal(immediate: immediate);
  }

  bool get isActive => _state?._isActive ?? false;

  bool get isTransforming => !(_state?._isIdentity ?? true);

  double get currentScale => _state?._scale ?? 1.0;

  Offset get currentTranslation =>
      Offset(_state?._tx ?? 0.0, _state?._ty ?? 0.0);

  ReaderPressZoomPlacement? get currentPlacement => _state?._activePlacement;
}

/// Marks a child widget inside a [ReaderPressZoom] subtree (for example, an
/// in-list "Next Chapter" button) so holding on it never triggers press-zoom.
class ReaderPressZoomExclude extends StatelessWidget {
  final ReaderPressZoomController? controller;
  final Widget child;

  const ReaderPressZoomExclude({
    super.key,
    required this.controller,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final ctrl = controller;
    if (ctrl == null) {
      return child;
    }
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (PointerDownEvent event) {
        ctrl.ignorePointer(event.pointer);
      },
      child: child,
    );
  }
}

/// Android unified press-and-hold (~300ms) temporary 2x zoom wrapper for the
/// comic reading viewport.
///
/// Applies a GPU-composited affine [Transform] over [child] using ergonomic
/// fingertip avoidance and zero-blank edge constraints without mutating the
/// underlying reader's scale, pan, scroll offset, or page index. Only the inner
/// [AnimatedBuilder] inside a [RepaintBoundary] updates during zoom and drag,
/// keeping child rebuilds, sibling repaints, and image re-decodes at zero.
class ReaderPressZoom extends StatefulWidget {
  final Widget child;
  final ReaderPressZoomController? controller;
  final double zoomScale;
  final Duration holdDuration;
  final EdgeInsets visibleInsets;
  final double preferredAvoidanceOffset;

  const ReaderPressZoom({
    super.key,
    required this.child,
    this.controller,
    this.zoomScale = kReaderPressZoomScale,
    this.holdDuration = kReaderPressZoomHoldDuration,
    this.visibleInsets = EdgeInsets.zero,
    this.preferredAvoidanceOffset = kReaderPressZoomPreferredAvoidance,
  });

  @override
  State<ReaderPressZoom> createState() => _ReaderPressZoomState();
}

enum _PressZoomPhase {
  idle,
  zoomingIn,
  active,
  restoring,
}

class _TransformNotifier extends ChangeNotifier {
  void notify() => notifyListeners();
}

class _ReaderPressZoomState extends State<ReaderPressZoom>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _animController;
  final _TransformNotifier _transformNotifier = _TransformNotifier();
  _PressZoomGestureRecognizer? _recognizer;

  _PressZoomPhase _phase = _PressZoomPhase.idle;
  double _scale = 1.0;
  double _tx = 0.0;
  double _ty = 0.0;

  double _fromScale = 1.0;
  double _fromTx = 0.0;
  double _fromTy = 0.0;

  Offset _focal = Offset.zero;
  Offset _baseTranslation = Offset.zero;
  Offset _pan = Offset.zero;
  Offset _lastLocal = Offset.zero;
  ReaderPressZoomPlacement? _activePlacement;

  bool _enabled = false;
  bool _disableAnimations = false;
  bool _routeIsCurrent = true;
  bool _appResumed = true;
  bool _scrollActive = false;

  bool get _isActive =>
      _phase == _PressZoomPhase.zoomingIn || _phase == _PressZoomPhase.active;

  bool get _isIdentity =>
      _phase == _PressZoomPhase.idle &&
      _scale == 1.0 &&
      _tx == 0.0 &&
      _ty == 0.0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.controller?._attach(this);
    _animController = AnimationController(vsync: this)
      ..addListener(_onAnimationTick)
      ..addStatusListener(_onAnimationStatus);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextEnabled = Theme.of(context).platform == TargetPlatform.android;
    _disableAnimations = MediaQuery.disableAnimationsOf(context);
    final nextRouteIsCurrent = ModalRoute.of(context)?.isCurrent ?? true;

    final wasEnabled = _enabled;
    final wasCurrent = _routeIsCurrent;
    _enabled = nextEnabled;
    _routeIsCurrent = nextRouteIsCurrent;

    if ((wasEnabled && !_enabled) || (wasCurrent && !_routeIsCurrent)) {
      _scrollActive = false;
      _cancelExternal(immediate: true, notify: false);
    }
  }

  @override
  void didUpdateWidget(covariant ReaderPressZoom oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?._detach(this);
      widget.controller?._attach(this);
    }
    if (oldWidget.holdDuration != widget.holdDuration) {
      _recognizer?.abort();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _appResumed = state == AppLifecycleState.resumed;
    if (!_appResumed) {
      _scrollActive = false;
      _cancelExternal(immediate: true);
    }
  }

  @override
  void didChangeMetrics() {
    if (_isActive) {
      _cancelExternal(immediate: true);
    }
  }

  @override
  void deactivate() {
    _scrollActive = false;
    _cancelExternal(immediate: true, notify: false);
    super.deactivate();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.controller?._detach(this);
    _recognizer?.abort();
    _recognizer = null;
    _animController
      ..removeListener(_onAnimationTick)
      ..removeStatusListener(_onAnimationStatus)
      ..dispose();
    _transformNotifier.dispose();
    super.dispose();
  }

  bool _canArm(PointerDownEvent event) {
    if (widget.controller?._consumeIgnoredPointer(event.pointer) ?? false) {
      return false;
    }
    return _enabled && _routeIsCurrent && _appResumed && !_scrollActive;
  }

  bool _canActivate() {
    return mounted &&
        _enabled &&
        _routeIsCurrent &&
        _appResumed &&
        !_scrollActive;
  }

  void _cancelExternal({required bool immediate, bool notify = true}) {
    _recognizer?.abort(notifyCancel: false);
    if (_isIdentity) {
      return;
    }
    if (immediate || _disableAnimations) {
      _resetImmediate(notify: notify);
    } else {
      _startRestore();
    }
  }

  void _resetImmediate({bool notify = true}) {
    _animController.stop();
    if (_phase == _PressZoomPhase.idle &&
        _scale == 1.0 &&
        _tx == 0.0 &&
        _ty == 0.0) {
      return;
    }
    _phase = _PressZoomPhase.idle;
    _scale = 1.0;
    _tx = 0.0;
    _ty = 0.0;
    _baseTranslation = Offset.zero;
    _pan = Offset.zero;
    _activePlacement = null;
    if (notify) {
      _transformNotifier.notify();
    }
  }

  Size? _viewportSize() {
    final renderObject = context.findRenderObject();
    if (renderObject is! RenderBox || !renderObject.hasSize) {
      return null;
    }
    final size = renderObject.size;
    if (size.width <= 0 || size.height <= 0) {
      return null;
    }
    return size;
  }

  Offset? _globalToLocal(Offset globalPosition) {
    final renderObject = context.findRenderObject();
    if (renderObject is! RenderBox || !renderObject.hasSize) {
      return null;
    }
    return renderObject.globalToLocal(globalPosition);
  }

  void _onPressZoomStart(Offset globalPosition) {
    if (!mounted) return;
    final size = _viewportSize();
    final local = _globalToLocal(globalPosition);
    if (size == null || local == null) {
      return;
    }

    _animController.stop();
    _fromScale = _scale;
    _fromTx = _tx;
    _fromTy = _ty;
    _focal = Offset(
      local.dx.clamp(0.0, size.width),
      local.dy.clamp(0.0, size.height),
    );
    final placement = computeReaderPressZoomPlacement(
      viewport: size,
      focal: _focal,
      scale: widget.zoomScale,
      visibleInsets: widget.visibleInsets,
      preferredOffset: widget.preferredAvoidanceOffset,
    );
    _activePlacement = placement;
    _baseTranslation = placement.translation;
    _pan = Offset.zero;
    _lastLocal = local;

    HapticFeedback.selectionClick();

    if (_disableAnimations) {
      _phase = _PressZoomPhase.active;
      _scale = widget.zoomScale;
      _tx = _baseTranslation.dx;
      _ty = _baseTranslation.dy;
      _transformNotifier.notify();
      return;
    }

    _phase = _PressZoomPhase.zoomingIn;
    _animController.duration = kReaderPressZoomInDuration;
    _animController.forward(from: 0.0);
  }

  void _onPressZoomUpdate(Offset globalPosition) {
    if (!mounted || !_isActive) return;
    final size = _viewportSize();
    final local = _globalToLocal(globalPosition);
    if (size == null || local == null) {
      return;
    }

    final delta = local - _lastLocal;
    _lastLocal = local;
    if (delta == Offset.zero) {
      return;
    }

    final targetScale = widget.zoomScale;
    final clamped = clampReaderPressZoomTranslation(
      viewport: size,
      scale: targetScale,
      translation: _baseTranslation + _pan + delta,
    );
    final nextPan = clamped - _baseTranslation;
    if (nextPan == _pan) {
      return;
    }
    _pan = nextPan;

    if (_phase == _PressZoomPhase.active) {
      if (_scale == targetScale && _tx == clamped.dx && _ty == clamped.dy) {
        return;
      }
      _scale = targetScale;
      _tx = clamped.dx;
      _ty = clamped.dy;
      _transformNotifier.notify();
    } else if (_phase == _PressZoomPhase.zoomingIn) {
      _applyZoomInTick();
    }
  }

  void _onPressZoomEnd() {
    if (!mounted) return;
    _startRestore();
  }

  void _onPressZoomCancel() {
    if (!mounted) return;
    _startRestore();
  }

  void _startRestore() {
    _animController.stop();
    if (_phase == _PressZoomPhase.idle &&
        _scale == 1.0 &&
        _tx == 0.0 &&
        _ty == 0.0) {
      return;
    }
    if (_disableAnimations) {
      _resetImmediate();
      return;
    }
    _fromScale = _scale;
    _fromTx = _tx;
    _fromTy = _ty;
    _phase = _PressZoomPhase.restoring;
    _animController.duration = kReaderPressZoomOutDuration;
    _animController.forward(from: 0.0);
  }

  void _applyZoomInTick() {
    final t = Curves.easeOutCubic.transform(_animController.value);
    final targetScale = widget.zoomScale;
    final targetTx = _baseTranslation.dx + _pan.dx;
    final targetTy = _baseTranslation.dy + _pan.dy;
    final nextScale = ui.lerpDouble(_fromScale, targetScale, t)!;
    final nextTx = ui.lerpDouble(_fromTx, targetTx, t)!;
    final nextTy = ui.lerpDouble(_fromTy, targetTy, t)!;
    if (nextScale == _scale && nextTx == _tx && nextTy == _ty) {
      return;
    }
    _scale = nextScale;
    _tx = nextTx;
    _ty = nextTy;
    _transformNotifier.notify();
  }

  void _onAnimationTick() {
    if (_phase == _PressZoomPhase.zoomingIn) {
      _applyZoomInTick();
    } else if (_phase == _PressZoomPhase.restoring) {
      final t = Curves.easeOutCubic.transform(_animController.value);
      final nextScale = ui.lerpDouble(_fromScale, 1.0, t)!;
      final nextTx = ui.lerpDouble(_fromTx, 0.0, t)!;
      final nextTy = ui.lerpDouble(_fromTy, 0.0, t)!;
      if (nextScale == _scale && nextTx == _tx && nextTy == _ty) {
        return;
      }
      _scale = nextScale;
      _tx = nextTx;
      _ty = nextTy;
      _transformNotifier.notify();
    }
  }

  void _onAnimationStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed) {
      return;
    }
    if (_phase == _PressZoomPhase.zoomingIn) {
      _phase = _PressZoomPhase.active;
      final nextScale = widget.zoomScale;
      final nextTx = _baseTranslation.dx + _pan.dx;
      final nextTy = _baseTranslation.dy + _pan.dy;
      if (_scale != nextScale || _tx != nextTx || _ty != nextTy) {
        _scale = nextScale;
        _tx = nextTx;
        _ty = nextTy;
        _transformNotifier.notify();
      }
    } else if (_phase == _PressZoomPhase.restoring) {
      _phase = _PressZoomPhase.idle;
      _scale = 1.0;
      _tx = 0.0;
      _ty = 0.0;
      _baseTranslation = Offset.zero;
      _pan = Offset.zero;
      _activePlacement = null;
      _transformNotifier.notify();
    }
  }

  bool _handleScrollNotification(ScrollNotification notification) {
    if (notification.depth != 0) {
      return false;
    }
    if (notification is ScrollStartNotification) {
      _scrollActive = true;
      if (_recognizer != null && _recognizer!.isArming) {
        _recognizer!.abort();
      }
    } else if (notification is ScrollUpdateNotification) {
      final delta = notification.scrollDelta;
      if (delta != null && delta.abs() > 0.5) {
        _scrollActive = true;
        if (_recognizer != null && _recognizer!.isArming) {
          _recognizer!.abort();
        }
      }
    } else if (notification is ScrollEndNotification) {
      _scrollActive = false;
    }
    return false;
  }

  Matrix4 _buildTransformMatrix() {
    return Matrix4(
      _scale, 0.0, 0.0, 0.0,
      0.0, _scale, 0.0, 0.0,
      0.0, 0.0, 1.0, 0.0,
      _tx, _ty, 0.0, 1.0,
    );
  }

  @override
  Widget build(BuildContext context) {
    return NotificationListener<ScrollNotification>(
      onNotification: _handleScrollNotification,
      child: RawGestureDetector(
        behavior: HitTestBehavior.translucent,
        gestures: <Type, GestureRecognizerFactory>{
          _PressZoomGestureRecognizer: GestureRecognizerFactoryWithHandlers<
              _PressZoomGestureRecognizer>(
            () => _PressZoomGestureRecognizer(
              holdDuration: widget.holdDuration,
              canArm: _canArm,
              canActivate: _canActivate,
              onStart: _onPressZoomStart,
              onUpdate: _onPressZoomUpdate,
              onEnd: _onPressZoomEnd,
              onCancel: _onPressZoomCancel,
              debugOwner: this,
            ),
            (_PressZoomGestureRecognizer instance) {
              _recognizer = instance;
              instance
                ..canArm = _canArm
                ..canActivate = _canActivate
                ..onStart = _onPressZoomStart
                ..onUpdate = _onPressZoomUpdate
                ..onEnd = _onPressZoomEnd
                ..onCancel = _onPressZoomCancel;
            },
          ),
        },
        child: RepaintBoundary(
          child: AnimatedBuilder(
            animation: _transformNotifier,
            child: widget.child,
            builder: (BuildContext context, Widget? child) {
              final identity = _isIdentity;
              return ClipRect(
                clipBehavior: identity ? Clip.none : Clip.hardEdge,
                child: Transform(
                  key: kReaderPressZoomTransformKey,
                  transform:
                      identity ? Matrix4.identity() : _buildTransformMatrix(),
                  alignment: Alignment.topLeft,
                  child: child,
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

class _PressZoomGestureRecognizer extends PrimaryPointerGestureRecognizer {
  _PressZoomGestureRecognizer({
    required Duration holdDuration,
    required this.canArm,
    required this.canActivate,
    required this.onStart,
    required this.onUpdate,
    required this.onEnd,
    required this.onCancel,
    super.debugOwner,
  }) : super(
          deadline: holdDuration,
          postAcceptSlopTolerance: null,
          supportedDevices: const <PointerDeviceKind>{
            PointerDeviceKind.touch,
            PointerDeviceKind.stylus,
            PointerDeviceKind.invertedStylus,
          },
        );

  bool Function(PointerDownEvent event) canArm;
  bool Function() canActivate;
  void Function(Offset globalPosition) onStart;
  void Function(Offset globalPosition) onUpdate;
  void Function() onEnd;
  void Function() onCancel;

  bool _pressZoomAccepted = false;
  bool _globalRouteRegistered = false;
  Offset? _lastGlobalPosition;

  bool get isArming =>
      state == GestureRecognizerState.possible && !_pressZoomAccepted;

  @override
  bool isPointerAllowed(PointerDownEvent event) {
    if (state != GestureRecognizerState.ready || _pressZoomAccepted) {
      // A second pointer landed while tracking the primary pointer: abort so
      // two-finger pinch or interruption cleanly takes precedence.
      abort();
      return false;
    }
    if (!canArm(event)) {
      return false;
    }
    return super.isPointerAllowed(event);
  }

  @override
  void addAllowedPointer(PointerDownEvent event) {
    _lastGlobalPosition = event.position;
    _registerGlobalRoute();
    super.addAllowedPointer(event);
  }

  @override
  void handleNonAllowedPointer(PointerDownEvent event) {
    if (state == GestureRecognizerState.possible && !_pressZoomAccepted) {
      super.handleNonAllowedPointer(event);
    }
  }

  @override
  void acceptGesture(int pointer) {
    // Winning the arena via sweep or being the sole recognizer must not
    // activate press-zoom before the 300ms hold deadline completes.
  }

  @override
  void didExceedDeadline() {
    final pointer = primaryPointer;
    if (pointer == null || _pressZoomAccepted) {
      return;
    }
    if (!canActivate()) {
      resolve(GestureDisposition.rejected);
      stopTrackingPointer(pointer);
      return;
    }
    resolve(GestureDisposition.accepted);
    _pressZoomAccepted = true;
    super.acceptGesture(pointer);
    final origin = _lastGlobalPosition ?? initialPosition?.global;
    if (origin != null) {
      onStart(origin);
    }
  }

  @override
  void handlePrimaryPointer(PointerEvent event) {
    if (event is PointerDownEvent) {
      _lastGlobalPosition = event.position;
    } else if (event is PointerMoveEvent) {
      _lastGlobalPosition = event.position;
      if (_pressZoomAccepted) {
        onUpdate(event.position);
      }
    } else if (event is PointerUpEvent) {
      final wasAccepted = _pressZoomAccepted;
      _pressZoomAccepted = false;
      if (wasAccepted) {
        onEnd();
      } else {
        resolve(GestureDisposition.rejected);
      }
    } else if (event is PointerCancelEvent) {
      final wasAccepted = _pressZoomAccepted;
      _pressZoomAccepted = false;
      if (wasAccepted) {
        onCancel();
      } else {
        resolve(GestureDisposition.rejected);
      }
    }
  }

  @override
  void rejectGesture(int pointer) {
    if (pointer == primaryPointer) {
      _unregisterGlobalRoute();
      _pressZoomAccepted = false;
    }
    super.rejectGesture(pointer);
  }

  @override
  void didStopTrackingLastPointer(int pointer) {
    _unregisterGlobalRoute();
    _pressZoomAccepted = false;
    _lastGlobalPosition = null;
    super.didStopTrackingLastPointer(pointer);
  }

  void abort({bool notifyCancel = true}) {
    final wasAccepted = _pressZoomAccepted;
    _pressZoomAccepted = false;
    _unregisterGlobalRoute();
    final pointer = primaryPointer;
    if (state == GestureRecognizerState.possible && pointer != null) {
      if (!wasAccepted) {
        resolve(GestureDisposition.rejected);
      }
      stopTrackingPointer(pointer);
    }
    if (wasAccepted && notifyCancel) {
      onCancel();
    }
  }

  void _registerGlobalRoute() {
    if (_globalRouteRegistered) return;
    _globalRouteRegistered = true;
    GestureBinding.instance.pointerRouter.addGlobalRoute(_handleGlobalPointer);
  }

  void _unregisterGlobalRoute() {
    if (!_globalRouteRegistered) return;
    _globalRouteRegistered = false;
    GestureBinding.instance.pointerRouter
        .removeGlobalRoute(_handleGlobalPointer);
  }

  void _handleGlobalPointer(PointerEvent event) {
    if (event is PointerDownEvent &&
        primaryPointer != null &&
        event.pointer != primaryPointer) {
      abort();
    }
  }

  @override
  void dispose() {
    _unregisterGlobalRoute();
    super.dispose();
  }

  @override
  String get debugDescription => 'reader press zoom';
}
