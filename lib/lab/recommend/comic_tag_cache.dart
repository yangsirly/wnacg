// Lightweight site-origin-scoped persistent LRU cache for comic detail tags.
//
// Boundary:
// - Backed by the indexed SQLite `recommend_tag_cache` table when default
//   storage is initialized, with a `RecommendKvStore` fallback for isolated
//   in-memory unit tests and one-time non-destructive import from legacy
//   `lab_comic_tags_cache_v1`.
// - Stores only normalized site origin -> positive integer workId ->
//   `{tags, fetchedAtMs, optional pageCount, optional favoriteCount}`. Zero
//   titles, covers, URLs, account data, or network access.
// - Automatically recovers from single-entry or top-level corruption instead of
//   permanently locking cache writes.

import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:sqflite/sqflite.dart' show Database;
import 'package:wnacg/backend/storage.dart' as storage;

import 'recommend_helpers.dart';
import 'recommend_store.dart';

/// Isolated `properties` KV key for legacy cached comic detail tag lists.
const String labComicTagsCachePropertyKey = 'lab_comic_tags_cache_v1';

const int _comicTagCacheSchemaVersion = 1;

/// Default maximum total cached entries across all origins (LRU eviction).
const int maxComicTagCacheEntries = 600;

/// Larger entry cap for the shared SQLite-backed unified tag cache so whole-
/// folder scans and discovery enrichment can share tags without thrashing.
const int maxUnifiedComicTagCacheEntries = 4000;

/// Default maximum total UTF-8 byte budget for SQLite `recommend_tag_cache`.
const int maxComicTagCacheBytes = 4 * 1024 * 1024;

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
  }) : tags = List<String>.unmodifiable(
         sanitizeRecommendTags(tags, maxCount: _maxTagsPerWork),
       );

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

/// Serialized, origin-scoped bounded LRU cache backed by SQLite
/// `recommend_tag_cache` (or an injected [RecommendKvStore] in tests).
class ComicTagCache {
  final RecommendKvStore _kv;
  final bool _allowSqlite;
  final int maxEntries;
  final int maxBytes;
  final Duration ttl;
  final Duration emptyTtl;
  final LinkedHashMap<String, ComicTagCacheEntry> _lru =
      LinkedHashMap<String, ComicTagCacheEntry>();
  Future<void>? _mutationLock;
  Database? _boundDb;
  bool _loaded = false;
  bool _corruptDetected = false;
  bool _dirty = false;
  int _lastPruneMs = 0;

  ComicTagCache({
    RecommendKvStore? kv,
    this.maxEntries = maxComicTagCacheEntries,
    this.maxBytes = maxComicTagCacheBytes,
    this.ttl = defaultComicTagCacheTtl,
    this.emptyTtl = defaultEmptyComicTagCacheTtl,
  }) : _kv = kv ?? const StorageRecommendKvStore(),
       _allowSqlite = kv == null || kv is StorageRecommendKvStore;

  bool get _useSqlite => _allowSqlite && storage.isStorageReady;

  void _syncDbBinding() {
    if (!_allowSqlite) {
      return;
    }
    final currentDb = storage.isStorageReady ? storage.db : null;
    if (!identical(_boundDb, currentDb)) {
      _boundDb = currentDb;
      _loaded = false;
      _corruptDetected = false;
      _dirty = false;
      _lastPruneMs = 0;
      _lru.clear();
    }
  }

  /// True when the last load encountered a corrupt or unsupported payload that
  /// could not be recovered.
  bool get hasCorruption => _corruptDetected;

  /// True after [load] has completed at least once for the current database.
  bool get isLoaded {
    _syncDbBinding();
    return _loaded;
  }

  /// Current number of cached entries across all origins.
  int get length {
    _syncDbBinding();
    return _lru.length;
  }

  static String _entryKey(String origin, int workId) => '$origin\x00$workId';

  static int _estimateRowBytes(String origin, String tagsJson) =>
      64 + utf8.encode(origin).length + utf8.encode(tagsJson).length;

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

