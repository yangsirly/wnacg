// Lightweight site-origin-scoped persistent LRU cache for comic detail tags.
//
// Boundary:
// - Stored under its own SQLite `properties` KV key (`lab_comic_tags_cache_v1`),
//   completely isolated from `lab_tag_recommend_v1`, `lab_discovery_state_v1`,
//   and `lab_shelf_markers_v1`.
// - Stores only normalized site origin -> positive integer workId ->
//   `{tags, fetchedAtMs}`. Zero titles, covers, URLs, account data, or network
//   access.
// - Corrupt or unsupported payloads are preserved and never silently
//   overwritten.

import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'recommend_store.dart';

/// Isolated `properties` KV key for cached comic detail tag lists.
const String labComicTagsCachePropertyKey = 'lab_comic_tags_cache_v1';

const int _comicTagCacheSchemaVersion = 1;

/// Default maximum total cached entries across all origins (LRU eviction).
const int maxComicTagCacheEntries = 600;

/// Default TTL for cached comic detail tags.
const Duration defaultComicTagCacheTtl = Duration(days: 14);

/// Short TTL for confirmed empty-tag detail results.
const Duration defaultEmptyComicTagCacheTtl = Duration(hours: 24);

/// Minimum interval between opportunistic expired-entry scans during writes.
const Duration _expiredPruneInterval = Duration(hours: 1);

/// Maximum number of tags persisted per single work entry.
const int _maxTagsPerWork = 80;

/// Normalizes a site URL or origin to lowercase `scheme://host[:port]`.
///
/// Returns an empty string if [raw] is empty or cannot be parsed safely.
String normalizeComicTagCacheOrigin(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) {
    return '';
  }
  final uri = Uri.tryParse(trimmed);
  if (uri == null || uri.scheme.isEmpty || uri.host.isEmpty) {
    return '';
  }
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') {
    return '';
  }
  final host = uri.host.toLowerCase();
  final hasCustomPort =
      uri.hasPort &&
      !((scheme == 'http' && uri.port == 80) ||
          (scheme == 'https' && uri.port == 443));
  return hasCustomPort ? '$scheme://$host:${uri.port}' : '$scheme://$host';
}

/// One cached detail metadata record (tags + optional official page/fav count).
class ComicTagCacheEntry {
  final List<String> tags;
  final int fetchedAtMs;
  final int? pageCount;
  final int? favoriteCount;

  ComicTagCacheEntry({
    required Iterable<String> tags,
    required this.fetchedAtMs,
    this.pageCount,
    this.favoriteCount,
  }) : tags = List<String>.unmodifiable(_sanitizeTags(tags));

  bool isExpired({required int nowMs, required Duration ttl}) {
    if (ttl.isNegative) {
      return true;
    }
    final ageMs = nowMs - fetchedAtMs;
    if (ageMs < 0) {
      return false;
    }
    return ageMs >= ttl.inMilliseconds;
  }

  Map<String, Object?> toJson() => <String, Object?>{
    't': tags,
    'a': fetchedAtMs,
    if (pageCount != null && pageCount! > 0) 'p': pageCount,
    if (favoriteCount != null && favoriteCount! >= 0) 'f': favoriteCount,
  };
}

/// Serialized, origin-scoped bounded LRU cache backed by [RecommendKvStore].
class ComicTagCache {
  final RecommendKvStore _kv;
  final int maxEntries;
  final Duration ttl;
  final Duration emptyTtl;
  final LinkedHashMap<String, ComicTagCacheEntry> _lru =
      LinkedHashMap<String, ComicTagCacheEntry>();
  Future<void>? _mutationLock;
  bool _loaded = false;
  bool _corruptDetected = false;
  bool _dirty = false;
  int _lastPruneMs = 0;

  ComicTagCache({
    RecommendKvStore? kv,
    this.maxEntries = maxComicTagCacheEntries,
    this.ttl = defaultComicTagCacheTtl,
    this.emptyTtl = defaultEmptyComicTagCacheTtl,
  }) : _kv = kv ?? const StorageRecommendKvStore();

  /// True when the last load encountered a corrupt or unsupported payload.
  bool get hasCorruption => _corruptDetected;

  /// True after [load] has completed at least once.
  bool get isLoaded => _loaded;

  /// Current number of cached entries across all origins.
  int get length => _lru.length;

  static String _entryKey(String origin, int workId) => '$origin\x00$workId';

  Future<T> _runSerialized<T>(Future<T> Function() action) async {
    final previous = _mutationLock;
    final current = Completer<void>();
    final currentFuture = current.future;
    _mutationLock = currentFuture;
    try {
      if (previous != null) {
        await previous;
      }
      return await action();
    } finally {
      if (identical(_mutationLock, currentFuture)) {
        _mutationLock = null;
      }
      if (!current.isCompleted) {
        current.complete();
      }
    }
  }

  /// Loads cached entries from KV store (safe on missing or corrupt payload).
  Future<void> load() => _runSerialized(_loadUnlocked);

