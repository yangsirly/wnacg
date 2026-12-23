import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:wnacg/basic/methods.dart';

enum FeedNetworkKind { wifi, mobile, offline, other }

final FeedNetworkPolicy feedNetwork = FeedNetworkPolicy();

/// Permission for bounded, foreground feed preloading, not a download service.
/// Unknown networks and unreadable preferences never opt mobile data in.
class FeedNetworkPolicy extends ChangeNotifier with WidgetsBindingObserver {
  FeedNetworkPolicy({@visibleForTesting bool? monitorNetwork})
    : this._(
        load: () => methods.loadProperty(k: _propertyKey),
        save: (value) async {
          await methods.saveProperty(k: _propertyKey, v: value.toString());
        },
        loadDownloadOnlyWifi: () =>
            methods.loadProperty(k: _downloadOnlyWifiKey),
        saveDownloadOnlyWifi: (value) async {
          await methods.saveProperty(
            k: _downloadOnlyWifiKey,
            v: value.toString(),
          );
        },
        networkEvents: _nativeNetworkEvents,
        monitorNetwork: monitorNetwork ?? (!kIsWeb && Platform.isAndroid),
      );

  /// In-memory storage/streams keep tests away from real files and devices.
  @visibleForTesting
  FeedNetworkPolicy.forTesting({
    required Future<String> Function() loadProperty,
    required Future<void> Function(bool value) saveProperty,
    Future<String> Function()? loadDownloadOnlyWifi,
    Future<void> Function(bool value)? saveDownloadOnlyWifi,
    Stream<Object?> Function()? networkEvents,
    bool monitorNetwork = true,
  }) : this._(
         load: loadProperty,
         save: saveProperty,
         loadDownloadOnlyWifi: loadDownloadOnlyWifi ?? (() async => ''),
         saveDownloadOnlyWifi: saveDownloadOnlyWifi ?? ((_) async {}),
         networkEvents: networkEvents ?? _nativeNetworkEvents,
         monitorNetwork: monitorNetwork,
       );

  FeedNetworkPolicy._({
    required Future<String> Function() load,
    required Future<void> Function(bool value) save,
    required Future<String> Function() loadDownloadOnlyWifi,
    required Future<void> Function(bool value) saveDownloadOnlyWifi,
    required Stream<Object?> Function() networkEvents,
    required bool monitorNetwork,
  }) : _load = load,
       _save = save,
       _loadDownloadOnlyWifi = loadDownloadOnlyWifi,
       _saveDownloadOnlyWifi = saveDownloadOnlyWifi,
       _networkEvents = networkEvents,
       _monitorNetwork = monitorNetwork;

  static const String _propertyKey = 'allow_mobile_preload';
  static const String _downloadOnlyWifiKey = 'download_only_wifi';

  final Future<String> Function() _load;
  final Future<void> Function(bool value) _save;
  final Future<String> Function() _loadDownloadOnlyWifi;
  final Future<void> Function(bool value) _saveDownloadOnlyWifi;
  final Stream<Object?> Function() _networkEvents;
  final bool _monitorNetwork;
  WidgetsBinding? _binding;
  Future<void>? _initialization;
  Future<void> _writes = Future<void>.value();
  Future<void> _downloadWifiWrites = Future<void>.value();
  Future<void> _monitoring = Future<void>.value();
  StreamSubscription<Object?>? _subscription;
  FeedNetworkKind _nativeKind = FeedNetworkKind.other;
  FeedNetworkKind _lastKnownForegroundKind = FeedNetworkKind.other;
  FeedNetworkKind? _debugKind;
  bool _allowMobilePreload = false;
  bool _userChangedPreference = false;
  bool _downloadOnlyWifi = true;
  bool _userChangedDownloadOnlyWifi = false;
  bool _foreground = false;
  bool _disposed = false;
  int _initGeneration = 0;
  int _networkGeneration = 0;

  bool get allowMobilePreload => _allowMobilePreload;