  /// Loads cached entries from SQLite or KV store (safe on missing or corrupt
  /// payload; auto-recovering when backed by SQLite).
  Future<void> load({bool force = false}) => _runSerialized(() async {
    _syncDbBinding();
    if (!force && _loaded) {
      return;
    }
    await _loadUnlocked();
  });

  /// Clears all cached entries from memory and persistent storage.
  Future<void> clear() {
    return _runSerialized(() async {
      _syncDbBinding();
      _lru.clear();
      _corruptDetected = false;
      _dirty = false;
      _lastPruneMs = 0;
      _loaded = true;
      if (_useSqlite) {
        await storage.clearRecommendTagCache();
      }
      try {
        await _kv.write(labComicTagsCachePropertyKey, '');
      } catch (_) {
        if (!_useSqlite) {
          rethrow;
        }
      }
    });
  }

  /// Looks up a fresh cached metadata entry (tags + optional page/fav count).
  ComicTagCacheEntry? lookupEntry(
    String siteOrigin,
    int workId, {
    int? nowMs,
    Duration? ttlOverride,
  }) {
    _syncDbBinding();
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
        ttlOverride ??
        (entry.tags.isEmpty && entry.pageCount == null ? emptyTtl : ttl);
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
  /// Intended to run outside first-screen rendering paths.
  Future<int> pruneExpired({int? nowMs, bool persist = true}) {
    return _runSerialized(() async {
      _syncDbBinding();
      if (!_loaded) {
        await _loadUnlocked();
      }
      final timestamp = nowMs ?? DateTime.now().millisecondsSinceEpoch;
      final removed = _pruneExpiredUnlocked(nowMs: timestamp);
      if (persist && (removed > 0 || _dirty)) {
        if (_useSqlite) {
          final nonEmptyCutoff = timestamp - ttl.inMilliseconds;
          final emptyCutoff = timestamp - emptyTtl.inMilliseconds;
          await storage.deleteExpiredRecommendTagCacheRows(
            nonEmptyCutoffMs: nonEmptyCutoff,
            emptyCutoffMs: emptyCutoff,
          );
        } else {
          await _saveKvUnlocked();
        }
        _dirty = false;
      }
      return removed;
    });
  }

  /// Stores [entries] (`workId -> tags`) under [siteOrigin] and persists.
  ///
  /// Empty lists represent confirmed no-tag detail results and are cached with
  /// [emptyTtl].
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
    Map<int, ({List<String> tags, int? pageCount, int? favoriteCount})>
    entries, {
    int? nowMs,
  }) {
    return _runSerialized(() async {
      _syncDbBinding();
      final origin = normalizeComicTagCacheOrigin(siteOrigin);
      if (origin.isEmpty || entries.isEmpty || maxEntries <= 0) {
        return;
      }
      if (!_loaded) {
        await _loadUnlocked();
      }
      final timestamp = nowMs ?? DateTime.now().millisecondsSinceEpoch;
      var changed = false;
      final shouldPrune =
          _dirty ||
          _lru.length >= maxEntries ||
          _lastPruneMs <= 0 ||
          (timestamp - _lastPruneMs) >= _expiredPruneInterval.inMilliseconds;
      var prunedExpired = false;
      if (shouldPrune) {
        final removed = _pruneExpiredUnlocked(nowMs: timestamp);
        if (removed > 0) {
          prunedExpired = true;
          changed = true;
        } else if (_dirty) {
          changed = true;
        }
      }
      final sqliteRows = <storage.RecommendTagCacheRow>[];
      for (final item in entries.entries) {
        final workId = item.key;
        if (workId <= 0) {
          continue;
        }
        final sanitized = sanitizeRecommendTags(
          item.value.tags,
          maxCount: _maxTagsPerWork,
        );
        final key = _entryKey(origin, workId);
        final existing = _lru.remove(key);
        final rawPageCount = item.value.pageCount;
        final rawFavoriteCount = item.value.favoriteCount;
        final pageCount = (rawPageCount != null && rawPageCount > 0)
            ? rawPageCount
            : existing?.pageCount;
        final favoriteCount =
            (rawFavoriteCount != null && rawFavoriteCount >= 0)
            ? rawFavoriteCount
            : existing?.favoriteCount;
        _lru[key] = ComicTagCacheEntry(
          tags: sanitized,
          fetchedAtMs: timestamp,
          pageCount: pageCount,
          favoriteCount: favoriteCount,
        );
        if (_useSqlite) {
          final tagsJson = jsonEncode(sanitized);
          sqliteRows.add(
            storage.RecommendTagCacheRow(
              origin: origin,
              workId: workId,
              tagsJson: tagsJson,
              pageCount: pageCount,
              favoriteCount: favoriteCount,
              fetchedAt: timestamp,
              lastAccessAt: timestamp,
              byteSize: _estimateRowBytes(origin, tagsJson),
            ),
          );
        }
        changed = true;
      }
      _evictOverflow();
      if (changed) {
        if (_useSqlite) {
          if (prunedExpired) {
            await storage.deleteExpiredRecommendTagCacheRows(
              nonEmptyCutoffMs: timestamp - ttl.inMilliseconds,
              emptyCutoffMs: timestamp - emptyTtl.inMilliseconds,
            );
          }
          if (sqliteRows.isNotEmpty) {
            await storage.upsertRecommendTagCacheRows(
              sqliteRows,
              maxEntries: maxEntries,
              maxBytes: maxBytes,
            );
          }
        } else {
          await _saveKvUnlocked();
        }
        _dirty = false;
      }
    });
  }

