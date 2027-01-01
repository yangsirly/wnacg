import 'dart:convert';

import 'package:flutter/foundation.dart' show compute, visibleForTesting;
import 'package:sqflite/sqflite.dart' show Database;
import 'package:wnacg/backend/storage.dart' as storage;
import 'package:wnacg/basic/serial_async_queue.dart';

import 'shelf_models.dart';

/// Existing SQLite `properties` KV key storing minimal non-sensitive local
/// shelf markers (`readLater`, optional local title snapshot while saved, and
/// custom `tags` keyed by comic ID).
const String labShelfMarkersPropertyKey = 'lab_shelf_markers_v1';

const int _schemaVersion = 1;
const int _largePayloadComputeThreshold = 128 * 1024;
const Set<String> _knownRootKeys = <String>{'v', 'items'};
const Set<String> _knownItemKeys = <String>{
  'rl',
  'la',
  't',
  'c',
  'tags',
  'n',
  'at',
};

/// Category of local KV marker payload corruption or incompatibility.
enum ShelfMarkerStorageErrorKind {
  /// Non-empty KV value is not valid JSON (e.g. truncated or garbled).
  corruptJson,

  /// JSON parsed but root structure is invalid or contains unrecognized fields.
  invalidStructure,

  /// Schema version `v` is unrecognized or newer than supported (`v != 1`).
  unsupportedVersion,

  /// Some entries inside `items` are malformed or contain unrecognized fields.
  partialCorruption,
}

/// Explicit exception raised when `lab_shelf_markers_v1` is corrupted,
/// partially corrupted, or uses an unsupported schema version.
///
/// Write operations throw this exception before modifying KV so existing user
/// data is never silently overwritten or cleared.
class ShelfMarkerStorageException implements Exception {
  final ShelfMarkerStorageErrorKind kind;
  final String detail;
  final Object? foundVersion;
  final int corruptedEntryCount;

  const ShelfMarkerStorageException({
    required this.kind,
    required this.detail,
    this.foundVersion,
    this.corruptedEntryCount = 0,
  });

  /// Concise Chinese message safe for UI SnackBars and warning banners.
  String get userMessage {
    switch (kind) {
      case ShelfMarkerStorageErrorKind.corruptJson:
        return '本地标记数据损坏，已保护原数据并阻止覆盖写入';
      case ShelfMarkerStorageErrorKind.invalidStructure:
        return '本地标记格式异常，已保护原数据并阻止覆盖写入';
      case ShelfMarkerStorageErrorKind.unsupportedVersion:
        final ver = foundVersion == null ? '' : '（v=$foundVersion）';
        return '本地标记版本不受支持$ver，已保护原数据并阻止覆盖写入';
      case ShelfMarkerStorageErrorKind.partialCorruption:
        final suffix = corruptedEntryCount > 0
            ? '（$corruptedEntryCount 条异常）'
            : '';
        return '本地标记存在部分损坏$suffix，已保护原数据并阻止覆盖写入';
    }
  }

  /// Shorter summary for the inline shelf warning banner.
  String get bannerTitle {
    switch (kind) {
      case ShelfMarkerStorageErrorKind.corruptJson:
        return '本地标记数据已损坏';
      case ShelfMarkerStorageErrorKind.invalidStructure:
        return '本地标记格式异常';
      case ShelfMarkerStorageErrorKind.unsupportedVersion:
        return '本地标记版本不受支持';
      case ShelfMarkerStorageErrorKind.partialCorruption:
        return '本地标记存在部分异常';
    }
  }

  @override
  String toString() => 'ShelfMarkerStorageException(${kind.name}): $detail';
}

/// Result of inspecting the raw KV marker payload without modifying it.
class ShelfMarkerInspection {
  /// Strictly valid markers recovered for read-only display.
  final Map<int, ShelfMarker> markers;

  /// Non-null whenever the raw KV payload has corruption or incompatibility
  /// that must block subsequent writes.
  final ShelfMarkerStorageException? issue;

  const ShelfMarkerInspection({required this.markers, required this.issue});

  bool get isHealthy => issue == null;
}

/// Minimal key-value interface backed by the app's existing `properties` table.
abstract class ShelfKvStore {
  Future<String> read(String key);
  Future<void> write(String key, String value);
}

/// Default KV implementation using `lib/backend/storage.dart`.
class StorageShelfKvStore implements ShelfKvStore {
  const StorageShelfKvStore();

  @override
  Future<String> read(String key) => storage.readProperty(key);

  @override
  Future<void> write(String key, String value) =>
      storage.writeProperty(key, value);
}

/// Result of a serialized "稍后再看" state mutation, retaining the previous
/// marker snapshot so UI can offer deterministic, race-safe undo.
class ShelfLaterMutationResult {
  final int comicId;
  final bool isLater;
  final ShelfMarker previousMarker;
  final ShelfMarker currentMarker;
  final Map<int, ShelfMarker> markers;