  /// Whether offline comic downloads are restricted to Wi-Fi networks.
  /// Defaults to `true` (`saved != 'false'`) to protect metered cellular data.
  bool get downloadOnlyWifi => _downloadOnlyWifi;

  FeedNetworkKind get kind => _debugKind ?? _nativeKind;

  /// Whether offline comic downloads may dispatch network work right now.
  ///
  /// Non-Android/desktop/test builds without an explicit debug network override
  /// (`!_monitorNetwork && _debugKind == null`) are allowed so they never stall.
  /// On Android (or when a debug kind override is active), `mobile` is blocked
  /// while [downloadOnlyWifi] is `true`, `offline` is blocked, and `wifi` is
  /// allowed. While backgrounded on Android (where `MainActivity.onStop` pauses
  /// the foreground event stream and resets `_nativeKind` to `other`), an active
  /// Wi-Fi session continues cleanly unless the network was not Wi-Fi.
  bool get canRunDownloads {
    if (_disposed) return false;
    if (_debugKind == null && !_monitorNetwork) {
      return true;
    }
    final effectiveKind = kind;
    return switch (effectiveKind) {
      FeedNetworkKind.wifi => true,
      FeedNetworkKind.mobile => !_downloadOnlyWifi,
      FeedNetworkKind.offline => false,
      FeedNetworkKind.other =>
        !_downloadOnlyWifi ||
            (!_foreground && _lastKnownForegroundKind == FeedNetworkKind.wifi),
    };
  }

  /// Backgrounding closes the gate immediately, including for test overrides.
  bool get eager =>
      !_disposed &&
      _foreground &&
      (switch (kind) {
        FeedNetworkKind.wifi => true,
        FeedNetworkKind.mobile => _allowMobilePreload,
        FeedNetworkKind.offline || FeedNetworkKind.other => false,
      });

  /// Reloads the persisted `allow_mobile_preload` setting from storage without
  /// touching platform observers, notifying listeners if the value changed.
  Future<void> reloadAllowMobilePreload() async {
    if (_disposed) return;
    try {
      final saved = await _load();
      if (_disposed) return;
      final value = saved == 'true';
      _userChangedPreference = false;
      if (_allowMobilePreload != value) {
        _allowMobilePreload = value;
        notifyListeners();
      }
    } catch (_) {
      // Keep current in-memory value on transient storage error.
    }
  }

  /// Reloads the persisted `download_only_wifi` setting from storage without
  /// touching platform observers, notifying listeners if the value changed.
  Future<void> reloadDownloadOnlyWifi() async {
    if (_disposed) return;
    try {
      final saved = await _loadDownloadOnlyWifi();
      if (_disposed) return;
      final value = saved != 'false';
      _userChangedDownloadOnlyWifi = false;
      if (_downloadOnlyWifi != value) {
        _downloadOnlyWifi = value;
        notifyListeners();
      }
    } catch (_) {
      // Keep current in-memory value on transient storage error.
    }
  }

  /// Idempotent and lazy. Lists can call this without awaiting it in build/init.
  /// Neither storage nor native channel activation blocks the first frame.
  ///
  /// Concurrent calls share the active attempt, and a successful read is cached
  /// for the lifetime of the policy. If reading the saved preference fails
  /// transiently (for example before storage is ready), the conservative
  /// default remains in place and the cached future is cleared so a later
  /// [ensureInitialized] call can retry without background polling.
  Future<void> ensureInitialized() {
    if (_disposed) return Future<void>.value();
    final existing = _initialization;
    if (existing != null) return existing;
    final generation = _initGeneration;
    late final Future<void> attempt;
    attempt = Future<void>.microtask(() => _initialize(attempt, generation));
    _initialization = attempt;
    return attempt;
  }