  /// Backfills [pageCount] for [workId] under [siteOrigin] when the cache
  /// entry is missing or lacks a positive `pageCount`, without issuing any
  /// network requests or overwriting existing tags.
  Future<void> backfillPageCount(
    String siteOrigin,
    int workId,
    int pageCount, {
    int? nowMs,
  }) {
    return _runSerialized(() async {
      _syncDbBinding();
      final origin = normalizeComicTagCacheOrigin(siteOrigin);
      if (origin.isEmpty || workId <= 0 || pageCount <= 0 || maxEntries <= 0) {
        return;
      }
      if (!_loaded) {
        await _loadUnlocked();
      }
      if (_corruptDetected) {
        return;
      }
      final timestamp = nowMs ?? DateTime.now().millisecondsSinceEpoch;
      final key = _entryKey(origin, workId);
      final existing = _lru[key];
      ComicTagCacheEntry updated;
      if (existing != null) {
        final existingTtl = existing.tags.isEmpty && existing.pageCount == null
            ? emptyTtl
            : ttl;
        if (!existing.isExpired(nowMs: timestamp, ttl: existingTtl)) {
          if (existing.pageCount != null && existing.pageCount! > 0) {
            return;
          }
          _lru.remove(key);
          updated = ComicTagCacheEntry(
            tags: existing.tags,
            fetchedAtMs: existing.fetchedAtMs,
            pageCount: pageCount,
            favoriteCount: existing.favoriteCount,
          );
          _lru[key] = updated;
        } else {
          _lru.remove(key);
          updated = ComicTagCacheEntry(
            tags: const <String>[],
            fetchedAtMs: timestamp,
            pageCount: pageCount,
          );
          _lru[key] = updated;
        }
      } else {
        updated = ComicTagCacheEntry(
          tags: const <String>[],
          fetchedAtMs: timestamp,
          pageCount: pageCount,
        );
        _lru[key] = updated;
      }
      _evictOverflow();
      if (_useSqlite) {
        final tagsJson = jsonEncode(updated.tags);
        await storage.upsertRecommendTagCacheRows(
          <storage.RecommendTagCacheRow>[
            storage.RecommendTagCacheRow(
              origin: origin,
              workId: workId,
              tagsJson: tagsJson,
              pageCount: updated.pageCount,
              favoriteCount: updated.favoriteCount,
              fetchedAt: updated.fetchedAtMs,
              lastAccessAt: timestamp,
              byteSize: _estimateRowBytes(origin, tagsJson),
            ),
          ],
          maxEntries: maxEntries,
          maxBytes: maxBytes,
        );
      } else {
        await _saveKvUnlocked();
      }
      _dirty = false;
    });
  }

