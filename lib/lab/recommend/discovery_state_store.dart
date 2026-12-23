// Minimal persistent local cache for discovery seen and dismissed work IDs.
//
// Boundary:
// - Stored under its own SQLite `properties` KV key (`lab_discovery_state_v1`),
//   completely isolated from `lab_tag_recommend_v1` and `lab_shelf_markers_v1`.
// - Stores only positive integer work IDs in bounded FIFO order. Zero titles,
//   zero URLs, zero tags, zero account data, and zero network access.
// - Corrupt or unsupported payloads are preserved and never silently
//   overwritten.

import 'dart:convert';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:wnacg/basic/serial_async_queue.dart';
import 'package:wnacg/backend/account.dart' as account;

import 'recommend_store.dart';

/// Isolated `properties` KV key for persistent discovery seen/dismissed IDs.
const String labDiscoveryStatePropertyKey = 'lab_discovery_state_v1';

/// Isolated `properties` KV key for persisting the user's Wide vs Manual
/// discovery mode choice across sessions without altering
/// `lab_discovery_state_v1` or `lab_tag_recommend_v1`.
const String labDiscoveryWideModePropertyKey = 'lab_discovery_wide_mode_v1';

/// Derives the per-account `properties` KV key for [DiscoveryStateStore].
String discoveryStateStorageKeyForScope(String? verifiedAccountScope) {
  final scopeId = recommendAccountScopeId(verifiedAccountScope);
  if (scopeId == recommendGuestAccountScope) {
    return labDiscoveryStatePropertyKey;
  }
  return '${labDiscoveryStatePropertyKey}_$scopeId';
}

/// Derives the per-account `properties` KV key for [DiscoveryModePreferenceStore].
String discoveryWideModeStorageKeyForScope(String? verifiedAccountScope) {
  final scopeId = recommendAccountScopeId(verifiedAccountScope);
  if (scopeId == recommendGuestAccountScope) {
    return labDiscoveryWideModePropertyKey;
  }
  return '${labDiscoveryWideModePropertyKey}_$scopeId';
}

const int _discoveryStateSchemaVersion = 1;

/// Maximum number of previously seen candidate IDs retained locally.
const int maxDiscoverySeenIds = 1000;

/// Maximum number of user-dismissed candidate IDs retained locally.
const int maxDiscoveryDismissedIds = 500;

/// Immutable snapshot of persistent cross-session discovery candidate state.
class DiscoveryPersistentState {
  final List<int> seenOrder;
  final List<int> dismissedOrder;
  late final Set<int> seenIds = Set<int>.unmodifiable(seenOrder);
  late final Set<int> dismissedIds = Set<int>.unmodifiable(dismissedOrder);

  DiscoveryPersistentState({
    List<int> seenOrder = const <int>[],
    List<int> dismissedOrder = const <int>[],
  }) : seenOrder = List<int>.unmodifiable(_sanitizeBounded(seenOrder, maxDiscoverySeenIds)),
       dismissedOrder = List<int>.unmodifiable(
         _sanitizeBounded(dismissedOrder, maxDiscoveryDismissedIds),
       );

  static final DiscoveryPersistentState empty = DiscoveryPersistentState();

  bool get isEmpty => seenOrder.isEmpty && dismissedOrder.isEmpty;

  Map<String, Object?> toJson() => <String, Object?>{
    'v': _discoveryStateSchemaVersion,
    'seen': seenOrder,
    'dismissed': dismissedOrder,
  };

  /// Returns a new snapshot with [ids] appended to the seen list (deduped, bounded).
  DiscoveryPersistentState withSeen(Iterable<int> ids) {
    final next = _appendBounded(seenOrder, ids, maxDiscoverySeenIds);
    if (_sameList(next, seenOrder)) {
      return this;
    }
    return DiscoveryPersistentState(
      seenOrder: next,
      dismissedOrder: dismissedOrder,
    );
  }

  /// Returns a new snapshot with [ids] appended to the dismissed list (deduped, bounded).
  DiscoveryPersistentState withDismissed(Iterable<int> ids) {
    final next = _appendBounded(dismissedOrder, ids, maxDiscoveryDismissedIds);
    if (_sameList(next, dismissedOrder)) {
      return this;
    }
    return DiscoveryPersistentState(
      seenOrder: seenOrder,
      dismissedOrder: next,
    );
  }