  Future<void> _initialize(Future<void> attempt, int generation) async {
    if (_disposed || generation != _initGeneration) return;
    if (_binding == null) {
      final binding = WidgetsFlutterBinding.ensureInitialized();
      _binding = binding;
      binding.addObserver(this);
      _setForeground(binding.lifecycleState == AppLifecycleState.resumed);
    }
    var preloadFailed = false;
    if (!_userChangedPreference) {
      try {
        final saved = await _load();
        // A late read, even one begun before a toggle, must never undo the user.
        if (!_disposed &&
            generation == _initGeneration &&
            !_userChangedPreference) {
          final value = saved == 'true';
          if (_allowMobilePreload != value) {
            _allowMobilePreload = value;
            notifyListeners();
          }
        }
      } catch (_) {
        preloadFailed = true;
      }
    }

    var downloadWifiFailed = false;
    if (!_userChangedDownloadOnlyWifi) {
      try {
        final saved = await _loadDownloadOnlyWifi();
        if (!_disposed &&
            generation == _initGeneration &&
            !_userChangedDownloadOnlyWifi) {
          final value = saved != 'false';
          if (_downloadOnlyWifi != value) {
            _downloadOnlyWifi = value;
            notifyListeners();
          }
        }
      } catch (_) {
        downloadWifiFailed = true;
      }
    }

    if ((preloadFailed || downloadWifiFailed) &&
        !_disposed &&
        generation == _initGeneration &&
        identical(_initialization, attempt) &&
        (!_userChangedPreference || !_userChangedDownloadOnlyWifi)) {
      _initialization = null;
    }
  }

  /// Updates [downloadOnlyWifi] synchronously and persists the preference.
  Future<void> setDownloadOnlyWifi(bool value) {
    if (_disposed) return Future<void>.value();
    _userChangedDownloadOnlyWifi = true;
    final write = _downloadWifiWrites.then((_) async {
      try {
        await _saveDownloadOnlyWifi(value);
      } catch (_) {
        // No retry loop or unhandled async error if storage is unavailable.
      }
    });
    _downloadWifiWrites = write;
    unawaited(ensureInitialized());
    if (_downloadOnlyWifi != value) {
      _downloadOnlyWifi = value;
      notifyListeners();
    }
    return write;
  }

  /// Updates synchronously; completion means this save attempt has finished.
  /// Network events never write this preference. Writes are ordered, including
  /// reentrant listener toggles. A storage failure is contained, leaves the
  /// explicit session choice intact, and does not poison subsequent saves.
  Future<void> setAllowMobilePreload(bool value) {
    if (_disposed) return Future<void>.value();
    _userChangedPreference = true;
    final write = _writes.then((_) async {
      try {
        await _save(value);
      } catch (_) {
        // No retry loop or unhandled async error if storage is unavailable.
      }
    });
    _writes = write;
    unawaited(ensureInitialized());
    if (_allowMobilePreload != value) {
      _allowMobilePreload = value;
      notifyListeners();
    }
    return write;
  }

  /// Forces the effective kind for tests; null restores the latest native kind.
  /// Does not change persistence, lifecycle gating, or the underlying events.
  void debugSetKind(FeedNetworkKind? value) {
    if (_disposed || _debugKind == value) return;
    _debugKind = value;
    notifyListeners();
  }

