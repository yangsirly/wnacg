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
import 'package:wnacg/basic/serial_async_queue.dart';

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

/// Default debounce window before updating SQLite `last_access_at` on cache hits.
const Duration defaultComicTagCacheTouchDebounce = Duration(minutes: 15);

/// Maximum number of tags persisted per single work entry.
const int _maxTagsPerWork = 80;

/// Maximum number of hot entries retained in memory when SQLite is the source
/// of truth.
const int _defaultSqliteHotCacheEntries = 512;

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
  final bool tagsFetched;

  ComicTagCacheEntry({
    required Iterable<String> tags,
    required this.fetchedAtMs,
    this.pageCount,
    this.favoriteCount,
    this.tagsFetched = true,
  }) : tags = List<String>.unmodifiable(
         sanitizeRecommendTags(tags, maxCount: _maxTagsPerWork),
       );

  ComicTagCacheEntry._sanitized({
    required List<String> tags,
    required this.fetchedAtMs,
    this.pageCount,
    this.favoriteCount,
    this.tagsFetched = true,
  }) : tags = List<String>.unmodifiable(tags);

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
    if (!tagsFetched) 'tf': false,
  };
}

typedef _SqliteRowMeta = ({
  String origin,
  int lastAccessAt,
  bool negativeCrossMirrorChecked,
});

/// Serialized, origin-scoped bounded LRU cache backed by SQLite
/// `recommend_tag_cache` (or an injected [RecommendKvStore] in tests).
class ComicTagCache {
  final RecommendKvStore _kv;
  final bool _allowSqlite;
  final int maxEntries;
  final int maxBytes;
  final Duration ttl;
  final Duration emptyTtl;
  final Duration touchDebounce;
  final LinkedHashMap<String, ComicTagCacheEntry> _lru =
      LinkedHashMap<String, ComicTagCacheEntry>();
  final Map<String, _SqliteRowMeta> _sqliteRowMeta = <String, _SqliteRowMeta>{};
  final SerialAsyncQueue _mutationQueue = SerialAsyncQueue();
  Database? _boundDb;
  bool _loaded = false;
  bool _corruptDetected = false;
  bool _dirty = false;
  int _lastPruneMs = 0;
  int _mutationEpoch = 0;
  int _globalInvalidationEpoch = 0;
  final Map<int, int> _workMutationEpoch = <int, int>{};
  bool _inFlightGlobalInvalidation = false;
  final Set<int> _inFlightMutatedWorkIds = <int>{};
  int _inFlightSqliteReads = 0;

  ComicTagCache({
    RecommendKvStore? kv,
    this.maxEntries = maxComicTagCacheEntries,
    this.maxBytes = maxComicTagCacheBytes,
    this.ttl = defaultComicTagCacheTtl,
    this.emptyTtl = defaultEmptyComicTagCacheTtl,
    this.touchDebounce = defaultComicTagCacheTouchDebounce,
  }) : _kv = kv ?? const StorageRecommendKvStore(),
       _allowSqlite = kv == null || kv is StorageRecommendKvStore;

  bool get _useSqlite => _allowSqlite && storage.isStorageReady;

  int get _hotCacheLimit {
    if (!_useSqlite) {
      return maxEntries;
    }
    if (maxEntries <= 0) {
      return 0;
    }
    return maxEntries < _defaultSqliteHotCacheEntries
        ? maxEntries
        : _defaultSqliteHotCacheEntries;
  }

  Duration _effectiveTtlFor(ComicTagCacheEntry entry, Duration? ttlOverride) =>
      ttlOverride ??
      (entry.tags.isEmpty && entry.pageCount == null ? emptyTtl : ttl);

  static String _encodeTagsJson(ComicTagCacheEntry entry) =>
      entry.tagsFetched ? jsonEncode(entry.tags) : 'null';

  static bool _isBetterFallbackCandidate(
    ComicTagCacheEntry candidate,
    ComicTagCacheEntry current,
  ) {
    if (candidate.tagsFetched != current.tagsFetched) {
      return candidate.tagsFetched;
    }
    return candidate.fetchedAtMs > current.fetchedAtMs;
  }

  ComicTagCacheEntry? _decodeSqliteRow(storage.RecommendTagCacheRow row) {
    final origin = normalizeComicTagCacheOrigin(row.origin);
    if (origin.isEmpty || row.workId <= 0 || row.fetchedAt <= 0) {
      return null;
    }
    final pageCount = row.pageCount != null && row.pageCount! > 0
        ? row.pageCount
        : null;
    final favoriteCount = row.favoriteCount != null && row.favoriteCount! >= 0
        ? row.favoriteCount
        : null;
    if (row.tagsJson.trim() == 'null') {
      return ComicTagCacheEntry._sanitized(
        tags: const <String>[],
        fetchedAtMs: row.fetchedAt,
        pageCount: pageCount,
        favoriteCount: favoriteCount,
        tagsFetched: false,
      );
    }
    final Object? decodedTags;
    try {
      decodedTags = jsonDecode(row.tagsJson);
    } catch (_) {
      return null;
    }
    if (decodedTags is! List) {
      return null;
    }
    final tags = <String>[];
    for (final tag in decodedTags) {
      if (tag is! String) {
        return null;
      }
      tags.add(tag);
    }
    return ComicTagCacheEntry(
      tags: tags,
      fetchedAtMs: row.fetchedAt,
      pageCount: pageCount,
      favoriteCount: favoriteCount,
      tagsFetched: true,
    );
  }