  /// Returns a new snapshot with [ids] removed from the dismissed list.
  DiscoveryPersistentState withoutDismissed(Iterable<int> ids) {
    final remove = <int>{for (final id in ids) if (id > 0) id};
    if (remove.isEmpty) {
      return this;
    }
    final next = <int>[
      for (final id in dismissedOrder)
        if (!remove.contains(id)) id,
    ];
    if (next.length == dismissedOrder.length) {
      return this;
    }
    return DiscoveryPersistentState(
      seenOrder: seenOrder,
      dismissedOrder: next,
    );
  }
}

/// Serialized KV store for [DiscoveryPersistentState].
class DiscoveryStateStore {
  final RecommendKvStore _kv;
  final String? Function() _scopeProvider;
  final SerialAsyncQueue _mutationQueue = SerialAsyncQueue();
  String? _cachedStorageKey;
  DiscoveryPersistentState _cached = DiscoveryPersistentState.empty;
  bool _corruptDetected = false;

  DiscoveryStateStore({
    RecommendKvStore? kv,
    String? Function()? scopeProvider,
  }) : _kv = kv ?? const StorageRecommendKvStore(),
       _scopeProvider = scopeProvider ?? account.activeAccountScope;

  /// Active account-scoped `properties` KV key.
  String get currentStorageKey =>
      discoveryStateStorageKeyForScope(_scopeProvider());

  /// True when the last load encountered a corrupt or unsupported payload.
  bool get hasCorruption => _corruptDetected;

  /// Latest in-memory snapshot.
  DiscoveryPersistentState get current => _cached;

  Future<DiscoveryPersistentState> load() => _mutationQueue.run(_loadUnlocked);

  Future<DiscoveryPersistentState> recordSeen(Iterable<int> ids) {
    return _mutationQueue.run(() async {
      final current = await _loadUnlocked();
      if (_corruptDetected) {
        return current;
      }
      final next = current.withSeen(ids);
      if (identical(next, current)) {
        return current;
      }
      await _saveUnlocked(next);
      return next;
    });
  }

  Future<DiscoveryPersistentState> dismiss(Iterable<int> ids) {
    return _mutationQueue.run(() async {
      final current = await _loadUnlocked();
      if (_corruptDetected) {
        return current;
      }
      final next = current.withDismissed(ids);
      if (identical(next, current)) {
        return current;
      }
      await _saveUnlocked(next);
      return next;
    });
  }

  Future<DiscoveryPersistentState> undismiss(Iterable<int> ids) {
    return _mutationQueue.run(() async {
      final current = await _loadUnlocked();
      if (_corruptDetected) {
        return current;
      }
      final next = current.withoutDismissed(ids);
      if (identical(next, current)) {
        return current;
      }
      await _saveUnlocked(next);
      return next;
    });
  }

  Future<DiscoveryPersistentState> _loadUnlocked() async {
    final storageKey = currentStorageKey;
    if (_cachedStorageKey != storageKey) {
      _cachedStorageKey = storageKey;
      _cached = DiscoveryPersistentState.empty;
      _corruptDetected = false;
    }
    final raw = await _kv.read(storageKey);
    if (raw.trim().isEmpty) {
      _corruptDetected = false;
      _cached = DiscoveryPersistentState.empty;
      return _cached;
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map || decoded['v'] != _discoveryStateSchemaVersion) {
        _corruptDetected = true;
        return _cached;
      }
      final seenRaw = decoded['seen'];
      final dismissedRaw = decoded['dismissed'];
      if (seenRaw is! List || dismissedRaw is! List) {
        _corruptDetected = true;
        return _cached;
      }
      final seen = <int>[];
      for (final item in seenRaw) {
        if (item is! int || item <= 0) {
          _corruptDetected = true;
          return _cached;
        }
        seen.add(item);
      }
      final dismissed = <int>[];
      for (final item in dismissedRaw) {
        if (item is! int || item <= 0) {
          _corruptDetected = true;
          return _cached;
        }
        dismissed.add(item);
      }
      _corruptDetected = false;
      _cached = DiscoveryPersistentState(
        seenOrder: seen,
        dismissedOrder: dismissed,
      );
      return _cached;
    } catch (_) {
      _corruptDetected = true;
      return _cached;
    }
  }

  Future<void> _saveUnlocked(DiscoveryPersistentState next) async {
    final storageKey = currentStorageKey;
    final encoded = jsonEncode(next.toJson());
    await _kv.write(storageKey, encoded);
    _cachedStorageKey = storageKey;
    _cached = next;
  }
}