  /// Looks up a fresh cached metadata entry (tags + optional page/fav count).
  ComicTagCacheEntry? lookupEntry(
    String siteOrigin,
    int workId, {
    int? nowMs,
    Duration? ttlOverride,
  }) {
    if (workId <= 0) {
      return null;
    }
    final origin = normalizeComicTagCacheOrigin(siteOrigin);
    if (origin.isEmpty) {
      return null;
    }
    final key = _entryKey(origin, workId);
    final entry = _lru[key];
    if (entry == null) {
      return null;
    }
    final effectiveNow = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final effectiveTtl =
        ttlOverride ?? (entry.tags.isEmpty ? emptyTtl : ttl);
    if (entry.isExpired(nowMs: effectiveNow, ttl: effectiveTtl)) {
      _lru.remove(key);
      _dirty = true;
      return null;
    }
    // Promote to most-recently-used position.
    _lru.remove(key);
    _lru[key] = entry;
    return entry;
  }

  /// Batch lookup returning `workId -> ComicTagCacheEntry` for fresh hits.
  Map<int, ComicTagCacheEntry> lookupEntryBatch(
    String siteOrigin,
    Iterable<int> workIds, {
    int? nowMs,
    Duration? ttlOverride,
  }) {
    final result = <int, ComicTagCacheEntry>{};
    final effectiveNow = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    for (final id in workIds) {
      final entry = lookupEntry(
        siteOrigin,
        id,
        nowMs: effectiveNow,
        ttlOverride: ttlOverride,
      );
      if (entry != null) {
        result[id] = entry;
      }
    }
    return result;
  }

  /// Looks up a fresh cached tag list for [workId] under [siteOrigin].
  ///
  /// Updates LRU recency on hit. Returns `null` on miss or expired entry.
  List<String>? lookup(
    String siteOrigin,
    int workId, {
    int? nowMs,
    Duration? ttlOverride,
  }) => lookupEntry(
    siteOrigin,
    workId,
    nowMs: nowMs,
    ttlOverride: ttlOverride,
  )?.tags;

  /// Batch lookup returning `workId -> tags` for fresh hits under [siteOrigin].
  Map<int, List<String>> lookupBatch(
    String siteOrigin,
    Iterable<int> workIds, {
    int? nowMs,
    Duration? ttlOverride,
  }) {
    final result = <int, List<String>>{};
    final effectiveNow = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    for (final id in workIds) {
      final tags = lookup(
        siteOrigin,
        id,
        nowMs: effectiveNow,
        ttlOverride: ttlOverride,
      );
      if (tags != null) {
        result[id] = tags;
      }
    }
    return result;
  }

  /// Safely removes expired entries from memory and optionally persists.
  ///
  /// Intended to run outside first-screen rendering paths. No-ops safely on
  /// corrupt backing stores.
  Future<int> pruneExpired({int? nowMs, bool persist = true}) {
    return _runSerialized(() async {
      if (!_loaded) {
        await _loadUnlocked();
      }
      if (_corruptDetected) {
        return 0;
      }
      final timestamp = nowMs ?? DateTime.now().millisecondsSinceEpoch;
      final removed = _pruneExpiredUnlocked(nowMs: timestamp);
      if (persist && (removed > 0 || _dirty)) {
        await _saveUnlocked();
        _dirty = false;
      }
      return removed;
    });
  }

  /// Stores [entries] (`workId -> tags`) under [siteOrigin] and persists.
  ///
  /// Empty lists represent confirmed no-tag detail results and are cached with
  /// [emptyTtl]. No-ops safely on empty origin, empty entries, or corrupt store.
  Future<void> putBatch(
    String siteOrigin,
    Map<int, List<String>> entries, {
    int? nowMs,
  }) {
    return putMetadataBatch(
      siteOrigin,
      <int, ({List<String> tags, int? pageCount, int? favoriteCount})>{
        for (final item in entries.entries)
          item.key: (tags: item.value, pageCount: null, favoriteCount: null),
      },
      nowMs: nowMs,
    );
  }

  /// Stores detail metadata entries (`tags`, optional `pageCount` and
  /// `favoriteCount`) under [siteOrigin] and persists.
  Future<void> putMetadataBatch(
    String siteOrigin,
    Map<int, ({List<String> tags, int? pageCount, int? favoriteCount})> entries, {
    int? nowMs,
  }) {
    return _runSerialized(() async {
      final origin = normalizeComicTagCacheOrigin(siteOrigin);
      if (origin.isEmpty || entries.isEmpty || maxEntries <= 0) {
        return;
      }
      if (!_loaded) {
        await _loadUnlocked();
      }
      if (_corruptDetected) {
        return;
      }
      final timestamp = nowMs ?? DateTime.now().millisecondsSinceEpoch;
      var changed = false;
      final shouldPrune =
          _dirty ||
          _lru.length >= maxEntries ||
          _lastPruneMs <= 0 ||
          (timestamp - _lastPruneMs) >= _expiredPruneInterval.inMilliseconds;
      if (shouldPrune) {
        final removed = _pruneExpiredUnlocked(nowMs: timestamp);
        if (removed > 0 || _dirty) {
          changed = true;
        }
      }
      for (final item in entries.entries) {
        final workId = item.key;
        if (workId <= 0) {
          continue;
        }
        final sanitized = _sanitizeTags(item.value.tags);
        final key = _entryKey(origin, workId);
        _lru.remove(key);
        final rawPageCount = item.value.pageCount;
        final rawFavoriteCount = item.value.favoriteCount;
        _lru[key] = ComicTagCacheEntry(
          tags: sanitized,
          fetchedAtMs: timestamp,
          pageCount: (rawPageCount != null && rawPageCount > 0)
              ? rawPageCount
              : null,
          favoriteCount: (rawFavoriteCount != null && rawFavoriteCount >= 0)
              ? rawFavoriteCount
              : null,
        );
        changed = true;
      }
      _evictOverflow();
      if (changed) {
        await _saveUnlocked();
        _dirty = false;
      }
    });
  }