  const ShelfLaterMutationResult({
    required this.comicId,
    required this.isLater,
    required this.previousMarker,
    required this.currentMarker,
    required this.markers,
  });
}

/// Result of a serialized per-comic local note mutation, retaining the previous
/// marker snapshot so UI can offer deterministic, race-safe undo.
class ShelfNoteMutationResult {
  final int comicId;
  final String note;
  final ShelfMarker previousMarker;
  final ShelfMarker currentMarker;
  final Map<int, ShelfMarker> markers;

  const ShelfNoteMutationResult({
    required this.comicId,
    required this.note,
    required this.previousMarker,
    required this.currentMarker,
    required this.markers,
  });
}

/// Result of a serialized batch "稍后再看" mutation, retaining each touched
/// comic's previous marker snapshot so UI can offer deterministic, race-safe
/// batch undo without overwriting concurrent tag edits.
class ShelfBatchLaterMutationResult {
  final bool readLater;
  final Map<int, ShelfMarker> previousMarkers;
  final Map<int, ShelfMarker> markers;
  final int affectedCount;

  const ShelfBatchLaterMutationResult({
    required this.readLater,
    required this.previousMarkers,
    required this.markers,
    required this.affectedCount,
  });
}

/// Result of a serialized global custom-tag mutation across all shelf markers.
class ShelfGlobalTagMutationResult {
  final Map<int, ShelfMarker> markers;
  final int affectedCount;

  const ShelfGlobalTagMutationResult({
    required this.markers,
    required this.affectedCount,
  });
}

/// Manages local bookshelf markers inside the app's existing KV store.
///
/// All read-modify-write mutations are serialized through a FIFO queue to
/// prevent lost updates under rapid consecutive operations.
///
/// Before any write, the existing KV payload is strictly validated; corrupted,
/// partially corrupted, or unknown-version payloads raise
/// [ShelfMarkerStorageException] and are NEVER silently overwritten or cleared.
///
/// Only stores comic ID, `readLater` flag, `laterAddedAt` timestamp, optional
/// minimal local title snapshot while `readLater == true` (cleared immediately
/// on removal), custom tags, and marker timestamp. Never persists cover URLs,
/// host URLs, cookies, or account credentials.
class ShelfMarkerStore {
  final ShelfKvStore _kv;
  final int Function() _nowMs;

  final SerialAsyncQueue _mutationQueue = SerialAsyncQueue();
  int _lastLaterTimestamp = 0;

  String? _cachedRaw;
  Database? _cachedDb;
  Map<int, ShelfMarker>? _cachedMarkers;
  bool _cachedMarkersAreCanonical = false;
  int _debugParseCount = 0;

  ShelfMarkerStore({ShelfKvStore? kv, int Function()? nowMs})
    : _kv = kv ?? const StorageShelfKvStore(),
      _nowMs = nowMs ?? _defaultNowMs;

  static int _defaultNowMs() => DateTime.now().millisecondsSinceEpoch;

  @visibleForTesting
  int get debugParseCount => _debugParseCount;

  Database? _currentStorageDb() {
    if (_kv is! StorageShelfKvStore || !storage.isStorageReady) {
      return null;
    }
    try {
      return storage.db;
    } catch (_) {
      return null;
    }
  }

  void _clearCachedSnapshot() {
    _cachedRaw = null;
    _cachedDb = null;
    _cachedMarkers = null;
    _cachedMarkersAreCanonical = false;
  }

  int _computeLaterTimestampFloor(Map<int, ShelfMarker> current) {
    var floor = _lastLaterTimestamp;
    for (final marker in current.values) {
      if (marker.effectiveLaterAddedAt > floor) {
        floor = marker.effectiveLaterAddedAt;
      }
    }
    return floor;
  }

  int _advanceLaterTimestamp(int floor) {
    final now = _nowMs();
    final next = now > floor ? now : floor + 1;
    _lastLaterTimestamp = next;
    return next;
  }

  void _putOrRemoveMarker(
    Map<int, ShelfMarker> markers,
    int comicId,
    ShelfMarker marker,
  ) {
    if (marker.isEmpty) {
      markers.remove(comicId);
    } else {
      markers[comicId] = marker;
    }
  }

  ShelfMarker _applyReadLaterTransition(
    ShelfMarker existing, {
    required bool readLater,
    required int now,
    required int Function() allocateLaterAddedAt,
    String? titleSnapshot,
    String? coverSnapshot,
  }) {
    if (readLater) {
      final addedAt = existing.readLater && existing.effectiveLaterAddedAt > 0
          ? existing.effectiveLaterAddedAt
          : allocateLaterAddedAt();
      final candidateTitle = normalizeShelfTitleSnapshot(titleSnapshot);
      final resolvedTitle = candidateTitle.isNotEmpty
          ? candidateTitle
          : existing.titleSnapshot;
      final candidateCover = normalizeShelfCoverSnapshot(coverSnapshot);
      final resolvedCover = candidateCover.isNotEmpty
          ? candidateCover
          : existing.coverSnapshot;
      return existing.copyWith(
        readLater: true,
        laterAddedAt: addedAt,
        titleSnapshot: resolvedTitle,
        coverSnapshot: resolvedCover,
        updatedAt: now,
      );
    }
    // Removing clears later timestamp and title/cover snapshot while preserving
    // custom tags.
    return existing.copyWith(
      readLater: false,
      laterAddedAt: 0,
      titleSnapshot: '',
      coverSnapshot: '',
      updatedAt: now,
    );
  }

