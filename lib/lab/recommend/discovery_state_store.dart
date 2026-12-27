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

import 'package:flutter/foundation.dart' show ValueNotifier, visibleForTesting;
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
  final Map<int, int> dismissedAt;
  final Map<int, int> undismissedAt;
  late final Set<int> seenIds = Set<int>.unmodifiable(seenOrder);
  late final Set<int> dismissedIds = Set<int>.unmodifiable(dismissedOrder);

  DiscoveryPersistentState({
    List<int> seenOrder = const <int>[],
    List<int> dismissedOrder = const <int>[],
    Map<int, int> dismissedAt = const <int, int>{},
    Map<int, int> undismissedAt = const <int, int>{},
  }) : seenOrder = List<int>.unmodifiable(
         _sanitizeBounded(seenOrder, maxDiscoverySeenIds),
       ),
       dismissedOrder = List<int>.unmodifiable(
         _sanitizeBounded(dismissedOrder, maxDiscoveryDismissedIds),
       ),
       dismissedAt = Map<int, int>.unmodifiable(
         _sanitizeStampMap(dismissedAt, maxDiscoveryDismissedIds),
       ),
       undismissedAt = Map<int, int>.unmodifiable(
         _sanitizeStampMap(undismissedAt, maxDiscoveryDismissedIds),
       );

  DiscoveryPersistentState._sanitized({
    required this.seenOrder,
    required this.dismissedOrder,
    required this.dismissedAt,
    required this.undismissedAt,
  });

  static final DiscoveryPersistentState empty = DiscoveryPersistentState();

  bool get isEmpty =>
      seenOrder.isEmpty &&
      dismissedOrder.isEmpty &&
      dismissedAt.isEmpty &&
      undismissedAt.isEmpty;

  Map<String, Object?> toJson() => <String, Object?>{
    'v': _discoveryStateSchemaVersion,
    'seen': seenOrder,
    'dismissed': dismissedOrder,
    if (dismissedAt.isNotEmpty)
      'dismissedAt': <String, int>{
        for (final entry in dismissedAt.entries) '${entry.key}': entry.value,
      },
    if (undismissedAt.isNotEmpty)
      'undismissed': <String, int>{
        for (final entry in undismissedAt.entries) '${entry.key}': entry.value,
      },
  };

  /// Returns a new snapshot with [ids] appended to the seen list (deduped, bounded).
  DiscoveryPersistentState withSeen(Iterable<int> ids) {
    final next = _appendBounded(seenOrder, ids, maxDiscoverySeenIds);
    if (_sameList(next, seenOrder)) {
      return this;
    }
    return DiscoveryPersistentState._sanitized(
      seenOrder: List<int>.unmodifiable(next),
      dismissedOrder: dismissedOrder,
      dismissedAt: dismissedAt,
      undismissedAt: undismissedAt,
    );
  }

  /// Returns a new snapshot with [ids] appended to the dismissed list (deduped, bounded).
  DiscoveryPersistentState withDismissed(Iterable<int> ids, {int? atMs}) {
    final validIds = <int>[
      for (final id in ids)
        if (id > 0) id,
    ];
    if (validIds.isEmpty) {
      return this;
    }
    final next = _appendBounded(
      dismissedOrder,
      validIds,
      maxDiscoveryDismissedIds,
    );
    final stamp = atMs ?? DateTime.now().millisecondsSinceEpoch;
    final nextDismissedAt = <int, int>{...dismissedAt};
    final nextUndismissedAt = <int, int>{...undismissedAt};
    var stampChanged = false;
    for (final id in validIds) {
      if (nextUndismissedAt.remove(id) != null) {
        stampChanged = true;
      }
      if (stamp > 0 && nextDismissedAt[id] != stamp) {
        nextDismissedAt[id] = stamp;
        stampChanged = true;
      }
    }
    final nextDismissedSet = next.toSet();
    nextDismissedAt.removeWhere((id, _) => !nextDismissedSet.contains(id));
    if (_sameList(next, dismissedOrder) && !stampChanged) {
      return this;
    }
    return DiscoveryPersistentState._sanitized(
      seenOrder: seenOrder,
      dismissedOrder: List<int>.unmodifiable(next),
      dismissedAt: Map<int, int>.unmodifiable(
        _sanitizeStampMap(nextDismissedAt, maxDiscoveryDismissedIds),
      ),
      undismissedAt: Map<int, int>.unmodifiable(
        _sanitizeStampMap(nextUndismissedAt, maxDiscoveryDismissedIds),
      ),
    );
  }

  /// Returns a new snapshot with [ids] removed from the dismissed list.
  DiscoveryPersistentState withoutDismissed(Iterable<int> ids, {int? atMs}) {
    final remove = <int>{
      for (final id in ids)
        if (id > 0) id,
    };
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
    final stamp = atMs ?? DateTime.now().millisecondsSinceEpoch;
    final nextDismissedAt = <int, int>{...dismissedAt};
    final nextUndismissedAt = <int, int>{...undismissedAt};
    for (final id in remove) {
      nextDismissedAt.remove(id);
      if (stamp > 0) {
        nextUndismissedAt[id] = stamp;
      }
    }
    return DiscoveryPersistentState._sanitized(
      seenOrder: seenOrder,
      dismissedOrder: List<int>.unmodifiable(next),
      dismissedAt: Map<int, int>.unmodifiable(
        _sanitizeStampMap(nextDismissedAt, maxDiscoveryDismissedIds),
      ),
      undismissedAt: Map<int, int>.unmodifiable(
        _sanitizeStampMap(nextUndismissedAt, maxDiscoveryDismissedIds),
      ),
    );
  }

  /// Returns a new snapshot with all dismissed IDs cleared while preserving
  /// [seenOrder].
  DiscoveryPersistentState withoutAllDismissed({int? atMs}) =>
      withoutDismissed(dismissedOrder, atMs: atMs);
}