  /// Removes cached metadata for [workId] across all origins.
  Future<void> removeWork(int workId) {
    return _runSerialized(() async {
      _syncDbBinding();
      if (workId <= 0) {
        return;
      }
      if (!_loaded) {
        await _loadUnlocked();
      }
      if (_corruptDetected) {
        return;
      }
      final suffix = '\x00$workId';
      final toRemove = <String>[
        for (final key in _lru.keys)
          if (key.endsWith(suffix)) key,
      ];
      if (toRemove.isEmpty && !_useSqlite) {
        return;
      }
      for (final key in toRemove) {
        _lru.remove(key);
      }
      if (_useSqlite) {
        await storage.deleteRecommendTagCacheByWorkId(workId);
      } else if (toRemove.isNotEmpty) {
        await _saveKvUnlocked();
      }
      _dirty = false;
    });
  }

  int _pruneExpiredUnlocked({required int nowMs}) {
    _lastPruneMs = nowMs;
    final keysToRemove = <String>[];
    for (final item in _lru.entries) {
      final entryTtl = item.value.tags.isEmpty && item.value.pageCount == null
          ? emptyTtl
          : ttl;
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
    _syncDbBinding();
    _loaded = true;
    _corruptDetected = false;
    if (_useSqlite) {
      final rows = await storage.readAllRecommendTagCacheRows();
      final restored = <String, ComicTagCacheEntry>{};
      for (final row in rows) {
        final origin = normalizeComicTagCacheOrigin(row.origin);
        if (origin.isEmpty || row.workId <= 0 || row.fetchedAt <= 0) {
          continue;
        }
        final Object? decodedTags;
        try {
          decodedTags = jsonDecode(row.tagsJson);
        } catch (_) {
          continue;
        }
        if (decodedTags is! List) {
          continue;
        }
        final tags = <String>[];
        var invalidTag = false;
        for (final tag in decodedTags) {
          if (tag is! String) {
            invalidTag = true;
            break;
          }
          tags.add(tag);
        }
        if (invalidTag) {
          continue;
        }
        restored[_entryKey(origin, row.workId)] = ComicTagCacheEntry(
          tags: sanitizeRecommendTags(tags, maxCount: _maxTagsPerWork),
          fetchedAtMs: row.fetchedAt,
          pageCount: row.pageCount != null && row.pageCount! > 0
              ? row.pageCount
              : null,
          favoriteCount: row.favoriteCount != null && row.favoriteCount! >= 0
              ? row.favoriteCount
              : null,
        );
      }
      if (restored.isNotEmpty) {
        _dirty = false;
        _lru
          ..clear()
          ..addAll(restored);
        _evictOverflow();
        return;
      }
      // One-time non-destructive import from legacy KV key if SQLite table is
      // currently empty.
      await _loadFromKvUnlocked(importIntoSqlite: true);
      return;
    }
    await _loadFromKvUnlocked(importIntoSqlite: false);
  }

  Future<void> _loadFromKvUnlocked({required bool importIntoSqlite}) async {
    final raw = await _kv.read(labComicTagsCachePropertyKey);
    if (raw.trim().isEmpty) {
      _corruptDetected = false;
      _dirty = false;
      _lru.clear();
      return;
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map ||
          decoded['v'] != _comicTagCacheSchemaVersion ||
          decoded['origins'] is! Map) {
        await _recoverTopLevelCorruptionUnlocked();
        return;
      }
      final originsRaw = decoded['origins'] as Map;
      final restored = <String, ComicTagCacheEntry>{};
      var skippedInvalid = false;
      for (final originEntry in originsRaw.entries) {
        final rawOrigin = originEntry.key;
        final worksRaw = originEntry.value;
        if (rawOrigin is! String || worksRaw is! Map) {
          skippedInvalid = true;
          continue;
        }
        final origin = normalizeComicTagCacheOrigin(rawOrigin);
        if (origin.isEmpty) {
          skippedInvalid = true;
          continue;
        }
        for (final workEntry in worksRaw.entries) {
          final rawId = workEntry.key;
          final payload = workEntry.value;
          final workId = rawId is String ? int.tryParse(rawId) : null;
          if (workId == null || workId <= 0 || payload is! Map) {
            skippedInvalid = true;
            continue;
          }
          final tagsRaw = payload['t'];
          final fetchedAtRaw = payload['a'];
          if (tagsRaw is! List || fetchedAtRaw is! int || fetchedAtRaw <= 0) {
            skippedInvalid = true;
            continue;
          }
          final tags = <String>[];
          var invalidTag = false;
          for (final tag in tagsRaw) {
            if (tag is! String) {
              invalidTag = true;
              break;
            }
            tags.add(tag);
          }
          if (invalidTag) {
            skippedInvalid = true;
            continue;
          }
          final pageCountRaw = payload['p'];
          final favoriteCountRaw = payload['f'];
          final pageCount = pageCountRaw is int && pageCountRaw > 0
              ? pageCountRaw
              : null;
          final favoriteCount = favoriteCountRaw is int && favoriteCountRaw >= 0
              ? favoriteCountRaw
              : null;
          final sanitized = sanitizeRecommendTags(
            tags,
            maxCount: _maxTagsPerWork,
          );
          restored[_entryKey(origin, workId)] = ComicTagCacheEntry(
            tags: sanitized,
            fetchedAtMs: fetchedAtRaw,
            pageCount: pageCount,
            favoriteCount: favoriteCount,
          );
        }
      }
      _corruptDetected = false;
      _dirty = skippedInvalid;
      _lru
        ..clear()
        ..addAll(restored);
      _evictOverflow();
      if (importIntoSqlite && _useSqlite && _lru.isNotEmpty) {
        final sqliteRows = <storage.RecommendTagCacheRow>[];
        for (final entry in _lru.entries) {
          final sep = entry.key.indexOf('\x00');
          if (sep <= 0) continue;
          final origin = entry.key.substring(0, sep);
          final workId = int.tryParse(entry.key.substring(sep + 1));
          if (workId == null || workId <= 0) continue;
          final tagsJson = jsonEncode(entry.value.tags);
          sqliteRows.add(
            storage.RecommendTagCacheRow(
              origin: origin,
              workId: workId,
              tagsJson: tagsJson,
              pageCount: entry.value.pageCount,
              favoriteCount: entry.value.favoriteCount,
              fetchedAt: entry.value.fetchedAtMs,
              lastAccessAt: entry.value.fetchedAtMs,
              byteSize: _estimateRowBytes(origin, tagsJson),
            ),
          );
        }
        if (sqliteRows.isNotEmpty) {
          await storage.upsertRecommendTagCacheRows(
            sqliteRows,
            maxEntries: maxEntries,
            maxBytes: maxBytes,
          );
        }
      }
    } catch (_) {
      await _recoverTopLevelCorruptionUnlocked();
    }
  }

  Future<void> _recoverTopLevelCorruptionUnlocked() async {
    _lru.clear();
    _corruptDetected = false;
    _dirty = false;
    try {
      await _kv.write(labComicTagsCachePropertyKey, '');
    } catch (_) {
      // Best-effort clear of corrupt disposable cache row; keep in-memory cache
      // usable rather than permanently locked.
    }
  }

  Future<void> _saveKvUnlocked() async {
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

/// Shared unified tag cache instance backed by SQLite `recommend_tag_cache`,
/// used across whole-folder scans and wide discovery detail enrichment.
final ComicTagCache sharedComicTagCache = ComicTagCache(
  maxEntries: maxUnifiedComicTagCacheEntries,
);
