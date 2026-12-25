import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

/// Shared base controller for asynchronous storage size calculation with
/// post-frame scheduling, generation-guarded updates, negative byte clamping,
/// error capture, and safe disposal.
abstract class StorageSizeController extends ChangeNotifier {
  int? _sizeBytes;
  bool _loading = false;
  bool _loadFailed = false;
  bool _hasRequestedLoad = false;
  bool _loadScheduled = false;
  bool _disposed = false;
  int _generation = 0;

  int? get sizeBytes => _sizeBytes;
  bool get loading => _loading;
  bool get loadFailed => _loadFailed;
  bool get hasRequestedLoad => _hasRequestedLoad;

  @protected
  bool get isDisposed => _disposed;

  /// Hook for subclasses to prevent starting a load during mutually exclusive
  /// operations (such as active cache cleanup).
  @protected
  bool get canStartLoad => true;

  @protected
  int get currentGeneration => _generation;

  @protected
  int nextGeneration() => ++_generation;

  @protected
  bool isCurrentGeneration(int generation) =>
      !_disposed && generation == _generation;

  @protected
  void markLoadRequested() {
    _hasRequestedLoad = true;
  }

  @protected
  void setLoadingState(bool value) {
    _loading = value;
  }

  @protected
  void setLoadFailedState(bool value) {
    _loadFailed = value;
  }

  @protected
  void applyMeasuredSize(int bytes) {
    _sizeBytes = bytes < 0 ? 0 : bytes;
    _loadFailed = false;
  }

  @protected
  void notifySafely() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  /// Triggered once post-frame by [ensureLoaded].
  @protected
  Future<void> triggerInitialLoad();

  /// Schedules a single post-frame asynchronous size calculation if one has not
  /// already been requested for this controller lifecycle.
  void ensureLoaded() {
    if (_disposed || _hasRequestedLoad || _loadScheduled || !canStartLoad) {
      return;
    }
    _loadScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _loadScheduled = false;
      if (_disposed || _hasRequestedLoad || !canStartLoad) {
        return;
      }
      _hasRequestedLoad = true;
      unawaited(triggerInitialLoad());
    });
  }

  /// Runs a generation-guarded asynchronous size measurement.
  @protected
  Future<void> runSizeLoad(Future<int> Function() loader) async {
    if (_disposed || !canStartLoad) {
      return;
    }
    final generation = nextGeneration();
    _hasRequestedLoad = true;
    _loading = true;
    _loadFailed = false;
    notifySafely();

    try {
      final bytes = await loader();
      if (!isCurrentGeneration(generation)) {
        return;
      }
      applyMeasuredSize(bytes);
    } catch (_) {
      if (!isCurrentGeneration(generation)) {
        return;
      }
      _loadFailed = true;
    } finally {
      if (isCurrentGeneration(generation)) {
        _loading = false;
        notifySafely();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// Manages optional external or lazy-owned [StorageSizeController] lifecycle
/// and rebuilds via [ListenableBuilder].
class StorageSizeSettingTile<T extends StorageSizeController>
    extends StatefulWidget {
  final T? controller;
  final T Function() createController;
  final Widget Function(BuildContext context, T controller) builder;

  const StorageSizeSettingTile({
    super.key,
    required this.controller,
    required this.createController,
    required this.builder,
  });

  @override
  State<StorageSizeSettingTile<T>> createState() =>
      _StorageSizeSettingTileState<T>();
}

class _StorageSizeSettingTileState<T extends StorageSizeController>
    extends State<StorageSizeSettingTile<T>> {
  T? _ownedController;

  T get _controller {
    final external = widget.controller;
    if (external != null) {
      return external;
    }
    return _ownedController ??= widget.createController();
  }

  @override
  void initState() {
    super.initState();
    _controller.ensureLoaded();
  }

  @override
  void didUpdateWidget(covariant StorageSizeSettingTile<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      if (widget.controller != null && _ownedController != null) {
        _ownedController!.dispose();
        _ownedController = null;
      }
      _controller.ensureLoaded();
    }
  }

  @override
  void dispose() {
    _ownedController?.dispose();
    _ownedController = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    return ListenableBuilder(
      listenable: controller,
      builder: (BuildContext context, Widget? _) {
        return widget.builder(context, controller);
      },
    );
  }
}
