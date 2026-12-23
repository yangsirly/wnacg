import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:wnacg/basic/commons.dart' show routeObserver;

mixin DownloadLiveSyncMixin<T extends StatefulWidget>
    on State<T>, RouteAware, WidgetsBindingObserver {
  static const Duration defaultProgressThrottle = Duration(milliseconds: 500);

  late ValueListenable<bool> _busyListenable;
  ModalRoute<void>? _subscribedRoute;

  bool _routeVisible = true;
  bool _appResumed = true;
  bool _tickerEnabled = true;
  bool _wasBusy = false;
  bool _syncInFlight = false;
  bool _pendingSync = false;
  Timer? _progressTimer;

  @protected
  ValueListenable<bool> get liveSyncBusyListenable;

  @protected
  Duration get liveSyncProgressThrottle => defaultProgressThrottle;

  @protected
  bool get liveSyncHasLoaded;

  @protected
  bool get shouldPollLiveSync => true;

  @protected
  ModalRoute<void>? get liveSyncSubscribedRoute => _subscribedRoute;

  @protected
  Future<void> performLiveSync({required bool fullSync});

  @protected
  void onLiveSyncRouteReturned() {}

  bool get _isPageVisible =>
      mounted && _routeVisible && _appResumed && _tickerEnabled;

  @override
  void initState() {
    super.initState();
    final lifecycleState = WidgetsBinding.instance.lifecycleState;
    _appResumed =
        lifecycleState == null || lifecycleState == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);

    _busyListenable = liveSyncBusyListenable;
    _wasBusy = _busyListenable.value;
    _busyListenable.addListener(_onDownloadBusyChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route != null && !identical(route, _subscribedRoute)) {
      if (_subscribedRoute != null) {
        routeObserver.unsubscribe(this);
      }
      routeObserver.subscribe(this, route);
      _subscribedRoute = route;
    }

    final nextTickerEnabled = TickerMode.of(context);
    if (_tickerEnabled != nextTickerEnabled) {
      _tickerEnabled = nextTickerEnabled;
      _handleVisibilityChanged();
    }
  }

  @override
  void didUpdateWidget(covariant T oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextBusy = liveSyncBusyListenable;
    if (!identical(nextBusy, _busyListenable)) {
      _busyListenable.removeListener(_onDownloadBusyChanged);
      _busyListenable = nextBusy;
      _wasBusy = _busyListenable.value;
      _busyListenable.addListener(_onDownloadBusyChanged);
      syncLiveSyncScheduler();
    }
  }

  @override
  void didPush() {
    _routeVisible = true;
    _handleVisibilityChanged();
  }

  @override
  void didPushNext() {
    _routeVisible = false;
    _handleVisibilityChanged();
  }

  @override
  void didPopNext() {
    _routeVisible = true;
    _pendingSync = true;
    _handleVisibilityChanged();
    onLiveSyncRouteReturned();
  }

  @override
  void didPop() {
    _routeVisible = false;
    _handleVisibilityChanged();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final nextResumed = state == AppLifecycleState.resumed;
    if (_appResumed != nextResumed) {
      _appResumed = nextResumed;
      _handleVisibilityChanged();
    }
  }

  @override
  void dispose() {
    _cancelProgressTimer();
    _busyListenable.removeListener(_onDownloadBusyChanged);
    WidgetsBinding.instance.removeObserver(this);
    if (_subscribedRoute != null) {
      routeObserver.unsubscribe(this);
      _subscribedRoute = null;
    }
    super.dispose();
  }

  @protected
  void clearPendingLiveSync() {
    _pendingSync = false;
  }

  @protected
  void resetLiveSync() {
    _cancelProgressTimer();
    _pendingSync = false;
  }

  @protected
  void completeLiveSyncLoad() {
    if (_isPageVisible && _pendingSync) {
      _drainPendingSync();
    } else {
      syncLiveSyncScheduler();
    }
  }

  @protected
  void syncLiveSyncScheduler() {
    if (!_isPageVisible ||
        !liveSyncHasLoaded ||
        !_busyListenable.value ||
        !shouldPollLiveSync) {
      _cancelProgressTimer();
      return;
    }
    _scheduleThrottledProgressTick();
  }

  @protected
  Future<void> runLiveSync({bool fullSync = false}) async {
    if (!mounted || !liveSyncHasLoaded || _syncInFlight) {
      if (fullSync && mounted) {
        _pendingSync = true;
      }
      return;
    }
    if (!fullSync && (!_isPageVisible || !_busyListenable.value)) {
      _cancelProgressTimer();
      return;
    }
    _cancelProgressTimer();
    _syncInFlight = true;
    try {
      await performLiveSync(fullSync: fullSync);
    } catch (_) {
      // Keep the currently visible download state on transient sync errors.
    } finally {
      _syncInFlight = false;
      if (mounted) {
        if (_pendingSync) {
          _drainPendingSync();
        } else {
          syncLiveSyncScheduler();
        }
      }
    }
  }

  void _cancelProgressTimer() {
    _progressTimer?.cancel();
    _progressTimer = null;
  }

  void _requestFullSync() {
    if (!mounted) return;
    _pendingSync = true;
    _drainPendingSync();
  }

  void _drainPendingSync() {
    if (!_pendingSync ||
        !_isPageVisible ||
        !liveSyncHasLoaded ||
        _syncInFlight) {
      return;
    }
    _pendingSync = false;
    unawaited(runLiveSync(fullSync: true));
  }

  void _handleVisibilityChanged() {
    if (!_isPageVisible) {
      _cancelProgressTimer();
      return;
    }
    if (!liveSyncHasLoaded) {
      return;
    }
    if (_pendingSync) {
      _drainPendingSync();
      return;
    }
    if (_busyListenable.value && shouldPollLiveSync) {
      _scheduleThrottledProgressTick();
    }
  }

  void _onDownloadBusyChanged() {
    if (!mounted) return;
    final busy = _busyListenable.value;
    final becameIdle = _wasBusy && !busy;
    _wasBusy = busy;

    if (!busy) {
      _cancelProgressTimer();
      if (becameIdle) {
        _requestFullSync();
      }
      return;
    }

    if (_isPageVisible) {
      if (liveSyncHasLoaded && shouldPollLiveSync) {
        _scheduleThrottledProgressTick();
      }
    } else if (shouldPollLiveSync) {
      _pendingSync = true;
    }
  }

  void _scheduleThrottledProgressTick() {
    if (!_isPageVisible ||
        !_busyListenable.value ||
        _syncInFlight ||
        !shouldPollLiveSync) {
      return;
    }
    if (_progressTimer != null) {
      return;
    }
    _progressTimer = Timer(liveSyncProgressThrottle, () {
      _progressTimer = null;
      if (!_isPageVisible || !_busyListenable.value || !shouldPollLiveSync) {
        return;
      }
      unawaited(runLiveSync());
    });
  }
}