  /// Inspects raw KV payload and returns both readable valid markers and any
  /// corruption/version issue without modifying KV.
  ///
  /// Always reads KV so external writes and database swaps stay visible;
  /// reuses the cached immutable marker map only on an exact raw-string and
  /// database-handle match.
  Future<ShelfMarkerInspection> inspectMarkers() async {
    final currentDb = _currentStorageDb();
    final String raw;
    try {
      raw = await _kv.read(labShelfMarkersPropertyKey);
    } catch (_) {
      _clearCachedSnapshot();
      rethrow;
    }
    if (raw.trim().isEmpty) {
      _clearCachedSnapshot();
      return const ShelfMarkerInspection(
        markers: <int, ShelfMarker>{},
        issue: null,
      );
    }
    final cachedMarkers = _cachedMarkers;
    if (cachedMarkers != null &&
        raw == _cachedRaw &&
        identical(currentDb, _cachedDb)) {
      return ShelfMarkerInspection(markers: cachedMarkers, issue: null);
    }

    _debugParseCount++;
    final ShelfMarkerInspection inspection;
    if (raw.length >= _largePayloadComputeThreshold) {
      inspection = await compute(_inspectRawPayload, raw);
    } else {
      inspection = _inspectRawPayload(raw);
    }
    if (inspection.issue == null) {
      _cachedRaw = raw;
      _cachedDb = currentDb;
      _cachedMarkers = inspection.markers;
      _cachedMarkersAreCanonical = true;
    } else {
      _clearCachedSnapshot();
    }
    return inspection;
  }

  Future<Map<int, ShelfMarker>> _loadValidatedForWriteUnlocked() async {
    final inspection = await inspectMarkers();
    if (inspection.issue != null) {
      throw inspection.issue!;
    }
    return Map<int, ShelfMarker>.of(inspection.markers);
  }

  Future<Map<int, ShelfMarker>> _saveMarkersUnlocked(
    Map<int, ShelfMarker> markers,
  ) async {
    final currentDb = _currentStorageDb();
    final trustedMarkers = _cachedMarkersAreCanonical ? _cachedMarkers : null;
    final cleaned = <int, ShelfMarker>{};
    final serializedItems = <String, Object?>{};
    final sortedIds = markers.keys.toList()..sort();
    for (final comicId in sortedIds) {
      if (comicId < 0) continue;
      final marker = markers[comicId];
      if (marker == null || marker.isEmpty) continue;
      if (trustedMarkers != null &&
          identical(marker, trustedMarkers[comicId])) {
        cleaned[comicId] = marker;
        serializedItems['$comicId'] = marker.toCanonicalJson();
        continue;
      }
      final normalized = ShelfMarker(
        readLater: marker.readLater,
        tags: normalizeShelfTags(marker.tags),
        updatedAt: marker.updatedAt < 0 ? 0 : marker.updatedAt,
        laterAddedAt: !marker.readLater
            ? 0
            : (marker.laterAddedAt < 0 ? 0 : marker.laterAddedAt),
        titleSnapshot: !marker.readLater
            ? ''
            : normalizeShelfTitleSnapshot(marker.titleSnapshot),
        coverSnapshot: !marker.readLater
            ? ''
            : normalizeShelfCoverSnapshot(marker.coverSnapshot),
        note: normalizeShelfNote(marker.note),
      );
      if (normalized.isEmpty) continue;
      cleaned[comicId] = normalized;
      serializedItems['$comicId'] = normalized.toCanonicalJson();
    }

    if (serializedItems.isEmpty) {
      try {
        await _kv.write(labShelfMarkersPropertyKey, '');
      } catch (_) {
        _clearCachedSnapshot();
        rethrow;
      }
      _clearCachedSnapshot();
      return const <int, ShelfMarker>{};
    }

    final payloadMap = <String, Object?>{
      'v': _schemaVersion,
      'items': serializedItems,
    };
    final payload = _shouldOffloadEncode(cleaned)
        ? await compute(_encodeShelfMarkersPayload, payloadMap)
        : jsonEncode(payloadMap);
    try {
      await _kv.write(labShelfMarkersPropertyKey, payload);
    } catch (_) {
      _clearCachedSnapshot();
      rethrow;
    }
    final immutableCleaned = Map<int, ShelfMarker>.unmodifiable(cleaned);
    _cachedRaw = payload;
    _cachedDb = currentDb;
    _cachedMarkers = immutableCleaned;
    _cachedMarkersAreCanonical = true;
    return immutableCleaned;
  }