  void _recordGlobalMutation() {
    _mutationEpoch += 1;
    _globalInvalidationEpoch = _mutationEpoch;
    _workMutationEpoch.clear();
  }

  void _recordWorkMutations(Iterable<int> workIds) {
    var bumped = false;
    for (final workId in workIds) {
      if (workId <= 0) {
        continue;
      }
      if (!bumped) {
        _mutationEpoch += 1;
        bumped = true;
      }
      _workMutationEpoch[workId] = _mutationEpoch;
    }
    if (_inFlightSqliteReads == 0 && _workMutationEpoch.length > 4096) {
      _workMutationEpoch.clear();
    }
  }

  void _clearNegativeCrossMirrorCheckForWorkIds(Set<int> workIds) {
    if (workIds.isEmpty || _sqliteRowMeta.isEmpty) {
      return;
    }
    for (final entry in _sqliteRowMeta.entries.toList(growable: false)) {
      if (!entry.value.negativeCrossMirrorChecked) {
        continue;
      }
      final sep = entry.key.lastIndexOf('\x00');
      if (sep < 0 || sep + 1 >= entry.key.length) {
        continue;
      }
      final parsedId = int.tryParse(entry.key.substring(sep + 1));
      if (parsedId != null && workIds.contains(parsedId)) {
        _sqliteRowMeta[entry.key] = (
          origin: entry.value.origin,
          lastAccessAt: entry.value.lastAccessAt,
          negativeCrossMirrorChecked: false,
        );
      }
    }
  }

  bool _isGloballyInvalidatedSince(Database? capturedDb, int capturedEpoch) =>
      !identical(_boundDb, capturedDb) ||
      _inFlightGlobalInvalidation ||
      _globalInvalidationEpoch > capturedEpoch;

  bool _isWorkMutatedSince(int workId, int capturedEpoch) =>
      _inFlightMutatedWorkIds.contains(workId) ||
      (_workMutationEpoch[workId] ?? 0) > capturedEpoch;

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
      _sqliteRowMeta.clear();
      _recordGlobalMutation();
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

  /// Loads cached entries from SQLite or KV store (safe on missing or corrupt
  /// payload; auto-recovering when backed by SQLite).
  ///
  /// When SQLite is active, only verifies initialization (and performs one-time
  /// legacy KV import if empty) without hydrating the full table into memory.
  Future<void> load({bool force = false}) => _mutationQueue.run(() async {
    _syncDbBinding();
    if (!force && _loaded) {
      return;
    }
    final resettingHotCache = force && _useSqlite;
    if (resettingHotCache) {
      _inFlightGlobalInvalidation = true;
      _lru.clear();
      _sqliteRowMeta.clear();
      _recordGlobalMutation();
    }
    try {
      await _loadUnlocked();
    } finally {
      if (resettingHotCache) {
        _inFlightGlobalInvalidation = false;
        _recordGlobalMutation();
      }
    }
  });

  /// Clears all cached entries from memory and persistent storage.
  Future<void> clear() {
    return _mutationQueue.run(() async {
      _syncDbBinding();
      _inFlightGlobalInvalidation = true;
      _lru.clear();
      _sqliteRowMeta.clear();
      _corruptDetected = false;
      _dirty = false;
      _lastPruneMs = 0;
      _loaded = true;
      _recordGlobalMutation();
      try {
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
      } finally {
        _inFlightGlobalInvalidation = false;
        _recordGlobalMutation();
      }
    });
  }

  static bool _hasNonEmptyMetadata(ComicTagCacheEntry entry) =>
      entry.tags.isNotEmpty ||
      (entry.pageCount != null && entry.pageCount! > 0);

  bool _isEntryExpired(
    ComicTagCacheEntry entry, {
    required int nowMs,
    Duration? ttlOverride,
    bool allowExpiredNonEmpty = false,
  }) {
    if (allowExpiredNonEmpty && _hasNonEmptyMetadata(entry)) {
      return false;
    }
    return entry.isExpired(
      nowMs: nowMs,
      ttl: _effectiveTtlFor(entry, ttlOverride),
    );
  }

  static ComicTagCacheEntry _mergeActiveUntaggedWithFallback(
    ComicTagCacheEntry active,
    ComicTagCacheEntry fallback,
  ) {
    return ComicTagCacheEntry._sanitized(
      tags: fallback.tags,
      fetchedAtMs: fallback.fetchedAtMs,
      pageCount: active.pageCount ?? fallback.pageCount,
      favoriteCount: active.favoriteCount ?? fallback.favoriteCount,
      tagsFetched: true,
    );
  }