  int _pruneExpiredUnlocked({required int nowMs}) {
    _lastPruneMs = nowMs;
    final keysToRemove = <String>[];
    for (final item in _lru.entries) {
      final entryTtl = item.value.tags.isEmpty ? emptyTtl : ttl;
      if (item.value.isExpired(nowMs: nowMs, ttl: entryTtl)) {
        keysToRemove.add(item.key);
      }
    }
    for (final key in keysToRemove) {
      _lru.remove(key);
    }
    if (keysToRemove.isNotEmpty) {
      _dirty = true;
    }
    return keysToRemove.length;
  }

  void _evictOverflow() {
    while (_lru.length > maxEntries) {
      _lru.remove(_lru.keys.first);
    }
  }

  Future<void> _loadUnlocked() async {
    _loaded = true;
    final raw = await _kv.read(labComicTagsCachePropertyKey);
    if (raw.trim().isEmpty) {
      _corruptDetected = false;
      _lru.clear();
      return;
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map || decoded['v'] != _comicTagCacheSchemaVersion) {
        _corruptDetected = true;
        return;
      }
      final originsRaw = decoded['origins'];
      if (originsRaw is! Map) {
        _corruptDetected = true;
        return;
      }
      final restored = <String, ComicTagCacheEntry>{};
      for (final originEntry in originsRaw.entries) {
        final rawOrigin = originEntry.key;
        final worksRaw = originEntry.value;
        if (rawOrigin is! String || worksRaw is! Map) {
          _corruptDetected = true;
          return;
        }
        final origin = normalizeComicTagCacheOrigin(rawOrigin);
        if (origin.isEmpty) {
          _corruptDetected = true;
          return;
        }
        for (final workEntry in worksRaw.entries) {
          final rawId = workEntry.key;
          final payload = workEntry.value;
          final workId = rawId is String ? int.tryParse(rawId) : null;
          if (workId == null || workId <= 0 || payload is! Map) {
            _corruptDetected = true;
            return;
          }
          final tagsRaw = payload['t'];
          final fetchedAtRaw = payload['a'];
          if (tagsRaw is! List || fetchedAtRaw is! int || fetchedAtRaw <= 0) {
            _corruptDetected = true;
            return;
          }
          final tags = <String>[];
          for (final tag in tagsRaw) {
            if (tag is! String) {
              _corruptDetected = true;
              return;
            }
            tags.add(tag);
          }
          final pageCountRaw = payload['p'];
          final favoriteCountRaw = payload['f'];
          final pageCount = pageCountRaw is int && pageCountRaw > 0
              ? pageCountRaw
              : null;
          final favoriteCount = favoriteCountRaw is int && favoriteCountRaw >= 0
              ? favoriteCountRaw
              : null;
          final sanitized = _sanitizeTags(tags);
          restored[_entryKey(origin, workId)] = ComicTagCacheEntry(
            tags: sanitized,
            fetchedAtMs: fetchedAtRaw,
            pageCount: pageCount,
            favoriteCount: favoriteCount,
          );
        }
      }
      _corruptDetected = false;
      _dirty = false;
      _lru
        ..clear()
        ..addAll(restored);
      _evictOverflow();
    } catch (_) {
      _corruptDetected = true;
    }
  }

  Future<void> _saveUnlocked() async {
    final origins = <String, Map<String, Object?>>{};
    for (final entry in _lru.entries) {
      final sep = entry.key.indexOf('\x00');
      if (sep <= 0) {
        continue;
      }
      final origin = entry.key.substring(0, sep);
      final workId = entry.key.substring(sep + 1);
      final bucket = origins.putIfAbsent(origin, () => <String, Object?>{});
      bucket[workId] = entry.value.toJson();
    }
    final payload = <String, Object?>{
      'v': _comicTagCacheSchemaVersion,
      'origins': origins,
    };
    await _kv.write(labComicTagsCachePropertyKey, jsonEncode(payload));
  }
}

List<String> _sanitizeTags(Iterable<String> rawTags) {
  final result = <String>[];
  final seen = <String>{};
  for (final raw in rawTags) {
    final cleaned = raw.trim();
    if (cleaned.isEmpty || !seen.add(cleaned)) {
      continue;
    }
    result.add(cleaned);
    if (result.length >= _maxTagsPerWork) {
      break;
    }
  }
  return result;
}
