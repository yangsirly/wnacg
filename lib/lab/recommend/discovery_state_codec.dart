// Pure-Dart codec, validator, and LWW merge helper for `lab_discovery_state_v1`.
//
// Shared by `DiscoveryStateStore`, `LocalBackupEngine`, and Cloud Sync buckets
// so validation, serialization, and timestamped LWW resolution stay identical
// across local persistence, backup export/restore, and cloud sync (including
// inside background isolates).

/// Schema version for `lab_discovery_state_v1`.
const int discoveryStateSchemaVersion = 1;

/// Maximum number of previously seen candidate IDs retained locally.
const int maxDiscoverySeenIds = 1000;

/// Maximum number of user-dismissed candidate IDs retained locally.
const int maxDiscoveryDismissedIds = 500;

/// Default retention window (90 days) for `undismissed` tombstones.
const int defaultDiscoveryTombstoneRetentionMs = 90 * 24 * 60 * 60 * 1000;

const Set<String> _allowedDiscoveryStateKeys = <String>{
  'v',
  'seen',
  'dismissed',
  'dismissedAt',
  'undismissed',
};

/// Validates a decoded `lab_discovery_state_v1` JSON map.
///
/// Accepts both legacy three-key payloads (`v`, `seen`, `dismissed`) and
/// stamped five-key payloads (`v`, `seen`, `dismissed`, `dismissedAt`,
/// `undismissed`).
bool isValidDiscoveryStateMap(
  Map decoded, {
  int maxSeen = maxDiscoverySeenIds,
  int maxDismissed = maxDiscoveryDismissedIds,
  int maxUndismissedTombstones = maxDiscoveryDismissedIds,
}) {
  if (decoded['v'] != discoveryStateSchemaVersion) {
    return false;
  }
  for (final key in decoded.keys) {
    if (key is! String || !_allowedDiscoveryStateKeys.contains(key)) {
      return false;
    }
  }
  final seen = decoded['seen'];
  final dismissed = decoded['dismissed'];
  if (seen is! List ||
      dismissed is! List ||
      seen.length > maxSeen ||
      dismissed.length > maxDismissed) {
    return false;
  }
  if (!seen.every((item) => item is int && item > 0) ||
      !dismissed.every((item) => item is int && item > 0)) {
    return false;
  }
  if (decoded.containsKey('dismissedAt') &&
      !_isValidDiscoveryStampMap(decoded['dismissedAt'], maxDismissed)) {
    return false;
  }
  if (decoded.containsKey('undismissed') &&
      !_isValidDiscoveryStampMap(
        decoded['undismissed'],
        maxUndismissedTombstones,
      )) {
    return false;
  }
  return true;
}

bool _isValidDiscoveryStampMap(Object? raw, int maxEntries) {
  if (raw is! Map || raw.length > maxEntries) {
    return false;
  }
  for (final entry in raw.entries) {
    final key = entry.key;
    final value = entry.value;
    if (key is! String || value is! int || value <= 0) {
      return false;
    }
    final parsedId = int.tryParse(key);
    if (parsedId == null || parsedId <= 0 || '$parsedId' != key) {
      return false;
    }
  }
  return true;
}

