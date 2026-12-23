import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:wnacg/basic/methods.dart';

import 'discover_store.dart';

const String discoverEnabledPropertyKey = 'lab_discover_enabled_v1';

/// Opt-in state for Lab Discover feed capture (Settings > 实验室).
///
/// Defaults to `false` so normal feeds perform zero capture, sorting, or
/// storage awaits until the user explicitly opts in.
final ValueNotifier<bool> discoverEnabled = ValueNotifier<bool>(false);

DiscoverKvReader _readProperty = (key) => methods.loadProperty(k: key);
DiscoverKvWriter _writeProperty = (key, value) =>
    methods.saveProperty(k: key, v: value);
DiscoverFeedStore _feedStore = discoverStore;

bool _loaded = false;
Future<void>? _inFlightLoad;
Future<void>? _writeLock;
int _mutationGeneration = 0;
int _captureEpoch = 0;
int _resetEpoch = 0;

/// Monotonic epoch incremented whenever Discover capture is disabled or reset.
///
/// Feed hooks compare this value before and after an async page fetch so stale
/// responses from before a disable/re-enable cycle cannot be recorded.
int get discoverCaptureEpoch => _captureEpoch;

bool _parseDiscoverEnabled(String raw) => raw.trim().toLowerCase() == 'true';

/// Lazily loads the local Discover opt-in preference once and caches it in
/// memory. Never triggers any network request.
Future<void> loadDiscoverEnabled() {
  if (_loaded) {
    return Future<void>.value();
  }
  final existing = _inFlightLoad;
  if (existing != null) {
    return existing;
  }

  final loadGeneration = _mutationGeneration;
  final loadResetEpoch = _resetEpoch;
  final reader = _readProperty;
  final store = _feedStore;
  final pendingWrites = _writeLock;

  final completion = Completer<void>();
  final current = completion.future;
  _inFlightLoad = current;
  unawaited(() async {
    try {
      // A toggle may already be saving when startup/Lab asks for hydration.
      // Do not publish the old disk value while that newer choice is pending.
      if (pendingWrites != null) {
        await pendingWrites;
      }
      if (_resetEpoch != loadResetEpoch ||
          _mutationGeneration != loadGeneration ||
          _loaded) {
        return;
      }
      final raw = await reader(discoverEnabledPropertyKey);
      if (_resetEpoch != loadResetEpoch ||
          _mutationGeneration != loadGeneration) {
        return;
      }
      final enabled = _parseDiscoverEnabled(raw);
      _loaded = true;
      if (!enabled) {
        _captureEpoch++;
        store.clear();
      }
      if (discoverEnabled.value != enabled) {
        discoverEnabled.value = enabled;
      }
    } catch (_) {
      // Local storage failures degrade safely to opt-out and remain retryable.
    } finally {
      if (identical(_inFlightLoad, current)) {
        _inFlightLoad = null;
      }
      completion.complete();
    }
  }());

  return current;
}

/// Forces a fresh read of the local Discover opt-in preference from storage,
/// bypassing the in-memory `_loaded` cache (e.g. after restoring a backup).
Future<void> reloadDiscoverEnabled() async {
  final existing = _inFlightLoad;
  if (existing != null) {
    await existing;
  }
  _loaded = false;
  await loadDiscoverEnabled();
}

/// Persists the local Discover opt-in preference and updates [discoverEnabled].
///
/// Returns `true` when persisted successfully, `false` on storage failure.
/// Disabling clears only the in-memory feed capture ([discoverStore]), leaving
/// persisted user rules and all other local data untouched.
Future<bool> setDiscoverEnabled(bool value) {
  final mutationResetEpoch = _resetEpoch;
  _mutationGeneration++;
  final writer = _writeProperty;
  final store = _feedStore;

  return _runWriteSerialized(() async {
    if (_resetEpoch != mutationResetEpoch) {
      return false;
    }
    try {
      await writer(discoverEnabledPropertyKey, value ? 'true' : 'false');
    } catch (_) {
      return false;
    }
    if (_resetEpoch != mutationResetEpoch) {
      return false;
    }
    _loaded = true;
    if (!value) {
      _captureEpoch++;
      store.clear();
    }
    if (discoverEnabled.value != value) {
      discoverEnabled.value = value;
    }
    return true;
  });
}

Future<T> _runWriteSerialized<T>(Future<T> Function() action) async {
  final previous = _writeLock;
  final current = Completer<void>();
  final currentFuture = current.future;
  _writeLock = currentFuture;
  try {
    if (previous != null) {
      await previous;
    }
    return await action();
  } finally {
    if (identical(_writeLock, currentFuture)) {
      _writeLock = null;
    }
    current.complete();
  }
}

/// Configures fake KV / store dependencies for isolated offline unit tests.
@visibleForTesting
void configureDiscoverAccessForTest({
  DiscoverKvReader? readProperty,
  DiscoverKvWriter? writeProperty,
  DiscoverFeedStore? store,
  bool initialEnabled = false,
  bool markLoaded = false,
}) {
  _resetEpoch++;
  _mutationGeneration++;
  _captureEpoch++;
  _loaded = markLoaded;
  _inFlightLoad = null;
  _writeLock = null;
  _readProperty = readProperty ?? ((key) => methods.loadProperty(k: key));
  _writeProperty =
      writeProperty ?? ((key, value) => methods.saveProperty(k: key, v: value));
  _feedStore = store ?? discoverStore;
  discoverEnabled.value = initialEnabled;
}

/// Restores default Discover access state and dependencies after tests.
@visibleForTesting
void resetDiscoverAccessForTest() {
  configureDiscoverAccessForTest();
}