  Future<ShelfLaterMutationResult> _mutateSingleReadLater(
    int comicId, {
    required bool Function(ShelfMarker existing) resolveTarget,
    String? titleSnapshot,
    String? coverSnapshot,
  }) {
    return _mutationQueue.run(() async {
      final current = await _loadValidatedForWriteUnlocked();
      final existing = current[comicId] ?? ShelfMarker.empty;
      final target = resolveTarget(existing);
      final now = _nowMs();
      final next = _applyReadLaterTransition(
        existing,
        readLater: target,
        now: now,
        titleSnapshot: titleSnapshot,
        coverSnapshot: coverSnapshot,
        allocateLaterAddedAt: () =>
            _advanceLaterTimestamp(_computeLaterTimestampFloor(current)),
      );
      _putOrRemoveMarker(current, comicId, next);

      final saved = await _saveMarkersUnlocked(current);
      return ShelfLaterMutationResult(
        comicId: comicId,
        isLater: next.readLater,
        previousMarker: existing,
        currentMarker: saved[comicId] ?? ShelfMarker.empty,
        markers: saved,
      );
    });
  }

  Future<ShelfLaterMutationResult> setReadLaterDetailed(
    int comicId,
    bool readLater, {
    String? titleSnapshot,
    String? coverSnapshot,
  }) {
    return _mutateSingleReadLater(
      comicId,
      resolveTarget: (_) => readLater,
      titleSnapshot: titleSnapshot,
      coverSnapshot: coverSnapshot,
    );
  }

  Future<ShelfLaterMutationResult> toggleReadLater(
    int comicId, {
    String? titleSnapshot,
    String? coverSnapshot,
  }) {
    return _mutateSingleReadLater(
      comicId,
      resolveTarget: (existing) => !existing.readLater,
      titleSnapshot: titleSnapshot,
      coverSnapshot: coverSnapshot,
    );
  }

  /// Updates the cached cover URL snapshot for an existing "稍后再看" marker
  /// without changing its `laterAddedAt` ordering timestamp.
  Future<Map<int, ShelfMarker>> updateCoverSnapshot(
    int comicId,
    String coverUrl,
  ) {
    final normalized = normalizeShelfCoverSnapshot(coverUrl);
    return _mutationQueue.run(() async {
      final current = await _loadValidatedForWriteUnlocked();
      final existing = current[comicId];
      if (existing == null ||
          !existing.readLater ||
          normalized.isEmpty ||
          existing.coverSnapshot == normalized) {
        return Map<int, ShelfMarker>.unmodifiable(current);
      }
      current[comicId] = existing.copyWith(coverSnapshot: normalized);
      return _saveMarkersUnlocked(current);
    });
  }

  /// Reverts a previous "稍后再看" toggle/set mutation without overwriting any
  /// concurrent custom-tag edits made in the meantime.
  Future<Map<int, ShelfMarker>> undoLaterMutation(
    ShelfLaterMutationResult mutation,
  ) {
    return _mutationQueue.run(() async {
      final current = await _loadValidatedForWriteUnlocked();
      final latest = current[mutation.comicId] ?? ShelfMarker.empty;
      final prev = mutation.previousMarker;
      final restored = latest.copyWith(
        readLater: prev.readLater,
        laterAddedAt: prev.readLater ? prev.effectiveLaterAddedAt : 0,
        titleSnapshot: prev.readLater ? prev.titleSnapshot : '',
        coverSnapshot: prev.readLater ? prev.coverSnapshot : '',
        updatedAt: _nowMs(),
      );
      if (restored.isEmpty) {
        current.remove(mutation.comicId);
      } else {
        current[mutation.comicId] = restored;
      }
      return _saveMarkersUnlocked(current);
    });
  }

  Future<Map<int, ShelfMarker>> setReadLater(
    int comicId,
    bool readLater, {
    String? titleSnapshot,
    String? coverSnapshot,
  }) async {
    final result = await setReadLaterDetailed(
      comicId,
      readLater,
      titleSnapshot: titleSnapshot,
      coverSnapshot: coverSnapshot,
    );
    return result.markers;
  }

  Future<Map<int, ShelfMarker>> setTags(int comicId, Iterable<String> tags) {
    return _mutationQueue.run(() async {
      final current = await _loadValidatedForWriteUnlocked();
      final existing = current[comicId] ?? ShelfMarker.empty;
      final next = existing.copyWith(
        tags: normalizeShelfTags(tags),
        updatedAt: _nowMs(),
      );
      if (next.isEmpty) {
        current.remove(comicId);
      } else {
        current[comicId] = next;
      }
      return _saveMarkersUnlocked(current);
    });
  }