/// Parses a JSON stamp map (`Map<String, int>`) into `Map<int, int>`, skipping
/// malformed or non-positive entries.
Map<int, int> parseDiscoveryStampIntMap(Object? raw) {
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

/// Sanitizes and caps a positive-int-keyed timestamp map, keeping the newest
/// timestamps (tie-breaking by smallest ID).
Map<int, int> sanitizeDiscoveryStampIntMap(Map<int, int> raw, int cap) {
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

/// Normalizes a JSON stamp map to canonical `Map<String, int>` with positive
/// integer ID keys and positive timestamps.
Map<String, int> cleanDiscoveryStampMap(Object? raw) {
  if (raw is! Map) {
    return <String, int>{};
  }
  final out = <String, int>{};
  for (final entry in raw.entries) {
    final id = int.tryParse(entry.key.toString());
    final at = _asInt(entry.value);
    if (id != null && id > 0 && at > 0) {
      out['$id'] = at;
    }
  }
  return out;
}

/// Merges two `lab_discovery_state_v1` JSON maps using timestamp-based LWW
/// resolution for `dismissedAt` and `undismissed`, bounded tail union for
/// `seen` and `dismissed`, and retention/count pruning for `undismissed`.
///
/// Backward-compatible with legacy three-key payloads that omit `dismissedAt`
/// and `undismissed` (missing timestamps default to `0`, so newer `undismissed`
/// timestamps win over legacy dismissed entries).
Map<String, Object?> mergeDiscoveryStateMaps(
  Object? localRaw,
  Object? remoteRaw, {
  int maxSeen = maxDiscoverySeenIds,
  int maxDismissed = maxDiscoveryDismissedIds,
  int maxUndismissedTombstones = maxDiscoveryDismissedIds,
  int tombstoneRetentionMs = defaultDiscoveryTombstoneRetentionMs,
}) {
  final local = localRaw is Map ? localRaw : const <String, Object?>{};
  final remote = remoteRaw is Map ? remoteRaw : const <String, Object?>{};
  final dismissedAt = _mergeStampMaps(
    cleanDiscoveryStampMap(local['dismissedAt']),
    cleanDiscoveryStampMap(remote['dismissedAt']),
  );
  final undismissed = _mergeStampMaps(
    cleanDiscoveryStampMap(local['undismissed']),
    cleanDiscoveryStampMap(remote['undismissed']),
  );
  final rawDismissed = _unionTailIds(
    local['dismissed'],
    remote['dismissed'],
    maxDismissed + maxUndismissedTombstones,
  );
  final dismissed = <int>[];
  for (final id in rawDismissed) {
    final key = '$id';
    final dAt = dismissedAt[key] ?? 0;
    final uAt = undismissed[key] ?? 0;
    if (uAt > 0 && uAt >= dAt) {
      dismissedAt.remove(key);
      continue;
    }
    if (dAt > uAt) {
      undismissed.remove(key);
    }
    dismissed.add(id);
  }
  final boundedDismissed = dismissed.length <= maxDismissed
      ? dismissed
      : dismissed.sublist(dismissed.length - maxDismissed);
  final dismissedKeys = <String>{for (final id in boundedDismissed) '$id'};
  dismissedAt.removeWhere((key, _) => !dismissedKeys.contains(key));
  final maxAt = <int>[
    0,
    ...dismissedAt.values,
    ...undismissed.values,
  ].reduce((a, b) => a > b ? a : b);
  _pruneStampMap(
    undismissed,
    maxCount: maxUndismissedTombstones,
    referenceNowMs: maxAt,
    retentionMs: tombstoneRetentionMs,
  );
  return <String, Object?>{
    'v': discoveryStateSchemaVersion,
    'seen': _unionTailIds(local['seen'], remote['seen'], maxSeen),
    'dismissed': boundedDismissed,
    if (dismissedAt.isNotEmpty) 'dismissedAt': dismissedAt,
    if (undismissed.isNotEmpty) 'undismissed': undismissed,
  };
}

Map<String, int> _mergeStampMaps(Map<String, int> a, Map<String, int> b) {
  final out = Map<String, int>.of(a);
  for (final entry in b.entries) {
    final prev = out[entry.key] ?? 0;
    if (entry.value > prev) {
      out[entry.key] = entry.value;
    }
  }
  return out;
}

void _pruneStampMap(
  Map<String, int> map, {
  required int maxCount,
  required int referenceNowMs,
  required int retentionMs,
}) {
  if (referenceNowMs > 0 && retentionMs > 0) {
    final cutoff = referenceNowMs - retentionMs;
    if (cutoff > 0) {
      map.removeWhere((_, at) => at < cutoff);
    }
  }
  if (maxCount <= 0) {
    map.clear();
    return;
  }
  if (map.length <= maxCount) {
    return;
  }
  final ranked = map.entries.toList()
    ..sort((a, b) {
      final cmp = b.value.compareTo(a.value);
      if (cmp != 0) {
        return cmp;
      }
      return a.key.compareTo(b.key);
    });
  map
    ..clear()
    ..addEntries(ranked.take(maxCount));
}

List<int> _unionTailIds(Object? local, Object? remote, int cap) {
  if (cap <= 0) {
    return <int>[];
  }
  final out = <int>[];
  final seen = <int>{};
  for (final raw in <Object?>[
    if (local is List) ...local,
    if (remote is List) ...remote,
  ]) {
    final id = _asInt(raw);
    if (id <= 0 || !seen.add(id)) {
      continue;
    }
    out.add(id);
  }
  if (out.length <= cap) {
    return out;
  }
  return out.sublist(out.length - cap);
}

int _asInt(Object? value) {
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  if (value is String) {
    return int.tryParse(value) ?? 0;
  }
  return 0;
}