List<int> _sanitizeBounded(Iterable<int> ids, int cap) {
  final deduped = <int>[];
  final seen = <int>{};
  for (final id in ids) {
    if (id <= 0) {
      continue;
    }
    if (seen.remove(id)) {
      deduped.remove(id);
    }
    seen.add(id);
    deduped.add(id);
  }
  if (deduped.length <= cap) {
    return deduped;
  }
  return deduped.sublist(deduped.length - cap);
}

List<int> _appendBounded(List<int> existing, Iterable<int> incoming, int cap) {
  final merged = <int>[...existing, ...incoming];
  return _sanitizeBounded(merged, cap);
}

bool _sameList(List<int> a, List<int> b) {
  if (a.length != b.length) {
    return false;
  }
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) {
      return false;
    }
  }
  return true;
}

/// Serialized KV preference store for Wide vs Manual mode in
/// `RecommendDiscoveryScreen`.
///
/// Stored values:
/// - `''` (absent): no explicit user override (`null`), default to Wide mode
///   when an active Recommend preference profile exists.
/// - `'wide'` (or `'true'`): user selected Wide mode (`true`).
/// - `'manual'` (or `'false'`): user selected Manual mode (`false`).
class DiscoveryModePreferenceStore {
  final RecommendKvStore _kv;
  final String? Function() _scopeProvider;
  final SerialAsyncQueue _mutationQueue = SerialAsyncQueue();
  String? _cachedStorageKey;
  bool _loaded = false;
  bool? _cachedWideMode;

  DiscoveryModePreferenceStore({
    RecommendKvStore? kv,
    String? Function()? scopeProvider,
  }) : _kv = kv ?? const StorageRecommendKvStore(),
       _scopeProvider = scopeProvider ?? account.activeAccountScope;

  String get currentStorageKey =>
      discoveryWideModeStorageKeyForScope(_scopeProvider());

  bool get isLoaded => _loaded && _cachedStorageKey == currentStorageKey;
  bool? get cachedWideMode =>
      _cachedStorageKey == currentStorageKey ? _cachedWideMode : null;

  static bool? parseValue(String raw) {
    switch (raw.trim().toLowerCase()) {
      case 'wide':
      case 'true':
        return true;
      case 'manual':
      case 'false':
        return false;
      default:
        return null;
    }
  }

  Future<bool?> load({bool forceReload = false}) {
    final key = currentStorageKey;
    if (_loaded && !forceReload && _cachedStorageKey == key) {
      return Future<bool?>.value(_cachedWideMode);
    }
    return _mutationQueue.run(() async {
      final storageKey = currentStorageKey;
      if (_loaded && !forceReload && _cachedStorageKey == storageKey) {
        return _cachedWideMode;
      }
      if (_cachedStorageKey != storageKey) {
        _cachedStorageKey = storageKey;
        _cachedWideMode = null;
        _loaded = false;
      }
      try {
        final raw = await _kv.read(storageKey);
        _cachedWideMode = parseValue(raw);
        _loaded = true;
      } catch (_) {
        // Missing/uninitialized local KV degrades safely to default.
      }
      return _cachedWideMode;
    });
  }

  Future<bool> save(bool wide) {
    return _mutationQueue.run(() async {
      final storageKey = currentStorageKey;
      try {
        await _kv.write(storageKey, wide ? 'wide' : 'manual');
        _cachedStorageKey = storageKey;
        _cachedWideMode = wide;
        _loaded = true;
        return true;
      } catch (_) {
        return false;
      }
    });
  }
}

DiscoveryModePreferenceStore discoveryModePreferenceStore =
    DiscoveryModePreferenceStore();

@visibleForTesting
void configureDiscoveryModePreferenceForTest({
  RecommendKvStore? kv,
  String? Function()? scopeProvider,
}) {
  discoveryModePreferenceStore = DiscoveryModePreferenceStore(
    kv: kv,
    scopeProvider: scopeProvider,
  );
}

@visibleForTesting
void resetDiscoveryModePreferenceForTest() {
  discoveryModePreferenceStore = DiscoveryModePreferenceStore();
}