  /// Sets or clears the per-comic local note and returns previous state for
  /// deterministic undo without overwriting concurrent tag/readLater edits.
  Future<ShelfNoteMutationResult> setNote(int comicId, String? note) {
    return _mutationQueue.run(() async {
      final current = await _loadValidatedForWriteUnlocked();
      final existing = current[comicId] ?? ShelfMarker.empty;
      final normalizedNote = normalizeShelfNote(note);
      final next = existing.copyWith(note: normalizedNote, updatedAt: _nowMs());
      if (next.isEmpty) {
        current.remove(comicId);
      } else {
        current[comicId] = next;
      }
      final saved = await _saveMarkersUnlocked(current);
      return ShelfNoteMutationResult(
        comicId: comicId,
        note: normalizedNote,
        previousMarker: existing,
        currentMarker: saved[comicId] ?? ShelfMarker.empty,
        markers: saved,
      );
    });
  }

  /// Reverts a previous note mutation without overwriting concurrent
  /// read-later or tag edits.
  Future<Map<int, ShelfMarker>> undoNoteMutation(
    ShelfNoteMutationResult mutation,
  ) {
    return _mutationQueue.run(() async {
      final current = await _loadValidatedForWriteUnlocked();
      final latest = current[mutation.comicId] ?? ShelfMarker.empty;
      final restored = latest.copyWith(
        note: mutation.previousMarker.note,
        updatedAt: _nowMs(),
      );
      if (restored.isEmpty) {
        current.remove(mutation.comicId);
      } else {
        current[mutation.comicId] = restored;
      }
      return _saveMarkersUnlocked(current);
    });
  }

  Future<Map<int, ShelfMarker>> removeMarker(int comicId) {
    return _mutationQueue.run(() async {
      final current = await _loadValidatedForWriteUnlocked();
      current.remove(comicId);
      return _saveMarkersUnlocked(current);
    });
  }

  /// Clears only the "稍后再看" flag and title snapshot from all entries while
  /// preserving custom tags. Refuses to overwrite damaged or unknown-version KV.
  Future<Map<int, ShelfMarker>> clearAllReadLater() {
    return _mutationQueue.run(() async {
      final current = await _loadValidatedForWriteUnlocked();
      final now = _nowMs();
      final next = <int, ShelfMarker>{};
      for (final entry in current.entries) {
        final updated = entry.value.copyWith(
          readLater: false,
          laterAddedAt: 0,
          titleSnapshot: '',
          coverSnapshot: '',
          updatedAt: now,
        );
        if (updated.isNotEmpty) {
          next[entry.key] = updated;
        }
      }
      return _saveMarkersUnlocked(next);
    });
  }

  /// Clears all local shelf markers when KV is healthy. Refuses to silently
  /// wipe corrupted, partially corrupted, or unsupported-version KV data.
  Future<Map<int, ShelfMarker>> clearAllMarkers() {
    return _mutationQueue.run(() async {
      await _loadValidatedForWriteUnlocked();
      try {
        await _kv.write(labShelfMarkersPropertyKey, '');
      } catch (_) {
        _clearCachedSnapshot();
        rethrow;
      }
      _clearCachedSnapshot();
      return const <int, ShelfMarker>{};
    });
  }

  /// Sets the "稍后再看" flag for multiple comics in a single serialized
  /// read-validate-write transaction. Preserves existing custom tags on each
  /// comic and refuses to overwrite corrupted or unsupported-version KV data.
  Future<ShelfBatchLaterMutationResult> setReadLaterBatch(
    Iterable<int> comicIds,
    bool readLater, {
    Map<int, String> titleSnapshots = const <int, String>{},
    Map<int, String> coverSnapshots = const <int, String>{},
  }) {
    return _mutationQueue.run(() async {
      final current = await _loadValidatedForWriteUnlocked();
      final uniqueIds = <int>[];
      final seen = <int>{};
      for (final id in comicIds) {
        if (id >= 0 && seen.add(id)) {
          uniqueIds.add(id);
        }
      }
      if (uniqueIds.isEmpty) {
        return ShelfBatchLaterMutationResult(
          readLater: readLater,
          previousMarkers: const <int, ShelfMarker>{},
          markers: Map<int, ShelfMarker>.unmodifiable(current),
          affectedCount: 0,
        );
      }

      final now = _nowMs();
      final previousMarkers = <int, ShelfMarker>{};
      var affectedCount = 0;
      var timestampFloor = readLater
          ? _computeLaterTimestampFloor(current)
          : _lastLaterTimestamp;

      for (final comicId in uniqueIds) {
        final existing = current[comicId] ?? ShelfMarker.empty;
        previousMarkers[comicId] = existing;
        if (existing.readLater != readLater) {
          affectedCount++;
        }

        final next = _applyReadLaterTransition(
          existing,
          readLater: readLater,
          now: now,
          titleSnapshot: titleSnapshots[comicId],
          coverSnapshot: coverSnapshots[comicId],
          allocateLaterAddedAt: () {
            timestampFloor = _advanceLaterTimestamp(timestampFloor);
            return timestampFloor;
          },
        );
        _putOrRemoveMarker(current, comicId, next);
      }

      final saved = await _saveMarkersUnlocked(current);
      return ShelfBatchLaterMutationResult(
        readLater: readLater,
        previousMarkers: Map<int, ShelfMarker>.unmodifiable(previousMarkers),
        markers: saved,
        affectedCount: affectedCount,
      );
    });
  }