/// Serialized KV store for [DiscoveryPersistentState].
class DiscoveryStateStore {
  /// Monotonically increasing change counter incremented whenever a work ID is
  /// dismissed or undismissed so mounted browse surfaces can re-filter locally.
  static final ValueNotifier<int> changes = ValueNotifier<int>(0);

  final RecommendKvStore _kv;
  final String? Function() _scopeProvider;
  final int Function() _nowMs;
  final SerialAsyncQueue _mutationQueue = SerialAsyncQueue();
  String? _cachedStorageKey;
  String? _cachedRaw;
  DiscoveryPersistentState _cached = DiscoveryPersistentState.empty;
  bool _corruptDetected = false;

  DiscoveryStateStore({
    RecommendKvStore? kv,
    String? Function()? scopeProvider,
    int Function()? nowMs,
  }) : _kv = kv ?? const StorageRecommendKvStore(),
       _scopeProvider = scopeProvider ?? account.activeAccountScope,
       _nowMs = nowMs ?? _defaultDiscoveryNowMs;

  /// Active account-scoped `properties` KV key.
  String get currentStorageKey =>
      discoveryStateStorageKeyForScope(_scopeProvider());

  /// True when the last load encountered a corrupt or unsupported payload.
  bool get hasCorruption => _corruptDetected;

  /// Latest in-memory snapshot.
  DiscoveryPersistentState get current => _cached;

  Future<DiscoveryPersistentState> load() => _mutationQueue.run(_loadUnlocked);