  /// Looks up a fresh cached metadata entry (tags + optional page/fav count).
  ComicTagCacheEntry? lookupEntry(
    String siteOrigin,
    int workId, {
    int? nowMs,
    Duration? ttlOverride,
    bool allowExpiredNonEmpty = false,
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
    if (_isEntryExpired(
      entry,
      nowMs: effectiveNow,
      ttlOverride: ttlOverride,
      allowExpiredNonEmpty: allowExpiredNonEmpty,
    )) {
      _lru.remove(key);
      _sqliteRowMeta.remove(key);
      _dirty = true;
      return null;
    }
    // Promote to most-recently-used position.
    _lru.remove(key);
    _lru[key] = entry;
    return entry;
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

  /// Async targeted lookup for a single [workId] under [siteOrigin].
  ///
  /// Uses the bounded in-memory hot cache first and queries SQLite only for
  /// misses when SQLite storage is active.
  Future<ComicTagCacheEntry?> lookupEntryAsync(
    String siteOrigin,
    int workId, {
    int? nowMs,
    Duration? ttlOverride,
    bool allowExpiredNonEmpty = false,
  }) async {
    if (workId <= 0) {
      return null;
    }
    final hits = await lookupEntryBatchAsync(
      siteOrigin,
      <int>[workId],
      nowMs: nowMs,
      ttlOverride: ttlOverride,
      allowExpiredNonEmpty: allowExpiredNonEmpty,
    );
    return hits[workId];
  }

  /// Async targeted batch lookup returning `workId -> ComicTagCacheEntry` for
  /// fresh hits under [siteOrigin], falling back to the best unexpired row for
  /// the same `workId` on other mirrors when [siteOrigin] misses or holds only
  /// an untagged (`tagsFetched: false`) page-count backfill row.
  ///
  /// When [allowExpiredNonEmpty] is `true`, non-empty / page-count-bearing
  /// pinned history entries are returned without rejecting them for TTL expiry.
  ///
  /// Uses the bounded in-memory hot cache first, queries SQLite only for
  /// missing work IDs, and schedules debounced asynchronous SQLite
  /// `last_access_at` updates on hits.
  Future<Map<int, ComicTagCacheEntry>> lookupEntryBatchAsync(
    String siteOrigin,
    Iterable<int> workIds, {
    int? nowMs,
    Duration? ttlOverride,
    bool allowExpiredNonEmpty = false,
  }) async {
    _syncDbBinding();
    final origin = normalizeComicTagCacheOrigin(siteOrigin);
    if (origin.isEmpty) {
      return const <int, ComicTagCacheEntry>{};
    }
    final uniqueIds = <int>[
      for (final id in workIds.toSet())
        if (id > 0) id,
    ];
    if (uniqueIds.isEmpty) {
      return const <int, ComicTagCacheEntry>{};
    }
    final effectiveNow = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    if (!_loaded) {
      await load();
    }
    final result = <int, ComicTagCacheEntry>{};
    final keysToTouch = <({String origin, int workId})>[];
    final touchDebounceMs = touchDebounce.inMilliseconds;

    void maybeQueueTouch({
      required String cacheKey,
      required String rowOrigin,
      required int workId,
      required int lastAccessAt,
      bool? negativeCrossMirrorChecked,
    }) {
      if (!_useSqlite) {
        return;
      }
      final negChecked =
          negativeCrossMirrorChecked ??
          _sqliteRowMeta[cacheKey]?.negativeCrossMirrorChecked ??
          false;
      if (effectiveNow - lastAccessAt >= touchDebounceMs) {
        keysToTouch.add((origin: rowOrigin, workId: workId));
        _sqliteRowMeta[cacheKey] = (
          origin: rowOrigin,
          lastAccessAt: effectiveNow,
          negativeCrossMirrorChecked: negChecked,
        );
      } else {
        _sqliteRowMeta[cacheKey] = (
          origin: rowOrigin,
          lastAccessAt: lastAccessAt,
          negativeCrossMirrorChecked: negChecked,
        );
      }
    }

    for (final id in uniqueIds) {
      final hit = lookupEntry(
        origin,
        id,
        nowMs: effectiveNow,
        ttlOverride: ttlOverride,
        allowExpiredNonEmpty: allowExpiredNonEmpty,
      );
      if (hit != null) {
        result[id] = hit;
        if (_useSqlite) {
          final key = _entryKey(origin, id);
          final meta = _sqliteRowMeta[key];
          if (meta != null) {
            maybeQueueTouch(
              cacheKey: key,
              rowOrigin: meta.origin,
              workId: id,
              lastAccessAt: meta.lastAccessAt,
              negativeCrossMirrorChecked: meta.negativeCrossMirrorChecked,
            );
          }
        }
      }
    }

    final capturedDb = _boundDb;
    if (_useSqlite) {
      var inserted = false;
      final queryIds = <int>[
        for (final id in uniqueIds)
          if (!result.containsKey(id) ||
              (!result[id]!.tagsFetched &&
                  !(_sqliteRowMeta[_entryKey(origin, id)]
                          ?.negativeCrossMirrorChecked ??
                      false)))
            id,
      ];
      if (queryIds.isNotEmpty) {
        // The last reader still needs the epochs while applying its rows.
        // Compact only before a new read when no older reads are pending.
        if (_inFlightSqliteReads == 0 && _workMutationEpoch.length > 4096) {
          _workMutationEpoch.clear();
        }
        final capturedEpoch = _mutationEpoch;
        _inFlightSqliteReads += 1;
        final List<storage.RecommendTagCacheRow> rows;
        try {
          rows = await storage.readRecommendTagCacheRowsByWorkIds(queryIds);
        } finally {
          _inFlightSqliteReads -= 1;
        }
        _syncDbBinding();
        if (_isGloballyInvalidatedSince(capturedDb, capturedEpoch)) {
          keysToTouch.clear();
          result.clear();
          return result;
        }
        final activeByWorkId =
            <
              int,
              ({ComicTagCacheEntry entry, storage.RecommendTagCacheRow row})
            >{};
        final fallbackByWorkId =
            <
              int,
              ({ComicTagCacheEntry entry, storage.RecommendTagCacheRow row})
            >{};
        final sawAnyTaggedRowForId = <int>{};
        for (final row in rows) {
          final entry = _decodeSqliteRow(row);
          if (entry == null) {
            continue;
          }
          if (entry.tagsFetched) {
            sawAnyTaggedRowForId.add(row.workId);
          }
          if (_isEntryExpired(
            entry,
            nowMs: effectiveNow,
            ttlOverride: ttlOverride,
            allowExpiredNonEmpty: allowExpiredNonEmpty,
          )) {
            if (!_isWorkMutatedSince(row.workId, capturedEpoch)) {
              _dirty = true;
            }
            continue;
          }
          final rowOrigin = normalizeComicTagCacheOrigin(row.origin);
          if (rowOrigin == origin) {
            final existing = activeByWorkId[row.workId];
            if (existing == null ||
                _isBetterFallbackCandidate(entry, existing.entry)) {
              activeByWorkId[row.workId] = (entry: entry, row: row);
            }
          } else {
            final existing = fallbackByWorkId[row.workId];
            if (existing == null ||
                _isBetterFallbackCandidate(entry, existing.entry)) {
              fallbackByWorkId[row.workId] = (entry: entry, row: row);
            }
          }
        }

        for (final id in queryIds) {
          final key = _entryKey(origin, id);
          if (_isWorkMutatedSince(id, capturedEpoch)) {
            final current = _lru[key];
            if (current != null &&
                !_isEntryExpired(
                  current,
                  nowMs: effectiveNow,
                  ttlOverride: ttlOverride,
                  allowExpiredNonEmpty: allowExpiredNonEmpty,
                )) {
              result[id] = current;
            } else {
              result.remove(id);
            }
            continue;
          }
          final activeRec = activeByWorkId[id];
          final fallbackRec = fallbackByWorkId[id];
          final inMemoryActive = result[id];
          final activeEntry = inMemoryActive ?? activeRec?.entry;

          ComicTagCacheEntry? resolved;
          storage.RecommendTagCacheRow? touchRow;

          if (activeEntry != null && activeEntry.tagsFetched) {
            if (inMemoryActive == null && activeRec != null) {
              resolved = activeRec.entry;
              touchRow = activeRec.row;
            }
          } else if (activeEntry != null) {
            if (activeRec != null && activeRec.entry.tagsFetched) {
              resolved = _mergeActiveUntaggedWithFallback(
                activeEntry,
                activeRec.entry,
              );
              touchRow = activeRec.row;
            } else if (fallbackRec != null && fallbackRec.entry.tagsFetched) {
              resolved = _mergeActiveUntaggedWithFallback(
                activeEntry,
                fallbackRec.entry,
              );
              touchRow = fallbackRec.row;
            } else if (inMemoryActive == null && activeRec != null) {
              resolved = activeRec.entry;
              touchRow = activeRec.row;
            }
          } else if (fallbackRec != null) {
            resolved = fallbackRec.entry;
            touchRow = fallbackRec.row;
          }

          if (resolved != null && touchRow != null) {
            _lru.remove(key);
            _lru[key] = resolved;
            inserted = true;
            result[id] = resolved;
            maybeQueueTouch(
              cacheKey: key,
              rowOrigin: touchRow.origin,
              workId: id,
              lastAccessAt: touchRow.lastAccessAt,
              negativeCrossMirrorChecked:
                  !resolved.tagsFetched && !sawAnyTaggedRowForId.contains(id),
            );
          } else if (inMemoryActive != null &&
              !inMemoryActive.tagsFetched &&
              !sawAnyTaggedRowForId.contains(id) &&
              _lru.containsKey(key)) {
            final existingMeta = _sqliteRowMeta[key];
            _sqliteRowMeta[key] = (
              origin: existingMeta?.origin ?? activeRec?.row.origin ?? origin,
              lastAccessAt:
                  existingMeta?.lastAccessAt ??
                  activeRec?.row.lastAccessAt ??
                  effectiveNow,
              negativeCrossMirrorChecked: true,
            );
          }
        }
      }

      if (inserted) {
        _evictOverflow();
      }
    } else {
      for (final id in uniqueIds) {
        final activeEntry = result[id];
        if (activeEntry != null && activeEntry.tagsFetched) {
          continue;
        }
        final fallback = _findBestCrossMirrorInLru(
          id,
          excludeOrigin: origin,
          nowMs: effectiveNow,
          ttlOverride: ttlOverride,
          allowExpiredNonEmpty: allowExpiredNonEmpty,
        );
        if (fallback == null) {
          continue;
        }
        if (activeEntry == null) {
          result[id] = fallback;
        } else if (fallback.tagsFetched) {
          result[id] = _mergeActiveUntaggedWithFallback(activeEntry, fallback);
        }
      }
    }

    if (keysToTouch.isNotEmpty &&
        _useSqlite &&
        identical(_boundDb, capturedDb)) {
      unawaited(_scheduleSqliteTouch(keysToTouch, effectiveNow));
    }
    return result;
  }

  ComicTagCacheEntry? _findBestCrossMirrorInLru(
    int workId, {
    required String excludeOrigin,
    required int nowMs,
    Duration? ttlOverride,
    bool allowExpiredNonEmpty = false,
  }) {
    final suffix = '\x00$workId';
    final excludedKey = _entryKey(excludeOrigin, workId);
    ComicTagCacheEntry? best;
    for (final item in _lru.entries) {
      if (item.key == excludedKey || !item.key.endsWith(suffix)) {
        continue;
      }
      final entry = item.value;
      if (_isEntryExpired(
        entry,
        nowMs: nowMs,
        ttlOverride: ttlOverride,
        allowExpiredNonEmpty: allowExpiredNonEmpty,
      )) {
        continue;
      }
      if (best == null || _isBetterFallbackCandidate(entry, best)) {
        best = entry;
      }
    }
    return best;
  }

  Future<void> _scheduleSqliteTouch(
    List<({String origin, int workId})> keys,
    int timestampMs,
  ) {
    final expectedDb = _boundDb;
    return _mutationQueue.run(() async {
      _syncDbBinding();
      if (!_useSqlite || !identical(_boundDb, expectedDb)) {
        return;
      }
      try {
        await storage.touchRecommendTagCacheRows(
          keys,
          lastAccessAt: timestampMs,
        );
      } catch (_) {
        // Best-effort LRU touch must never disrupt cache reads or writes.
      }
    });
  }

  /// Stores detail metadata entries (`tags`, optional `pageCount` and
  /// `favoriteCount`) under [siteOrigin] and persists.
  Future<void> putMetadataBatch(
    String siteOrigin,
    Map<int, ({List<String> tags, int? pageCount, int? favoriteCount})>
    entries, {
    int? nowMs,
  }) {
    return _mutationQueue.run(() async {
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
      final sqliteExistingById = <int, ComicTagCacheEntry>{};
      if (_useSqlite) {
        final idsNeedingExisting = <int>[];
        for (final item in entries.entries) {
          final workId = item.key;
          if (workId <= 0) {
            continue;
          }
          final key = _entryKey(origin, workId);
          final lruEntry = _lru[key];
          if (lruEntry != null &&
              !_isEntryExpired(
                lruEntry,
                nowMs: timestamp,
                allowExpiredNonEmpty: true,
              )) {
            continue;
          }
          final rawPageCount = item.value.pageCount;
          final rawFavoriteCount = item.value.favoriteCount;
          final omitsPageCount = rawPageCount == null || rawPageCount <= 0;
          final omitsFavoriteCount =
              rawFavoriteCount == null || rawFavoriteCount < 0;
          if (omitsPageCount || omitsFavoriteCount) {
            idsNeedingExisting.add(workId);
          }
        }
        if (idsNeedingExisting.isNotEmpty) {
          final existingRows = await storage.readRecommendTagCacheRowsByWorkIds(
            idsNeedingExisting,
          );
          final activeById = <int, ComicTagCacheEntry>{};
          final fallbackById = <int, ComicTagCacheEntry>{};
          for (final row in existingRows) {
            final decoded = _decodeSqliteRow(row);
            if (decoded == null) {
              continue;
            }
            if (_isEntryExpired(
              decoded,
              nowMs: timestamp,
              allowExpiredNonEmpty: true,
            )) {
              continue;
            }
            if (normalizeComicTagCacheOrigin(row.origin) == origin) {
              final current = activeById[row.workId];
              if (current == null ||
                  _isBetterFallbackCandidate(decoded, current)) {
                activeById[row.workId] = decoded;
              }
            } else {
              final current = fallbackById[row.workId];
              if (current == null ||
                  _isBetterFallbackCandidate(decoded, current)) {
                fallbackById[row.workId] = decoded;
              }
            }
          }
          for (final id in idsNeedingExisting) {
            final resolved = activeById[id] ?? fallbackById[id];
            if (resolved != null) {
              sqliteExistingById[id] = resolved;
            }
          }
        }
      }
      final sqliteRows = <storage.RecommendTagCacheRow>[];
      final mutatedWorkIds = <int>{};
      for (final item in entries.entries) {
        final workId = item.key;
        if (workId <= 0) {
          continue;
        }
        mutatedWorkIds.add(workId);
        final sanitized = sanitizeRecommendTags(
          item.value.tags,
          maxCount: _maxTagsPerWork,
        );
        final key = _entryKey(origin, workId);
        var existing = _lru.remove(key);
        _sqliteRowMeta.remove(key);
        if (existing != null &&
            _isEntryExpired(
              existing,
              nowMs: timestamp,
              allowExpiredNonEmpty: true,
            )) {
          existing = null;
        }
        existing ??= sqliteExistingById[workId];
        if (existing == null && !_useSqlite) {
          existing = _findBestCrossMirrorInLru(
            workId,
            excludeOrigin: origin,
            nowMs: timestamp,
            allowExpiredNonEmpty: true,
          );
        }
        final rawPageCount = item.value.pageCount;
        final rawFavoriteCount = item.value.favoriteCount;
        final pageCount = (rawPageCount != null && rawPageCount > 0)
            ? rawPageCount
            : existing?.pageCount;
        final favoriteCount =
            (rawFavoriteCount != null && rawFavoriteCount >= 0)
            ? rawFavoriteCount
            : existing?.favoriteCount;
        final nextEntry = ComicTagCacheEntry._sanitized(
          tags: sanitized,
          fetchedAtMs: timestamp,
          pageCount: pageCount,
          favoriteCount: favoriteCount,
          tagsFetched: true,
        );
        _lru[key] = nextEntry;
        if (_useSqlite) {
          _sqliteRowMeta[key] = (
            origin: origin,
            lastAccessAt: timestamp,
            negativeCrossMirrorChecked: false,
          );
          final tagsJson = _encodeTagsJson(nextEntry);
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
      if (shouldPrune) {
        final removed = _pruneExpiredUnlocked(nowMs: timestamp);
        if (removed > 0) {
          changed = true;
        } else if (_dirty) {
          changed = true;
        }
      }
      _clearNegativeCrossMirrorCheckForWorkIds(mutatedWorkIds);
      _evictOverflow();
      _inFlightMutatedWorkIds.addAll(mutatedWorkIds);
      _recordWorkMutations(mutatedWorkIds);
      try {
        if (_useSqlite) {
          if (shouldPrune) {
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
              forcePrune: shouldPrune,
            );
          }
          if (changed || shouldPrune) {
            _dirty = false;
          }
        } else if (changed) {
          await _saveKvUnlocked();
          _dirty = false;
        }
      } finally {
        _inFlightMutatedWorkIds.removeAll(mutatedWorkIds);
        _recordWorkMutations(mutatedWorkIds);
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
    return _mutationQueue.run(() async {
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
      var existing = _lru[key];
      var fromActiveOrigin = existing != null;
      if (existing != null &&
          _isEntryExpired(
            existing,
            nowMs: timestamp,
            allowExpiredNonEmpty: true,
          )) {
        existing = null;
        fromActiveOrigin = false;
      }
      if (existing == null) {
        if (_useSqlite) {
          final rows = await storage.readRecommendTagCacheRowsByWorkIds(<int>[
            workId,
          ]);
          ComicTagCacheEntry? activeMatch;
          ComicTagCacheEntry? fallbackMatch;
          for (final row in rows) {
            final decoded = _decodeSqliteRow(row);
            if (decoded == null) {
              continue;
            }
            if (_isEntryExpired(
              decoded,
              nowMs: timestamp,
              allowExpiredNonEmpty: true,
            )) {
              continue;
            }
            if (normalizeComicTagCacheOrigin(row.origin) == origin) {
              if (activeMatch == null ||
                  _isBetterFallbackCandidate(decoded, activeMatch)) {
                activeMatch = decoded;
              }
            } else {
              if (fallbackMatch == null ||
                  _isBetterFallbackCandidate(decoded, fallbackMatch)) {
                fallbackMatch = decoded;
              }
            }
          }
          if (activeMatch != null) {
            existing = activeMatch;
            fromActiveOrigin = true;
          } else if (fallbackMatch != null) {
            existing = fallbackMatch;
            fromActiveOrigin = false;
          }
        } else {
          existing = _findBestCrossMirrorInLru(
            workId,
            excludeOrigin: origin,
            nowMs: timestamp,
            allowExpiredNonEmpty: true,
          );
        }
      }

      ComicTagCacheEntry updated;
      if (existing != null) {
        if (fromActiveOrigin &&
            existing.pageCount != null &&
            existing.pageCount! > 0) {
          _lru.remove(key);
          _lru[key] = existing;
          _evictOverflow();
          return;
        }
        _lru.remove(key);
        updated = ComicTagCacheEntry._sanitized(
          tags: existing.tags,
          fetchedAtMs: existing.fetchedAtMs,
          pageCount: existing.pageCount != null && existing.pageCount! > 0
              ? existing.pageCount
              : pageCount,
          favoriteCount: existing.favoriteCount,
          tagsFetched: existing.tagsFetched,
        );
        _lru[key] = updated;
      } else {
        _lru.remove(key);
        updated = ComicTagCacheEntry._sanitized(
          tags: const <String>[],
          fetchedAtMs: timestamp,
          pageCount: pageCount,
          tagsFetched: false,
        );
        _lru[key] = updated;
      }
      if (_useSqlite) {
        _sqliteRowMeta[key] = (
          origin: origin,
          lastAccessAt: timestamp,
          negativeCrossMirrorChecked: false,
        );
      }
      _clearNegativeCrossMirrorCheckForWorkIds(<int>{workId});
      _evictOverflow();
      _inFlightMutatedWorkIds.add(workId);
      _recordWorkMutations(<int>[workId]);
      try {
        if (_useSqlite) {
          final tagsJson = _encodeTagsJson(updated);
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
            forcePrune: false,
          );
        } else {
          await _saveKvUnlocked();
        }
        _dirty = false;
      } finally {
        _inFlightMutatedWorkIds.remove(workId);
        _recordWorkMutations(<int>[workId]);
      }
    });
  }

  /// Backfills positive page counts for [pageCountsByWorkId] under [siteOrigin]
  /// in one serialized queue turn and one SQLite/KV batch write, without
  /// issuing network requests or overwriting existing tags or positive page
  /// counts.
  Future<void> backfillPageCountBatch(
    String siteOrigin,
    Map<int, int> pageCountsByWorkId, {
    int? nowMs,
  }) {
    return _mutationQueue.run(() async {
      _syncDbBinding();
      final origin = normalizeComicTagCacheOrigin(siteOrigin);
      if (origin.isEmpty || pageCountsByWorkId.isEmpty || maxEntries <= 0) {
        return;
      }
      final validPageCounts = <int, int>{};
      for (final item in pageCountsByWorkId.entries) {
        if (item.key > 0 && item.value > 0) {
          validPageCounts[item.key] = item.value;
        }
      }
      if (validPageCounts.isEmpty) {
        return;
      }
      if (!_loaded) {
        await _loadUnlocked();
      }
      if (_corruptDetected) {
        return;
      }
      final timestamp = nowMs ?? DateTime.now().millisecondsSinceEpoch;
      final activeOriginExistingById = <int, ComicTagCacheEntry>{};
      final coldIds = <int>[];
      for (final workId in validPageCounts.keys) {
        final key = _entryKey(origin, workId);
        final existing = _lru[key];
        if (existing != null) {
          if (!_isEntryExpired(
            existing,
            nowMs: timestamp,
            allowExpiredNonEmpty: true,
          )) {
            activeOriginExistingById[workId] = existing;
          }
        } else if (_useSqlite) {
          coldIds.add(workId);
        }
      }
      if (_useSqlite && coldIds.isNotEmpty) {
        final activeRows = await storage
            .readRecommendTagCacheRowsByOriginAndWorkIds(origin, coldIds);
        for (final row in activeRows) {
          final decoded = _decodeSqliteRow(row);
          if (decoded == null) {
            continue;
          }
          if (!_isEntryExpired(
            decoded,
            nowMs: timestamp,
            allowExpiredNonEmpty: true,
          )) {
            activeOriginExistingById[row.workId] = decoded;
          }
        }
      }

      final fallbackExistingById = <int, ComicTagCacheEntry>{};
      final idsNeedingFallback = <int>[
        for (final workId in validPageCounts.keys)
          if (!activeOriginExistingById.containsKey(workId)) workId,
      ];
      if (idsNeedingFallback.isNotEmpty) {
        if (_useSqlite) {
          final fallbackRows = await storage.readRecommendTagCacheRowsByWorkIds(
            idsNeedingFallback,
          );
          for (final row in fallbackRows) {
            final decoded = _decodeSqliteRow(row);
            if (decoded == null) {
              continue;
            }
            if (_isEntryExpired(
              decoded,
              nowMs: timestamp,
              allowExpiredNonEmpty: true,
            )) {
              continue;
            }
            final current = fallbackExistingById[row.workId];
            if (current == null ||
                _isBetterFallbackCandidate(decoded, current)) {
              fallbackExistingById[row.workId] = decoded;
            }
          }
        } else {
          for (final workId in idsNeedingFallback) {
            final fallback = _findBestCrossMirrorInLru(
              workId,
              excludeOrigin: origin,
              nowMs: timestamp,
              allowExpiredNonEmpty: true,
            );
            if (fallback != null) {
              fallbackExistingById[workId] = fallback;
            }
          }
        }
      }

      final sqliteRows = <storage.RecommendTagCacheRow>[];
      final mutatedWorkIds = <int>{};
      var changed = false;
      for (final item in validPageCounts.entries) {
        final workId = item.key;
        final pageCount = item.value;
        final key = _entryKey(origin, workId);
        final activeExisting = activeOriginExistingById[workId];
        ComicTagCacheEntry updated;
        if (activeExisting != null) {
          if (activeExisting.pageCount != null &&
              activeExisting.pageCount! > 0) {
            _lru.remove(key);
            _lru[key] = activeExisting;
            continue;
          }
          _lru.remove(key);
          updated = ComicTagCacheEntry._sanitized(
            tags: activeExisting.tags,
            fetchedAtMs: activeExisting.fetchedAtMs,
            pageCount: pageCount,
            favoriteCount: activeExisting.favoriteCount,
            tagsFetched: activeExisting.tagsFetched,
          );
          _lru[key] = updated;
        } else {
          final fallback = fallbackExistingById[workId];
          _lru.remove(key);
          if (fallback != null) {
            updated = ComicTagCacheEntry._sanitized(
              tags: fallback.tags,
              fetchedAtMs: fallback.fetchedAtMs,
              pageCount: fallback.pageCount != null && fallback.pageCount! > 0
                  ? fallback.pageCount
                  : pageCount,
              favoriteCount: fallback.favoriteCount,
              tagsFetched: fallback.tagsFetched,
            );
          } else {
            updated = ComicTagCacheEntry._sanitized(
              tags: const <String>[],
              fetchedAtMs: timestamp,
              pageCount: pageCount,
              tagsFetched: false,
            );
          }
          _lru[key] = updated;
        }
        mutatedWorkIds.add(workId);
        changed = true;
        if (_useSqlite) {
          _sqliteRowMeta[key] = (
            origin: origin,
            lastAccessAt: timestamp,
            negativeCrossMirrorChecked: false,
          );
          final tagsJson = _encodeTagsJson(updated);
          sqliteRows.add(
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
          );
        }
      }
      _clearNegativeCrossMirrorCheckForWorkIds(mutatedWorkIds);
      _evictOverflow();
      _inFlightMutatedWorkIds.addAll(mutatedWorkIds);
      _recordWorkMutations(mutatedWorkIds);
      try {
        if (_useSqlite) {
          if (sqliteRows.isNotEmpty) {
            await storage.upsertRecommendTagCacheRows(
              sqliteRows,
              maxEntries: maxEntries,
              maxBytes: maxBytes,
              forcePrune: false,
            );
            _dirty = false;
          }
        } else if (changed) {
          await _saveKvUnlocked();
          _dirty = false;
        }
      } finally {
        _inFlightMutatedWorkIds.removeAll(mutatedWorkIds);
        _recordWorkMutations(mutatedWorkIds);
      }
    });
  }

  /// Removes cached metadata for [workId] across all origins.
  Future<void> removeWork(int workId) {
    return _mutationQueue.run(() async {
      _syncDbBinding();
      if (workId <= 0) {
        return;
      }
      if (!_useSqlite && !_loaded) {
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
        _sqliteRowMeta.remove(key);
      }
      _inFlightMutatedWorkIds.add(workId);
      _recordWorkMutations(<int>[workId]);
      try {
        if (_useSqlite) {
          await storage.deleteRecommendTagCacheByWorkId(workId);
        } else if (toRemove.isNotEmpty) {
          await _saveKvUnlocked();
        }
        _dirty = false;
      } finally {
        _inFlightMutatedWorkIds.remove(workId);
        _recordWorkMutations(<int>[workId]);
      }
    });
  }

  /// Removes cached metadata for all positive [workIds] across all origins in
  /// one serialized queue turn and one SQLite/KV batch write.
  Future<void> removeWorks(Iterable<int> workIds) {
    return _mutationQueue.run(() async {
      _syncDbBinding();
      final uniqueIds = <int>{
        for (final workId in workIds)
          if (workId > 0) workId,
      };
      if (uniqueIds.isEmpty) {
        return;
      }
      if (!_useSqlite && !_loaded) {
        await _loadUnlocked();
      }
      if (_corruptDetected) {
        return;
      }
      final toRemove = <String>[];
      for (final key in _lru.keys) {
        final sep = key.lastIndexOf('\x00');
        if (sep < 0 || sep + 1 >= key.length) {
          continue;
        }
        final parsedId = int.tryParse(key.substring(sep + 1));
        if (parsedId != null && uniqueIds.contains(parsedId)) {
          toRemove.add(key);
        }
      }
      if (toRemove.isEmpty && !_useSqlite) {
        return;
      }
      for (final key in toRemove) {
        _lru.remove(key);
        _sqliteRowMeta.remove(key);
      }
      _inFlightMutatedWorkIds.addAll(uniqueIds);
      _recordWorkMutations(uniqueIds);
      try {
        if (_useSqlite) {
          await storage.deleteRecommendTagCacheByWorkIds(uniqueIds);
        } else if (toRemove.isNotEmpty) {
          await _saveKvUnlocked();
        }
        _dirty = false;
      } finally {
        _inFlightMutatedWorkIds.removeAll(uniqueIds);
        _recordWorkMutations(uniqueIds);
      }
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
      _sqliteRowMeta.remove(key);
    }
    if (keysToRemove.isNotEmpty) {
      _dirty = true;
    }
    return keysToRemove.length;
  }

  void _evictOverflow() {
    final limit = _hotCacheLimit;
    while (_lru.length > limit) {
      final evictedKey = _lru.keys.first;
      _lru.remove(evictedKey);
      _sqliteRowMeta.remove(evictedKey);
    }
  }

  Future<void> _loadUnlocked() async {
    _syncDbBinding();
    _loaded = true;
    _corruptDetected = false;
    if (_useSqlite) {
      final hasRows = await storage.hasAnyRecommendTagCacheRows();
      if (hasRows) {
        _dirty = false;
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
          final tagsFetchedRaw = payload['tf'];
          final pageCount = pageCountRaw is int && pageCountRaw > 0
              ? pageCountRaw
              : null;
          final favoriteCount = favoriteCountRaw is int && favoriteCountRaw >= 0
              ? favoriteCountRaw
              : null;
          final tagsFetched = tagsFetchedRaw is bool ? tagsFetchedRaw : true;
          restored[_entryKey(origin, workId)] = ComicTagCacheEntry(
            tags: tags,
            fetchedAtMs: fetchedAtRaw,
            pageCount: pageCount,
            favoriteCount: favoriteCount,
            tagsFetched: tagsFetched,
          );
        }
      }
      _corruptDetected = false;
      _dirty = skippedInvalid;
      if (importIntoSqlite && _useSqlite && restored.isNotEmpty) {
        final sqliteRows = <storage.RecommendTagCacheRow>[];
        for (final entry in restored.entries) {
          final sep = entry.key.indexOf('\x00');
          if (sep <= 0) continue;
          final origin = entry.key.substring(0, sep);
          final workId = int.tryParse(entry.key.substring(sep + 1));
          if (workId == null || workId <= 0) continue;
          final tagsJson = _encodeTagsJson(entry.value);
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
            forcePrune: true,
          );
        }
      }
      _lru
        ..clear()
        ..addAll(restored);
      _sqliteRowMeta.clear();
      if (_useSqlite) {
        for (final entry in _lru.entries) {
          final sep = entry.key.indexOf('\x00');
          if (sep <= 0) continue;
          _sqliteRowMeta[entry.key] = (
            origin: entry.key.substring(0, sep),
            lastAccessAt: entry.value.fetchedAtMs,
            negativeCrossMirrorChecked: false,
          );
        }
      }
      _evictOverflow();
      _recordGlobalMutation();
    } catch (_) {
      await _recoverTopLevelCorruptionUnlocked();
    }
  }

  Future<void> _recoverTopLevelCorruptionUnlocked() async {
    _lru.clear();
    _sqliteRowMeta.clear();
    _corruptDetected = false;
    _dirty = false;
    _recordGlobalMutation();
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