  /// Reverts a previous batch "稍后再看" mutation in a single serialized write
  /// without overwriting any concurrent custom-tag edits made in the meantime.
  Future<Map<int, ShelfMarker>> undoBatchLaterMutation(
    ShelfBatchLaterMutationResult mutation,
  ) {
    return _mutationQueue.run(() async {
      final current = await _loadValidatedForWriteUnlocked();
      if (mutation.previousMarkers.isEmpty) {
        return current;
      }
      final now = _nowMs();
      for (final entry in mutation.previousMarkers.entries) {
        final comicId = entry.key;
        if (comicId < 0) continue;
        final latest = current[comicId] ?? ShelfMarker.empty;
        final prev = entry.value;
        final restored = latest.copyWith(
          readLater: prev.readLater,
          laterAddedAt: prev.readLater ? prev.effectiveLaterAddedAt : 0,
          titleSnapshot: prev.readLater ? prev.titleSnapshot : '',
          coverSnapshot: prev.readLater ? prev.coverSnapshot : '',
          updatedAt: now,
        );
        if (restored.isEmpty) {
          current.remove(comicId);
        } else {
          current[comicId] = restored;
        }
      }
      return _saveMarkersUnlocked(current);
    });
  }

  /// Adds and/or removes custom tags across multiple comics in a single
  /// serialized read-validate-write transaction while preserving untouched
  /// existing tags and read-later state on every comic.
  Future<Map<int, ShelfMarker>> updateTagsBatch(
    Iterable<int> comicIds, {
    Iterable<String> addTags = const <String>[],
    Iterable<String> removeTags = const <String>[],
  }) {
    return _mutationQueue.run(() async {
      final current = await _loadValidatedForWriteUnlocked();
      final uniqueIds = <int>[];
      final seen = <int>{};
      for (final id in comicIds) {
        if (id >= 0 && seen.add(id)) {
          uniqueIds.add(id);
        }
      }
      final normalizedAdd = normalizeShelfTags(addTags);
      final normalizedRemoveKeys = normalizeShelfTags(
        removeTags,
      ).map((tag) => tag.toLowerCase()).toSet();
      if (uniqueIds.isEmpty ||
          (normalizedAdd.isEmpty && normalizedRemoveKeys.isEmpty)) {
        return current;
      }

      final now = _nowMs();
      for (final comicId in uniqueIds) {
        final existing = current[comicId] ?? ShelfMarker.empty;
        final keptTags = existing.tags
            .where((tag) => !normalizedRemoveKeys.contains(tag.toLowerCase()))
            .toList(growable: true);
        keptTags.addAll(normalizedAdd);
        final mergedTags = normalizeShelfTags(keptTags);
        final next = existing.copyWith(tags: mergedTags, updatedAt: now);
        if (next.isEmpty) {
          current.remove(comicId);
        } else {
          current[comicId] = next;
        }
      }
      return _saveMarkersUnlocked(current);
    });
  }

  /// Removes local markers for multiple comics in a single serialized
  /// read-validate-write transaction.
  Future<Map<int, ShelfMarker>> removeMarkersBatch(Iterable<int> comicIds) {
    return _mutationQueue.run(() async {
      final current = await _loadValidatedForWriteUnlocked();
      var removedAny = false;
      for (final id in comicIds) {
        if (id >= 0 && current.remove(id) != null) {
          removedAny = true;
        }
      }
      if (!removedAny) {
        return current;
      }
      return _saveMarkersUnlocked(current);
    });
  }

  Future<ShelfGlobalTagMutationResult> _mutateGlobalTag({
    required ({String matchKey, String? replacementTag, bool shortCircuitNoOp})
    Function()
    prepare,
  }) {
    return _mutationQueue.run(() async {
      final current = await _loadValidatedForWriteUnlocked();
      final spec = prepare();
      if (spec.shortCircuitNoOp) {
        return ShelfGlobalTagMutationResult(
          markers: Map<int, ShelfMarker>.unmodifiable(current),
          affectedCount: 0,
        );
      }

      final now = _nowMs();
      var affectedCount = 0;
      final ids = current.keys.toList(growable: false);
      for (final comicId in ids) {
        final existing = current[comicId];
        if (existing == null || existing.tags.isEmpty) {
          continue;
        }
        var matched = false;
        final updatedTags = <String>[];
        for (final tag in existing.tags) {
          if (tag.toLowerCase() == spec.matchKey) {
            matched = true;
            if (spec.replacementTag != null) {
              updatedTags.add(spec.replacementTag!);
            }
          } else {
            updatedTags.add(tag);
          }
        }
        if (!matched) {
          continue;
        }
        final nextTags = spec.replacementTag != null
            ? normalizeShelfTags(updatedTags)
            : updatedTags;
        final next = existing.copyWith(tags: nextTags, updatedAt: now);
        _putOrRemoveMarker(current, comicId, next);
        affectedCount++;
      }

      if (affectedCount == 0) {
        return ShelfGlobalTagMutationResult(
          markers: Map<int, ShelfMarker>.unmodifiable(current),
          affectedCount: 0,
        );
      }
      final saved = await _saveMarkersUnlocked(current);
      return ShelfGlobalTagMutationResult(
        markers: saved,
        affectedCount: affectedCount,
      );
    });
  }