  /// Clears in-memory cached state and reloads the latest persisted snapshot
  /// from storage after external writes (such as cloud sync or local backup
  /// restore). Never triggers network requests.
  Future<DiscoveryPersistentState> reloadAfterExternalStorageWrite() {
    return _mutationQueue.run(() async {
      final previousDismissed = _cached.dismissedOrder;
      _cachedStorageKey = null;
      _cachedRaw = null;
      _cached = DiscoveryPersistentState.empty;
      _corruptDetected = false;
      final reloaded = await _loadUnlocked();
      if (!_sameList(previousDismissed, reloaded.dismissedOrder)) {
        changes.value++;
      }
      return reloaded;
    });
  }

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
      final next = current.withDismissed(ids, atMs: _nowMs());
      if (identical(next, current)) {
        return current;
      }
      await _saveUnlocked(next);
      if (!_sameList(current.dismissedOrder, next.dismissedOrder)) {
        changes.value++;
      }
      return next;
    });
  }

  Future<DiscoveryPersistentState> undismiss(Iterable<int> ids) {
    return _mutationQueue.run(() async {
      final current = await _loadUnlocked();
      if (_corruptDetected) {
        return current;
      }
      final next = current.withoutDismissed(ids, atMs: _nowMs());
      if (identical(next, current)) {
        return current;
      }
      await _saveUnlocked(next);
      changes.value++;
      return next;
    });
  }

  /// Empties `dismissedOrder`, saves `lab_discovery_state_v1`, and increments
  /// [changes] unless the stored payload is corrupt or already empty.
  Future<DiscoveryPersistentState> clearDismissed() {
    return _mutationQueue.run(() async {
      final current = await _loadUnlocked();
      if (_corruptDetected) {
        return current;
      }
      final next = current.withoutAllDismissed(atMs: _nowMs());
      if (identical(next, current)) {
        return current;
      }
      await _saveUnlocked(next);
      changes.value++;
      return next;
    });
  }

  Future<DiscoveryPersistentState> _loadUnlocked() async {
    final storageKey = currentStorageKey;
    if (_cachedStorageKey != storageKey) {
      _cachedStorageKey = storageKey;
      _cachedRaw = null;
      _cached = DiscoveryPersistentState.empty;
      _corruptDetected = false;
    }
    final raw = await _kv.read(storageKey);
    if (_cachedRaw != null && _cachedRaw == raw) {
      return _cached;
    }
    if (raw.trim().isEmpty) {
      _corruptDetected = false;
      _cachedRaw = raw;
      _cached = DiscoveryPersistentState.empty;
      return _cached;
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map || decoded['v'] != _discoveryStateSchemaVersion) {
        _corruptDetected = true;
        _cachedRaw = raw;
        return _cached;
      }
      final seenRaw = decoded['seen'];
      final dismissedRaw = decoded['dismissed'];
      if (seenRaw is! List || dismissedRaw is! List) {
        _corruptDetected = true;
        _cachedRaw = raw;
        return _cached;
      }
      final seen = <int>[];
      for (final item in seenRaw) {
        if (item is! int || item <= 0) {
          _corruptDetected = true;
          _cachedRaw = raw;
          return _cached;
        }
        seen.add(item);
      }
      final dismissed = <int>[];
      for (final item in dismissedRaw) {
        if (item is! int || item <= 0) {
          _corruptDetected = true;
          _cachedRaw = raw;
          return _cached;
        }
        dismissed.add(item);
      }
      final dismissedAt = _parseStampMap(decoded['dismissedAt']);
      final undismissedAt = _parseStampMap(decoded['undismissed']);
      _corruptDetected = false;
      _cachedRaw = raw;
      _cached = DiscoveryPersistentState(
        seenOrder: seen,
        dismissedOrder: dismissed,
        dismissedAt: dismissedAt,
        undismissedAt: undismissedAt,
      );
      return _cached;
    } catch (_) {
      _corruptDetected = true;
      _cachedRaw = raw;
      return _cached;
    }
  }

  Future<void> _saveUnlocked(DiscoveryPersistentState next) async {
    final storageKey = currentStorageKey;
    final encoded = jsonEncode(next.toJson());
    await _kv.write(storageKey, encoded);
    _cachedStorageKey = storageKey;
    _cachedRaw = encoded;
    _cached = next;
    _corruptDetected = false;
  }
}

int _defaultDiscoveryNowMs() => DateTime.now().millisecondsSinceEpoch;

Map<int, int> _parseStampMap(Object? raw) {
  if (raw is! Map) {
    return const <int, int>{};
  }
  final out = <int, int>{};
  for (final entry in raw.entries) {
    final id = int.tryParse(entry.key.toString());
    final at = entry.value is int ? entry.value as int : null;
    if (id != null && id > 0 && at != null && at > 0) {
      out[id] = at;
    }
  }
  return out;
}

Map<int, int> _sanitizeStampMap(Map<int, int> raw, int cap) {
  if (cap <= 0 || raw.isEmpty) {
    return const <int, int>{};
  }
  final entries = <MapEntry<int, int>>[
    for (final entry in raw.entries)
      if (entry.key > 0 && entry.value > 0) entry,
  ];
  if (entries.length <= cap) {
    return <int, int>{for (final entry in entries) entry.key: entry.value};
  }
  entries.sort((a, b) {
    final cmp = b.value.compareTo(a.value);
    if (cmp != 0) {
      return cmp;
    }
    return a.key.compareTo(b.key);
  });
  return <int, int>{
    for (final entry in entries.take(cap)) entry.key: entry.value,
  };
}

List<int> _sanitizeBounded(Iterable<int> ids, int cap) {
  if (cap <= 0) {
    return <int>[];
  }
  final ordered = <int>{};
  for (final id in ids) {
    if (id <= 0) {
      continue;
    }
    ordered.remove(id);
    ordered.add(id);
  }
  if (ordered.length <= cap) {
    return ordered.toList(growable: false);
  }
  return ordered.skip(ordered.length - cap).toList(growable: false);
}

List<int> _appendBounded(List<int> existing, Iterable<int> incoming, int cap) {
  return _sanitizeBounded(existing.followedBy(incoming), cap);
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