  /// Resets cached initialization, preference, and test overrides on the
  /// shared policy without disposing it, so tests do not depend on run order.
  @visibleForTesting
  Future<void> debugResetForTest() async {
    if (_disposed) return;
    _initGeneration++;
    final pendingInit = _initialization;
    _initialization = null;
    _debugKind = null;
    _allowMobilePreload = false;
    _userChangedPreference = false;
    _downloadOnlyWifi = true;
    _userChangedDownloadOnlyWifi = false;
    _foreground = false;
    _nativeKind = FeedNetworkKind.other;
    _lastKnownForegroundKind = FeedNetworkKind.other;
    _binding?.removeObserver(this);
    _binding = null;
    _queueMonitoringChange();
    if (pendingInit != null) {
      await pendingInit;
    }
    await _writes;
    await _downloadWifiWrites;
    await _monitoring;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_disposed) return;
    _setForeground(state == AppLifecycleState.resumed);
  }

  void _setForeground(bool value) {
    if (_foreground == value) return;
    if (!value) {
      _lastKnownForegroundKind = _nativeKind;
    } else {
      _lastKnownForegroundKind = FeedNetworkKind.other;
    }
    _foreground = value;
    // Never reuse a stale Wi-Fi result on resume before the fresh event arrives.
    _nativeKind = FeedNetworkKind.other;
    _queueMonitoringChange();
    notifyListeners();
  }

  void _queueMonitoringChange() {
    final generation = ++_networkGeneration;
    // Serialize cancel/listen: a delayed old cancel must not cancel a new listen.
    _monitoring = _monitoring.then((_) async {
      final old = _subscription;
      _subscription = null;
      try {
        await old?.cancel();
      } catch (_) {
        // A broken platform must not break lifecycle handling.
      }
      if (!_acceptsEvents(generation) || !_monitorNetwork) {
        return;
      }
      try {
        _subscription = _networkEvents().listen(
          (event) {
            if (!_acceptsEvents(generation)) return;
            _setNativeKind(switch (event) {
              'wifi' => FeedNetworkKind.wifi,
              'mobile' => FeedNetworkKind.mobile,
              'offline' => FeedNetworkKind.offline,
              _ => FeedNetworkKind.other,
            });
          },
          onError: (Object error, StackTrace stack) {
            if (_acceptsEvents(generation)) {
              _setNativeKind(FeedNetworkKind.other);
            }
          },
          onDone: () {
            if (_acceptsEvents(generation)) {
              _setNativeKind(FeedNetworkKind.other);
            }
          },
        );
      } catch (_) {
        if (_acceptsEvents(generation)) {
          _setNativeKind(FeedNetworkKind.other);
        }
      }
    });
  }

  bool _acceptsEvents(int generation) =>
      !_disposed && _foreground && generation == _networkGeneration;

  void _setNativeKind(FeedNetworkKind value) {
    if (_disposed || _nativeKind == value) return;
    final before = kind;
    _nativeKind = value;
    if (before != kind) notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _initGeneration++;
    _initialization = null;
    _foreground = false;
    _binding?.removeObserver(this);
    _binding = null;
    _queueMonitoringChange();
    super.dispose();
  }
}

/// Standard EventChannel wire protocol, with activation failures delivered to
/// the stream instead of FlutterError.reportError (receiveBroadcastStream's
/// default). This makes a missing/older Android plugin a conservative fallback.
/// Only the global policy owns this channel in production.
Stream<Object?> _nativeNetworkEvents() {
  const channel = EventChannel('wnacg/feed_network');
  final messenger = ServicesBinding.instance.defaultBinaryMessenger;
  final control = MethodChannel(channel.name, channel.codec, messenger);
  late final StreamController<Object?> controller;
  Future<void>? activation;
  var cancelled = false;

  Future<void> activate() async {
    try {
      messenger.setMessageHandler(channel.name, (message) async {
        if (cancelled || controller.isClosed) return null;
        if (message == null) {
          unawaited(controller.close());
        } else {
          try {
            controller.add(channel.codec.decodeEnvelope(message));
          } catch (error, stack) {
            controller.addError(error, stack);
          }
        }
        return null;
      });
      await control.invokeMethod<void>('listen');
    } catch (error, stack) {
      if (!cancelled && !controller.isClosed) {
        controller.addError(error, stack);
        unawaited(controller.close());
      }
    }
  }

  controller = StreamController<Object?>(
    onListen: () {
      activation = activate();
    },
    onCancel: () async {
      cancelled = true;
      try {
        messenger.setMessageHandler(channel.name, null);
        await activation;
        await control.invokeMethod<void>('cancel');
      } catch (_) {
        // Missing plugins, cancelled activations and platform errors are safe.
      }
    },
  );
  return controller.stream;
}