  /// Atomically renames a custom tag across every comic in `lab_shelf_markers_v1`.
  ///
  /// Matching is case-insensitive; collisions with an existing tag on the same
  /// comic are deduplicated case-insensitively while preserving `readLater` and
  /// all untouched tags.
  Future<ShelfGlobalTagMutationResult> renameTagGlobally(
    String oldTag,
    String newTag,
  ) {
    return _mutateGlobalTag(
      prepare: () {
        final normalizedOld = normalizeShelfTag(oldTag);
        final normalizedNew = normalizeShelfTag(newTag);
        if (normalizedOld == null || normalizedNew == null) {
          throw const FormatException('标签名称不能为空');
        }
        final oldKey = normalizedOld.toLowerCase();
        final newKey = normalizedNew.toLowerCase();
        return (
          matchKey: oldKey,
          replacementTag: normalizedNew,
          shortCircuitNoOp: oldKey == newKey && normalizedOld == normalizedNew,
        );
      },
    );
  }

  /// Atomically merges [sourceTag] into [targetTag] across all comics in one
  /// serialized write transaction, removing [sourceTag] and deduplicating
  /// case-insensitive collisions while preserving `readLater` and other tags.
  Future<ShelfGlobalTagMutationResult> mergeTags(
    String sourceTag,
    String targetTag,
  ) {
    return _mutateGlobalTag(
      prepare: () {
        final normalizedSource = normalizeShelfTag(sourceTag);
        final normalizedTarget = normalizeShelfTag(targetTag);
        if (normalizedSource == null || normalizedTarget == null) {
          throw const FormatException('标签名称不能为空');
        }
        final sourceKey = normalizedSource.toLowerCase();
        final targetKey = normalizedTarget.toLowerCase();
        if (sourceKey == targetKey) {
          throw const FormatException('源标签和目标标签不能相同');
        }
        return (
          matchKey: sourceKey,
          replacementTag: normalizedTarget,
          shortCircuitNoOp: false,
        );
      },
    );
  }

  /// Atomically removes [tag] (case-insensitively) from every comic in one
  /// serialized write transaction while preserving other tags and `readLater`.
  Future<ShelfGlobalTagMutationResult> deleteTagGlobally(String tag) {
    return _mutateGlobalTag(
      prepare: () {
        final normalized = normalizeShelfTag(tag);
        if (normalized == null) {
          throw const FormatException('标签名称不能为空');
        }
        return (
          matchKey: normalized.toLowerCase(),
          replacementTag: null,
          shortCircuitNoOp: false,
        );
      },
    );
  }
}

/// Pure top-level JSON encoder used with `compute()` for large payloads.
String _encodeShelfMarkersPayload(Map<String, Object?> data) =>
    jsonEncode(data);

bool _shouldOffloadEncode(Map<int, ShelfMarker> markers) {
  var estimatedBytes = 24;
  for (final marker in markers.values) {
    estimatedBytes +=
        48 +
        marker.titleSnapshot.length * 2 +
        marker.coverSnapshot.length * 2 +
        marker.note.length * 2 +
        marker.tags.length * 24;
    if (estimatedBytes >= _largePayloadComputeThreshold) {
      return true;
    }
  }
  return false;
}

