import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:wnacg/basic/methods.dart';

import 'discover_store.dart';

Future<String> _defaultReadProperty(String key) => methods.loadProperty(k: key);

Future<void> _defaultWriteProperty(String key, String value) =>
    methods.saveProperty(k: key, v: value);

/// Shared lazy-loaded KV boolean toggle state machine for Discover opt-in flags.
///
/// Handles single-flight loading, forced reloads, serialized writes, load-vs-
/// write race guards, retryable storage errors, and isolated test resets.
class DiscoverKvToggle {
  final String propertyKey;
  final ValueNotifier<bool> notifier;
  final void Function()? _onDisabled;

  DiscoverKvReader _readProperty;
  DiscoverKvWriter _writeProperty;

  bool _loaded = false;
  Future<void>? _inFlightLoad;
  Future<void>? _writeLock;
  int _mutationGeneration = 0;
  int _resetEpoch = 0;

  DiscoverKvToggle({
    required this.propertyKey,
    required this.notifier,
    void Function()? onDisabled,
    DiscoverKvReader? readProperty,
    DiscoverKvWriter? writeProperty,
  }) : _onDisabled = onDisabled,
       _readProperty = readProperty ?? _defaultReadProperty,
       _writeProperty = writeProperty ?? _defaultWriteProperty;

  static bool _parseBool(String raw) => raw.trim().toLowerCase() == 'true';

  /// Lazily loads the persisted boolean once and caches it in memory.
  /// Never triggers any network request.
  Future<void> load() {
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
        final raw = await reader(propertyKey);
        if (_resetEpoch != loadResetEpoch ||
            _mutationGeneration != loadGeneration) {
          return;
        }
        final enabled = _parseBool(raw);
        _loaded = true;
        if (!enabled) {
          _onDisabled?.call();
        }
        if (notifier.value != enabled) {
          notifier.value = enabled;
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

  /// Forces a fresh read from storage, bypassing the in-memory `_loaded` cache.
  Future<void> reload() async {
    final existing = _inFlightLoad;
    if (existing != null) {
      await existing;
    }
    _loaded = false;
    await load();
  }

  /// Persists [value] in serialized order and updates [notifier] on success.
  /// Returns `true` when persisted successfully, `false` on storage failure or
  /// if aborted by a concurrent test reset.
  Future<bool> setEnabled(bool value) {
    final mutationResetEpoch = _resetEpoch;
    _mutationGeneration++;
    final writer = _writeProperty;

    return _runWriteSerialized(() async {
      if (_resetEpoch != mutationResetEpoch) {
        return false;
      }
      try {
        await writer(propertyKey, value ? 'true' : 'false');
      } catch (_) {
        return false;
      }
      if (_resetEpoch != mutationResetEpoch) {
        return false;
      }
      _loaded = true;
      if (!value) {
        _onDisabled?.call();
      }
      if (notifier.value != value) {
        notifier.value = value;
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

  /// Configures fake KV dependencies and resets internal state for tests.
  @visibleForTesting
  void configureForTest({
    DiscoverKvReader? readProperty,
    DiscoverKvWriter? writeProperty,
    bool initialValue = false,
    bool markLoaded = false,
  }) {
    _resetEpoch++;
    _mutationGeneration++;
    _loaded = markLoaded;
    _inFlightLoad = null;
    _writeLock = null;
    _readProperty = readProperty ?? _defaultReadProperty;
    _writeProperty = writeProperty ?? _defaultWriteProperty;
    notifier.value = initialValue;
  }
}