ShelfMarkerInspection _inspectRawPayload(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) {
    return const ShelfMarkerInspection(
      markers: <int, ShelfMarker>{},
      issue: null,
    );
  }

  final Object? decoded;
  try {
    decoded = jsonDecode(trimmed);
  } catch (error) {
    return ShelfMarkerInspection(
      markers: const <int, ShelfMarker>{},
      issue: ShelfMarkerStorageException(
        kind: ShelfMarkerStorageErrorKind.corruptJson,
        detail: 'JSON decode failed: $error',
      ),
    );
  }

  if (decoded is! Map) {
    return ShelfMarkerInspection(
      markers: const <int, ShelfMarker>{},
      issue: ShelfMarkerStorageException(
        kind: ShelfMarkerStorageErrorKind.invalidStructure,
        detail:
            'Root JSON value must be an object, got ${decoded.runtimeType}.',
      ),
    );
  }

  // Check schema version first (allow legacy payloads without `v` if structure
  // is otherwise valid, reject any explicit `v != 1`).
  if (decoded.containsKey('v')) {
    final rawVersion = decoded['v'];
    if (rawVersion is! int || rawVersion != _schemaVersion) {
      return ShelfMarkerInspection(
        markers: const <int, ShelfMarker>{},
        issue: ShelfMarkerStorageException(
          kind: ShelfMarkerStorageErrorKind.unsupportedVersion,
          detail: 'Unsupported shelf marker schema version: $rawVersion.',
          foundVersion: rawVersion,
        ),
      );
    }
  }

  // Reject unrecognized root keys that would be lost if rewritten.
  for (final key in decoded.keys) {
    if (key is! String || !_knownRootKeys.contains(key)) {
      return ShelfMarkerInspection(
        markers: const <int, ShelfMarker>{},
        issue: ShelfMarkerStorageException(
          kind: ShelfMarkerStorageErrorKind.invalidStructure,
          detail: 'Unrecognized root key "$key".',
        ),
      );
    }
  }

  if (!decoded.containsKey('items') || decoded['items'] is! Map) {
    return const ShelfMarkerInspection(
      markers: <int, ShelfMarker>{},
      issue: ShelfMarkerStorageException(
        kind: ShelfMarkerStorageErrorKind.invalidStructure,
        detail: 'Missing or non-object "items" field.',
      ),
    );
  }

  final itemsRaw = decoded['items'] as Map;
  final validMarkers = <int, ShelfMarker>{};
  var corruptedEntries = 0;
  String? firstCorruptDetail;

  void recordCorrupt(String detail) {
    corruptedEntries++;
    firstCorruptDetail ??= detail;
  }

  for (final entry in itemsRaw.entries) {
    final keyStr = entry.key is String ? (entry.key as String).trim() : '';
    final comicId = int.tryParse(keyStr);
    if (entry.key is! String || comicId == null || comicId < 0) {
      recordCorrupt('Invalid comic ID key "${entry.key}".');
      continue;
    }

    final value = entry.value;
    if (value is! Map) {
      recordCorrupt(
        'Marker for comic $comicId is not an object (${value.runtimeType}).',
      );
      continue;
    }

    final validationError = _validateItemMap(comicId, value);
    if (validationError != null) {
      recordCorrupt(validationError);
      continue;
    }

    final map = value is Map<String, Object?>
        ? value
        : value.map<String, Object?>(
            (k, v) => MapEntry<String, Object?>('$k', v),
          );
    final marker = ShelfMarker.fromJson(map);
    if (marker.isNotEmpty) {
      validMarkers[comicId] = marker;
    }
  }

  if (corruptedEntries > 0) {
    return ShelfMarkerInspection(
      markers: Map<int, ShelfMarker>.unmodifiable(validMarkers),
      issue: ShelfMarkerStorageException(
        kind: ShelfMarkerStorageErrorKind.partialCorruption,
        detail: firstCorruptDetail ?? 'Partial corruption in shelf items.',
        corruptedEntryCount: corruptedEntries,
      ),
    );
  }

  return ShelfMarkerInspection(
    markers: Map<int, ShelfMarker>.unmodifiable(validMarkers),
    issue: null,
  );
}

String? _validateItemMap(int comicId, Map<dynamic, dynamic> value) {
  for (final rawKey in value.keys) {
    if (rawKey is! String || !_knownItemKeys.contains(rawKey)) {
      return 'Comic $comicId contains unrecognized field "$rawKey".';
    }
  }

  if (value.containsKey('rl') && value['rl'] is! bool) {
    return 'Comic $comicId has non-boolean "rl".';
  }
  if (value.containsKey('t') && value['t'] is! String) {
    return 'Comic $comicId has non-string "t".';
  }
  if (value.containsKey('c')) {
    final rawCover = value['c'];
    if (rawCover is! String || rawCover.length > maxShelfCoverSnapshotLength) {
      return 'Comic $comicId has invalid "c".';
    }
  }
  if (value.containsKey('n')) {
    final rawNote = value['n'];
    if (rawNote is! String || rawNote.length > maxShelfNoteLength) {
      return 'Comic $comicId has invalid "n".';
    }
  }
  if (value.containsKey('at')) {
    final at = value['at'];
    if (at is! int || at < 0) {
      return 'Comic $comicId has invalid "at".';
    }
  }
  if (value.containsKey('la')) {
    final la = value['la'];
    if (la is! int || la < 0) {
      return 'Comic $comicId has invalid "la".';
    }
  }
  if (value.containsKey('tags')) {
    final rawTags = value['tags'];
    if (rawTags is! List) {
      return 'Comic $comicId has non-list "tags".';
    }
    for (final tag in rawTags) {
      if (tag is! String) {
        return 'Comic $comicId has non-string element in "tags".';
      }
    }
  }
  return null;
}
