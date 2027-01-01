import 'dart:convert';

import 'package:flutter/foundation.dart'
    show ValueListenable, ValueNotifier, visibleForTesting;
import 'package:wnacg/basic/serial_async_queue.dart';

import '../../backend/storage.dart' as backend;
import 'reading_list_codec.dart';
import 'reading_list_entry.dart';

export 'reading_list_entry.dart';

/// An immutable snapshot of a locally saved reading list.
class SavedReadingList {
  SavedReadingList({
    required this.id,
    required this.name,
    required List<SharedWork> works,
    List<ReadingListWorkEntry>? items,
    this.batchMeta,
  }) : works = List<SharedWork>.unmodifiable(works),
       items = List<ReadingListWorkEntry>.unmodifiable(
         items ??
             works.map((w) => ReadingListWorkEntry(id: w.id, title: w.title)),
       );

  final String id;
  final String name;
  final List<SharedWork> works;
  final List<ReadingListWorkEntry> items;
  final ReadingListBatchMeta? batchMeta;
}

/// Result of reading saved work IDs for cross-round discovery dedup.
class ReadingListSavedIdsSnapshot {
  const ReadingListSavedIdsSnapshot({required this.ids, this.warning});

  final Set<int> ids;
  final String? warning;
}

/// Persistent local store for saved reading lists.
///
/// Every operation is serialized globally and shares one scoped kv entry.
class ReadingListStore {
  ReadingListStore({
    Future<String?> Function(String key)? read,
    Future<void> Function(String key, String value)? write,
  }) : _read = read ?? _defaultRead,
       _write = write ?? _defaultWrite;

  static const String storageKey = 'lab_shared_reading_lists_v1';
  static const String metaStorageKey = 'lab_shared_reading_lists_meta_v1';
  static const String recommendedListName = '推荐保存';
  static const int maxSavedLists = 100;
  static const int maxTotalWorks = 10000;
  static const int maxStoredChars = 256 * 1024;
  static const int maxMetaStoredChars = 512 * 1024;
  static const int maxNameLength = 80;

  static final ReadingListStore instance = ReadingListStore();

  static final SerialAsyncQueue _queue = SerialAsyncQueue();
  static int _idCounter = 0;
  static final RegExp _controlChars = RegExp(r'[\x00-\x1F\x7F]');

  final Future<String?> Function(String key) _read;
  final Future<void> Function(String key, String value) _write;

  bool _hasCachedEntries = false;
  String _cachedEntriesRaw = '';
  List<_StoredList> _cachedEntries = const <_StoredList>[];
  int _entriesGeneration = 0;

  bool _hasCachedMeta = false;
  String _cachedMetaRaw = '';
  _MetaState _cachedMetaState = const _MetaState(data: _MetaData.empty);
  int _metaGeneration = 0;

  List<SavedReadingList>? _cachedHydratedLists;
  int _hydratedEntriesGen = -1;
  int _hydratedMetaGen = -1;

  final Map<String, ReadingListSavedIdsSnapshot> _cachedSavedIdsByHost =
      <String, ReadingListSavedIdsSnapshot>{};
  int _savedIdsEntriesGen = -1;
  int _savedIdsMetaGen = -1;

  final ValueNotifier<int> _revision = ValueNotifier<int>(0);
  int _decodeCallCount = 0;

  /// Monotonically increasing revision counter that notifies listeners after
  /// any successful mutation to saved reading lists.
  ValueListenable<int> get revisionListenable => _revision;

  /// Current mutation revision number.
  int get revision => _revision.value;

  void _bumpRevision() {
    _revision.value++;
  }

  /// Number of `decodeReadingList()` invocations performed by this store
  /// instance during primary payload reads.
  @visibleForTesting
  int get decodeCallCountForTest => _decodeCallCount;

  void _invalidateDerivedCaches() {
    _cachedHydratedLists = null;
    _cachedSavedIdsByHost.clear();
  }

  void _updateEntriesCache(String raw, List<_StoredList> entries) {
    _hasCachedEntries = true;
    _cachedEntriesRaw = raw;
    _cachedEntries = entries;
    _entriesGeneration++;
    _invalidateDerivedCaches();
  }

  void _updateMetaCache(String raw, _MetaState state) {
    _hasCachedMeta = true;
    _cachedMetaRaw = raw;
    _cachedMetaState = state;
    _metaGeneration++;
    _invalidateDerivedCaches();
  }

  void _clearMetaCache() {
    _hasCachedMeta = false;
    _cachedMetaRaw = '';
    _cachedMetaState = const _MetaState(data: _MetaData.empty);
    _metaGeneration++;
    _invalidateDerivedCaches();
  }

  static Future<String?> _defaultRead(String key) async {
    return await backend.readProperty(key);
  }

  static Future<void> _defaultWrite(String key, String value) async {
    await Future<void>.sync(() => backend.writeProperty(key, value));
  }

  /// Loads all saved lists, throwing [FormatException] on corrupt or oversized data.
  Future<List<SavedReadingList>> load() {
    return _queue.run(() async {
      final results = await Future.wait<Object>(<Future<Object>>[
        _readEntries(),
        _readMetaSafe(),
      ]);
      final entries = results[0] as List<_StoredList>;
      final metaState = results[1] as _MetaState;
      if (_hasCachedEntries &&
          _hasCachedMeta &&
          _cachedHydratedLists != null &&
          _hydratedEntriesGen == _entriesGeneration &&
          _hydratedMetaGen == _metaGeneration) {
        return _cachedHydratedLists!;
      }
      final hydrated = List<SavedReadingList>.unmodifiable(
        entries.map((entry) => _hydrateEntry(entry, metaState.data)),
      );
      if (_hasCachedEntries && _hasCachedMeta) {
        _cachedHydratedLists = hydrated;
        _hydratedEntriesGen = _entriesGeneration;
        _hydratedMetaGen = _metaGeneration;
      }
      return hydrated;
    });
  }

  /// Loads deduplicated work IDs from all saved lists for discovery filtering.
  ///
  /// Throws [FormatException] if the primary list store is corrupt so callers
  /// never silently drop existing results or dedup state.
  Future<ReadingListSavedIdsSnapshot> loadSavedWorkIds({String? sourceHost}) {
    return _queue.run(() async {
      final entriesFuture = _readEntries();
      final metaStateFuture = _readMetaSafe();
      final results = await Future.wait<Object>(<Future<Object>>[
        entriesFuture,
        metaStateFuture,
      ]);
      final entries = results[0] as List<_StoredList>;
      final metaState = results[1] as _MetaState;
      final host = canonicalizeReadingListHost(sourceHost);
      final canCache = _hasCachedEntries && _hasCachedMeta;
      if (canCache &&
          _savedIdsEntriesGen == _entriesGeneration &&
          _savedIdsMetaGen == _metaGeneration) {
        final cached = _cachedSavedIdsByHost[host];
        if (cached != null) {
          return cached;
        }
      }
      final ids = <int>{};
      for (final entry in entries) {
        final listMeta = metaState.data.worksByListId[entry.id];
        for (final work in entry.works) {
          if (work.id <= 0) {
            continue;
          }
          if (host.isNotEmpty) {
            var effectiveHost = work.sourceHost;
            if (effectiveHost.isEmpty && listMeta != null) {
              final itemMeta =
                  listMeta[work.compositeKey] ?? listMeta['${work.id}'];
              if (itemMeta is Map && itemMeta['h'] is String) {
                effectiveHost = itemMeta['h'] as String;
              }
            }
            if (!readingListHostsCompatible(effectiveHost, host)) {
              continue;
            }
          }
          ids.add(work.id);
        }
      }
      final snapshot = ReadingListSavedIdsSnapshot(
        ids: Set<int>.unmodifiable(ids),
        warning: metaState.warning,
      );
      if (canCache) {
        if (_savedIdsEntriesGen != _entriesGeneration ||
            _savedIdsMetaGen != _metaGeneration) {
          _cachedSavedIdsByHost.clear();
          _savedIdsEntriesGen = _entriesGeneration;
          _savedIdsMetaGen = _metaGeneration;
        }
        _cachedSavedIdsByHost[host] = snapshot;
      }
      return snapshot;
    });
  }

  /// Appends and deduplicates [entries] into the named local list (defaults to
  /// [recommendedListName]) without overwriting existing items or other lists.
  ///
  /// Duplicates merge to keep the more complete record (cover, title, host,
  /// page count, tags, listed date, earliest saved timestamp).
  Future<ReadingListSaveResult<SavedReadingList>> saveEntries(
    List<ReadingListWorkEntry> entries, {
    String? name,
    String sourceKind = 'recommend',
    String? batchLabel,
    int? savedAtMs,
  }) async {
    if (entries.isEmpty) {
      throw const FormatException('没有可保存的作品');
    }
    final incomingSnapshot = List<ReadingListWorkEntry>.of(entries);
    final resolvedName = _normalizeName(name ?? recommendedListName);
    final nowMs = savedAtMs ?? DateTime.now().millisecondsSinceEpoch;
    final cleanBatchLabel = (batchLabel ?? '').trim();

    return _queue.run(() async {
      final storedLists = await _readEntries();
      final metaState = await _readMetaSafe();
      final existingIndex = storedLists.indexWhere(
        (entry) => entry.name == resolvedName,
      );

      final _StoredList? existingList = existingIndex >= 0
          ? storedLists[existingIndex]
          : null;
      final existingItems = existingList != null
          ? List<ReadingListWorkEntry>.of(
              _hydrateEntry(existingList, metaState.data).items,
            )
          : <ReadingListWorkEntry>[];

      final mergedItems = <ReadingListWorkEntry>[...existingItems];
      final indexByKey = <String, int>{};
      final indicesById = <int, List<int>>{};
      for (var i = 0; i < mergedItems.length; i++) {
        final item = mergedItems[i];
        indexByKey[item.compositeKey] = i;
        indicesById.putIfAbsent(item.id, () => <int>[]).add(i);
      }

      var addedCount = 0;
      var duplicateCount = 0;
      final seenIncoming = <String>{};

      for (final rawItem in incomingSnapshot) {
        final item = rawItem.savedAtMs > 0
            ? rawItem
            : ReadingListWorkEntry(
                id: rawItem.id,
                title: rawItem.title,
                cover: rawItem.cover,
                sourceHost: rawItem.sourceHost,
                savedAtMs: nowMs,
                pageCount: rawItem.pageCount,
                tags: rawItem.tags,
                listedDate: rawItem.listedDate,
                batchLabel: rawItem.batchLabel.isNotEmpty
                    ? rawItem.batchLabel
                    : cleanBatchLabel,
              );
        final key = item.compositeKey;
        if (!seenIncoming.add(key)) {
          duplicateCount++;
          continue;
        }
        int? matchIndex = indexByKey[key];
        if (matchIndex == null) {
          final candidates = indicesById[item.id];
          if (candidates != null) {
            for (final candidateIdx in candidates) {
              if (readingListHostsCompatible(
                mergedItems[candidateIdx].sourceHost,
                item.sourceHost,
              )) {
                matchIndex = candidateIdx;
                break;
              }
            }
          }
        }
        if (matchIndex != null) {
          mergedItems[matchIndex] = mergedItems[matchIndex].mergeWith(item);
          duplicateCount++;
        } else {
          final nextIdx = mergedItems.length;
          mergedItems.add(item);
          indexByKey[key] = nextIdx;
          indicesById.putIfAbsent(item.id, () => <int>[]).add(nextIdx);
          addedCount++;
        }
      }

      final sharedWorks = <SharedWork>[
        for (final item in mergedItems) item.toSharedWork(),
      ];
      final encodedResult = encodeReadingListWithNormalizedWorks(sharedWorks);
      final normalizedWorks = encodedResult.works;
      if (normalizedWorks.isEmpty) {
        throw const FormatException('阅读列表不能为空');
      }

      if (existingList == null && storedLists.length >= maxSavedLists) {
        throw const FormatException('保存的阅读列表数量已达上限');
      }
      _assertTotalWorksCap(
        storedLists,
        normalizedWorks.length,
        excludeIndex: existingIndex,
      );

      final batchMeta = ReadingListBatchMeta(
        savedAtMs: nowMs,
        sourceKind: sourceKind,
        batchLabel: cleanBatchLabel,
      );
      final persisted = await _persistListUpdate(
        entries: storedLists,
        listIndex: existingIndex,
        id: existingList?.id ?? _newId(storedLists),
        name: resolvedName,
        items: mergedItems,
        metaState: metaState,
        batchMeta: batchMeta,
        encodedResult: encodedResult,
        catchMetaErrors: true,
      );
      return ReadingListSaveResult<SavedReadingList>(
        list: persisted.list,
        addedCount: addedCount,
        duplicateCount: duplicateCount,
        metaPersisted: persisted.metaPersisted,
        metaError: persisted.metaError,
      );
    });
  }

  /// Saves a normalized copy of [works].
  ///
  /// Re-saving the same works returns the existing list (and renames it when a
  /// different explicit [name] is given) instead of creating a duplicate.
  Future<SavedReadingList> save(List<SharedWork> works, {String? name}) async {
    if (works.isEmpty) {
      throw const FormatException('阅读列表不能为空');
    }
    if (works.length > maxSharedWorks) {
      throw const FormatException('阅读列表内容过多');
    }
    final snapshot = List<SharedWork>.of(works);

    return _queue.run(() async {
      final encodedResult = encodeReadingListWithNormalizedWorks(snapshot);
      final encodedWorks = encodedResult.encoded;
      final normalizedWorks = encodedResult.works;
      if (normalizedWorks.isEmpty) {
        throw const FormatException('阅读列表不能为空');
      }
      final entries = await _readEntries();
      final existingIndex = entries.indexWhere(
        (entry) => _sameWorks(entry.works, normalizedWorks),
      );
      if (existingIndex >= 0) {
        final existing = entries[existingIndex];
        if (name == null) {
          return existing.toPublic();
        }
        final resolvedName = _normalizeName(name);
        if (resolvedName == existing.name) {
          return existing.toPublic();
        }
        final updated = existing.withName(resolvedName);
        final next = List<_StoredList>.of(entries)..[existingIndex] = updated;
        await _writeEntries(next);
        _bumpRevision();
        return updated.toPublic();
      }

      final resolvedName = name == null
          ? _nextDefaultName(entries)
          : _normalizeName(name);
      if (entries.length >= maxSavedLists) {
        throw const FormatException('保存的阅读列表数量已达上限');
      }
      _assertTotalWorksCap(entries, normalizedWorks.length);
      final added = _StoredList(
        id: _newId(entries),
        name: resolvedName,
        encodedWorks: encodedWorks,
        works: List<SharedWork>.unmodifiable(normalizedWorks),
      );
      await _writeEntries(<_StoredList>[...entries, added]);
      _bumpRevision();
      return added.toPublic();
    });
  }

  /// Removes the list with [id]. The caller UI must confirm deletion first.
  Future<void> remove(String id) {
    return _queue.run(() async {
      final entries = await _readEntries();
      final index = entries.indexWhere((entry) => entry.id == id);
      if (index < 0) {
        return;
      }
      final next = List<_StoredList>.of(entries)..removeAt(index);
      await _writeEntries(next);
      try {
        final metaState = await _readMetaSafe();
        if (!metaState.corrupted && metaState.data.hasList(id)) {
          await _writeMeta(metaState.data.withoutList(id));
        }
      } finally {
        _bumpRevision();
      }
    });
  }

  /// Removes a single work from the list with [listId] and returns the updated
  /// list plus the removed entry (for undo), or `null` if not found.
  Future<({SavedReadingList list, ReadingListWorkEntry removed, int index})?>
  removeWork(String listId, int workId, {String? sourceHost}) {
    return _queue.run(() async {
      final entries = await _readEntries();
      final listIndex = entries.indexWhere((entry) => entry.id == listId);
      if (listIndex < 0) {
        return null;
      }
      final metaState = await _readMetaSafe();
      final hydrated = _hydrateEntry(entries[listIndex], metaState.data);
      final targetHost = canonicalizeReadingListHost(sourceHost);
      final itemIndex = hydrated.items.indexWhere(
        (item) =>
            item.id == workId &&
            readingListHostsCompatible(item.sourceHost, targetHost),
      );
      if (itemIndex < 0) {
        return null;
      }
      final nextItems = List<ReadingListWorkEntry>.of(hydrated.items);
      final removed = nextItems.removeAt(itemIndex);
      final persisted = await _persistListUpdate(
        entries: entries,
        listIndex: listIndex,
        id: hydrated.id,
        name: hydrated.name,
        items: nextItems,
        metaState: metaState,
        batchMeta: hydrated.batchMeta,
      );

      return (list: persisted.list, removed: removed, index: itemIndex);
    });
  }

  /// Restores a previously deleted work into [listId] at [index] (bounded),
  /// deduplicating so repeated undo taps never create duplicates.
  Future<SavedReadingList> restoreWork(
    String listId,
    ReadingListWorkEntry entry, {
    int? index,
  }) {
    return _queue.run(() async {
      final entries = await _readEntries();
      final listIndex = entries.indexWhere((item) => item.id == listId);
      if (listIndex < 0) {
        throw const FormatException('清单已不存在');
      }
      final metaState = await _readMetaSafe();
      final hydrated = _hydrateEntry(entries[listIndex], metaState.data);
      final nextItems = List<ReadingListWorkEntry>.of(hydrated.items);
      final existingIdx = nextItems.indexWhere(
        (item) =>
            item.id == entry.id &&
            readingListHostsCompatible(item.sourceHost, entry.sourceHost),
      );
      if (existingIdx >= 0) {
        nextItems[existingIdx] = nextItems[existingIdx].mergeWith(entry);
      } else {
        final insertAt = (index ?? nextItems.length).clamp(0, nextItems.length);
        nextItems.insert(insertAt, entry);
      }
      final persisted = await _persistListUpdate(
        entries: entries,
        listIndex: listIndex,
        id: hydrated.id,
        name: hydrated.name,
        items: nextItems,
        metaState: metaState,
        batchMeta: hydrated.batchMeta,
      );

      return persisted.list;
    });
  }

  /// Creates an empty local reading list with [name] using a valid empty
  /// encoded payload while enforcing name and list count limits.
  Future<SavedReadingList> createEmptyList(String name) {
    return _queue.run(() async {
      final resolvedName = _normalizeName(name);
      final entries = await _readEntries();
      if (entries.length >= maxSavedLists) {
        throw const FormatException('保存的阅读列表数量已达上限');
      }
      final encodedEmpty = encodeReadingList(const <SharedWork>[]);
      final added = _StoredList(
        id: _newId(entries),
        name: resolvedName,
        encodedWorks: encodedEmpty,
        works: const <SharedWork>[],
      );
      await _writeEntries(<_StoredList>[...entries, added]);
      _bumpRevision();
      return added.toPublic();
    });
  }

  /// Renames the saved reading list with [id] to [newName], preserving all
  /// works and rich local metadata.
  Future<SavedReadingList> renameList(String id, String newName) {
    return _queue.run(() async {
      final resolvedName = _normalizeName(newName);
      final entries = await _readEntries();
      final index = entries.indexWhere((entry) => entry.id == id);
      if (index < 0) {
        throw const FormatException('清单已不存在');
      }
      final metaState = await _readMetaSafe();
      final existing = entries[index];
      if (existing.name == resolvedName) {
        return _hydrateEntry(existing, metaState.data);
      }
      final updated = existing.withName(resolvedName);
      final next = List<_StoredList>.of(entries)..[index] = updated;
      await _writeEntries(next);
      _bumpRevision();
      return _hydrateEntry(updated, metaState.data);
    });
  }

  /// Persists a custom order for all saved reading lists.
  ///
  /// [orderedIds] must contain every stored list ID exactly once.
  Future<List<SavedReadingList>> reorderLists(List<String> orderedIds) {
    final snapshot = List<String>.of(orderedIds);
    return _queue.run(() async {
      final entries = await _readEntries();
      final metaState = await _readMetaSafe();
      final reordered = _reorderByKeys(
        entries,
        snapshot,
        (entry) => entry.id,
        '列表顺序无效',
      );
      await _writeEntries(reordered);
      _bumpRevision();
      return List<SavedReadingList>.unmodifiable(
        reordered.map((entry) => _hydrateEntry(entry, metaState.data)),
      );
    });
  }

  /// Persists a custom work order inside the list with [listId].
  ///
  /// [orderedCompositeKeys] must contain every work's compositeKey in the list
  /// exactly once.
  Future<SavedReadingList> reorderWorks(
    String listId,
    List<String> orderedCompositeKeys,
  ) {
    final snapshot = List<String>.of(orderedCompositeKeys);
    return _queue.run(() async {
      final entries = await _readEntries();
      final listIndex = entries.indexWhere((entry) => entry.id == listId);
      if (listIndex < 0) {
        throw const FormatException('清单已不存在');
      }
      final metaState = await _readMetaSafe();
      final hydrated = _hydrateEntry(entries[listIndex], metaState.data);
      final reorderedItems = _reorderByKeys(
        hydrated.items,
        snapshot,
        (item) => item.compositeKey,
        '作品顺序无效',
      );
      final persisted = await _persistListUpdate(
        entries: entries,
        listIndex: listIndex,
        id: hydrated.id,
        name: hydrated.name,
        items: reorderedItems,
        metaState: metaState,
        batchMeta: hydrated.batchMeta,
      );

      return persisted.list;
    });
  }

  /// Appends a single [entry] to the existing list [listId] with automatic
  /// host-aware deduplication.
  Future<ReadingListSaveResult<SavedReadingList>> addWorkToList(
    String listId,
    ReadingListWorkEntry entry, {
    int? savedAtMs,
  }) {
    final nowMs = savedAtMs ?? DateTime.now().millisecondsSinceEpoch;
    final normalizedEntry = entry.savedAtMs > 0
        ? entry
        : ReadingListWorkEntry(
            id: entry.id,
            title: entry.title,
            cover: entry.cover,
            sourceHost: entry.sourceHost,
            savedAtMs: nowMs,
            pageCount: entry.pageCount,
            tags: entry.tags,
            listedDate: entry.listedDate,
            batchLabel: entry.batchLabel,
          );
    return _queue.run(() async {
      final entries = await _readEntries();
      final listIndex = entries.indexWhere((item) => item.id == listId);
      if (listIndex < 0) {
        throw const FormatException('清单已不存在');
      }
      final metaState = await _readMetaSafe();
      final hydrated = _hydrateEntry(entries[listIndex], metaState.data);
      final nextItems = List<ReadingListWorkEntry>.of(hydrated.items);
      final existingIdx = nextItems.indexWhere(
        (item) =>
            item.compositeKey == normalizedEntry.compositeKey ||
            (item.id == normalizedEntry.id &&
                readingListHostsCompatible(
                  item.sourceHost,
                  normalizedEntry.sourceHost,
                )),
      );

      final int addedCount;
      final int duplicateCount;
      if (existingIdx >= 0) {
        nextItems[existingIdx] = nextItems[existingIdx].mergeWith(
          normalizedEntry,
        );
        addedCount = 0;
        duplicateCount = 1;
      } else {
        if (nextItems.length >= maxSharedWorks) {
          throw const FormatException('阅读列表内容过多');
        }
        _assertTotalWorksCap(entries, 1);
        nextItems.add(normalizedEntry);
        addedCount = 1;
        duplicateCount = 0;
      }

      final persisted = await _persistListUpdate(
        entries: entries,
        listIndex: listIndex,
        id: hydrated.id,
        name: hydrated.name,
        items: nextItems,
        metaState: metaState,
        batchMeta: hydrated.batchMeta,
        catchMetaErrors: true,
      );
      return ReadingListSaveResult<SavedReadingList>(
        list: persisted.list,
        addedCount: addedCount,
        duplicateCount: duplicateCount,
        metaPersisted: persisted.metaPersisted,
        metaError: persisted.metaError,
      );
    });
  }

  /// Lazily writes back a newly hydrated [cover] URL into the rich metadata of
  /// [workId] inside [listId] without altering work ordering or triggering
  /// errors if metadata is unavailable.
  Future<SavedReadingList?> updateWorkCover(
    String listId,
    int workId,
    String cover, {
    String? sourceHost,
  }) {
    final trimmedCover = cover.trim();
    if (workId <= 0 || trimmedCover.isEmpty) {
      return Future<SavedReadingList?>.value(null);
    }
    final targetHost = canonicalizeReadingListHost(sourceHost);
    return _queue.run(() async {
      final entries = await _readEntries();
      final listIndex = entries.indexWhere((item) => item.id == listId);
      if (listIndex < 0) {
        return null;
      }
      final metaState = await _readMetaSafe();
      if (metaState.corrupted) {
        return null;
      }
      final hydrated = _hydrateEntry(entries[listIndex], metaState.data);
      final itemIndex = hydrated.items.indexWhere(
        (item) =>
            item.id == workId &&
            readingListHostsCompatible(item.sourceHost, targetHost),
      );
      if (itemIndex < 0) {
        return null;
      }
      final existing = hydrated.items[itemIndex];
      if (existing.cover.trim() == trimmedCover) {
        return hydrated;
      }
      final nextItems = List<ReadingListWorkEntry>.of(hydrated.items);
      nextItems[itemIndex] = ReadingListWorkEntry(
        id: existing.id,
        title: existing.title,
        cover: trimmedCover,
        sourceHost: existing.sourceHost,
        savedAtMs: existing.savedAtMs,
        pageCount: existing.pageCount,
        tags: existing.tags,
        listedDate: existing.listedDate,
        batchLabel: existing.batchLabel,
      );
      final nextMeta = metaState.data.withList(
        hydrated.id,
        nextItems,
        batchMeta: hydrated.batchMeta,
      );
      try {
        await _writeMeta(nextMeta);
      } catch (_) {
        return null;
      }
      _bumpRevision();
      return SavedReadingList(
        id: hydrated.id,
        name: hydrated.name,
        works: hydrated.works,
        items: nextItems,
        batchMeta: hydrated.batchMeta,
      );
    });
  }

  Future<({SavedReadingList list, bool metaPersisted, String? metaError})>
  _persistListUpdate({
    required List<_StoredList> entries,
    required int listIndex,
    required String id,
    required String name,
    required List<ReadingListWorkEntry> items,
    required _MetaState metaState,
    ReadingListBatchMeta? batchMeta,
    EncodedReadingList? encodedResult,
    bool catchMetaErrors = false,
  }) async {
    final encoded =
        encodedResult ??
        encodeReadingListWithNormalizedWorks(
          items.map((item) => item.toSharedWork()),
        );
    final updatedStored = _StoredList(
      id: id,
      name: name,
      encodedWorks: encoded.encoded,
      works: List<SharedWork>.unmodifiable(encoded.works),
    );
    final nextLists = List<_StoredList>.of(entries);
    if (listIndex >= 0) {
      nextLists[listIndex] = updatedStored;
    } else {
      nextLists.add(updatedStored);
    }
    await _writeEntries(nextLists);

    var metaPersisted = true;
    String? metaError = metaState.warning;
    try {
      if (!metaState.corrupted) {
        final nextMeta = metaState.data.withList(
          updatedStored.id,
          items,
          batchMeta: batchMeta,
        );
        if (catchMetaErrors) {
          try {
            await _writeMeta(nextMeta);
          } catch (error) {
            metaPersisted = false;
            metaError = error is FormatException ? error.message : '元数据保存失败';
          }
        } else {
          await _writeMeta(nextMeta);
        }
      } else {
        metaPersisted = false;
      }
    } finally {
      _bumpRevision();
    }

    return (
      list: SavedReadingList(
        id: updatedStored.id,
        name: updatedStored.name,
        works: updatedStored.works,
        items: items,
        batchMeta: batchMeta,
      ),
      metaPersisted: metaPersisted,
      metaError: metaError,
    );
  }

  static List<T> _reorderByKeys<T>(
    List<T> items,
    List<String> orderedKeys,
    String Function(T item) keyOf,
    String errorMessage,
  ) {
    if (orderedKeys.length != items.length) {
      throw FormatException(errorMessage);
    }
    final byKey = <String, T>{for (final item in items) keyOf(item): item};
    final seen = <String>{};
    final reordered = <T>[];
    for (final key in orderedKeys) {
      final match = byKey[key];
      if (match == null || !seen.add(key)) {
        throw FormatException(errorMessage);
      }
      reordered.add(match);
    }
    return reordered;
  }

  static void _assertTotalWorksCap(
    List<_StoredList> entries,
    int additionalWorks, {
    int excludeIndex = -1,
  }) {
    var totalWorks = 0;
    for (var i = 0; i < entries.length; i++) {
      if (i == excludeIndex) {
        continue;
      }
      totalWorks += entries[i].works.length;
    }
    if (totalWorks + additionalWorks > maxTotalWorks) {
      throw const FormatException('保存的阅读列表内容已达上限');
    }
  }

  Future<List<_StoredList>> _readEntries() async {
    final raw = await _read(storageKey);
    final normalizedRaw = raw ?? '';
    if (_hasCachedEntries &&
        (identical(_cachedEntriesRaw, normalizedRaw) ||
            _cachedEntriesRaw == normalizedRaw)) {
      return _cachedEntries;
    }
    if (normalizedRaw.isEmpty) {
      _updateEntriesCache('', const <_StoredList>[]);
      return _cachedEntries;
    }
    if (normalizedRaw.length > maxStoredChars) {
      throw const FormatException('阅读列表数据过大');
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(normalizedRaw);
    } on FormatException {
      throw const FormatException('阅读列表数据损坏');
    }
    if (decoded is! Map<String, dynamic> ||
        decoded.length != 2 ||
        decoded['v'] is! int ||
        decoded['v'] != 1 ||
        decoded['lists'] is! List) {
      throw const FormatException('阅读列表数据损坏');
    }
    final lists = decoded['lists'] as List;
    if (lists.length > maxSavedLists) {
      throw const FormatException('保存的阅读列表数量已达上限');
    }
    final entries = <_StoredList>[];
    final ids = <String>{};
    var totalWorks = 0;
    for (final item in lists) {
      if (item is! Map<String, dynamic> || item.length != 3) {
        throw const FormatException('阅读列表数据损坏');
      }
      final id = item['id'];
      final name = item['name'];
      final worksText = item['works'];
      if (id is! String ||
          name is! String ||
          worksText is! String ||
          !_isValidStoredId(id) ||
          !_isValidStoredName(name) ||
          worksText.isEmpty ||
          !ids.add(id)) {
        throw const FormatException('阅读列表数据损坏');
      }
      final List<SharedWork> works;
      try {
        _decodeCallCount++;
        works = decodeReadingList(worksText);
      } on FormatException {
        throw const FormatException('阅读列表数据损坏');
      }
      totalWorks += works.length;
      if (totalWorks > maxTotalWorks) {
        throw const FormatException('保存的阅读列表内容已达上限');
      }
      entries.add(
        _StoredList(
          id: id,
          name: name,
          encodedWorks: worksText,
          works: List<SharedWork>.unmodifiable(works),
        ),
      );
    }
    final unmodifiableEntries = List<_StoredList>.unmodifiable(entries);
    _updateEntriesCache(normalizedRaw, unmodifiableEntries);
    return unmodifiableEntries;
  }

  Future<_MetaState> _readMetaSafe() async {
    final String? raw;
    try {
      raw = await _read(metaStorageKey);
    } catch (_) {
      _clearMetaCache();
      return const _MetaState(
        data: _MetaData.empty,
        corrupted: true,
        warning: '清单元数据读取失败，已保留基础列表',
      );
    }
    final normalizedRaw = raw ?? '';
    if (_hasCachedMeta &&
        (identical(_cachedMetaRaw, normalizedRaw) ||
            _cachedMetaRaw == normalizedRaw)) {
      return _cachedMetaState;
    }
    if (normalizedRaw.isEmpty) {
      _updateMetaCache('', const _MetaState(data: _MetaData.empty));
      return _cachedMetaState;
    }
    if (normalizedRaw.length > maxMetaStoredChars) {
      _clearMetaCache();
      return const _MetaState(
        data: _MetaData.empty,
        corrupted: true,
        warning: '清单元数据过大，已保留基础列表并跳过覆写',
      );
    }
    try {
      final decoded = jsonDecode(normalizedRaw);
      if (decoded is! Map || decoded['v'] != 1) {
        _clearMetaCache();
        return const _MetaState(
          data: _MetaData.empty,
          corrupted: true,
          warning: '清单元数据格式异常，已保留基础列表并跳过覆写',
        );
      }
      final listsRaw = decoded['lists'];
      if (listsRaw is! Map) {
        _clearMetaCache();
        return const _MetaState(
          data: _MetaData.empty,
          corrupted: true,
          warning: '清单元数据格式异常，已保留基础列表并跳过覆写',
        );
      }
      final worksByListId = <String, Map<String, Object?>>{};
      final batchByListId = <String, ReadingListBatchMeta>{};
      for (final listEntry in listsRaw.entries) {
        final listId = listEntry.key;
        final value = listEntry.value;
        if (listId is! String || value is! Map) {
          continue;
        }
        final batch = ReadingListBatchMeta.fromJson(value['batch']);
        if (batch != null) {
          batchByListId[listId] = batch;
        }
        final worksRaw = value['works'];
        if (worksRaw is Map) {
          final worksMap = <String, Object?>{};
          for (final workEntry in worksRaw.entries) {
            if (workEntry.value is! Map) {
              continue;
            }
            final normalizedKey = _normalizeMetaWorkKey('${workEntry.key}');
            if (normalizedKey != null) {
              worksMap[normalizedKey] = workEntry.value;
            }
          }
          if (worksMap.isNotEmpty) {
            worksByListId[listId] = worksMap;
          }
        }
      }
      final parsedState = _MetaState(
        data: _MetaData(
          worksByListId: worksByListId,
          batchByListId: batchByListId,
        ),
      );
      _updateMetaCache(normalizedRaw, parsedState);
      return parsedState;
    } catch (_) {
      _clearMetaCache();
      return const _MetaState(
        data: _MetaData.empty,
        corrupted: true,
        warning: '清单元数据损坏，已保留基础列表并跳过覆写',
      );
    }
  }

  Future<void> _writeMeta(_MetaData data) async {
    final encoded = jsonEncode(data.toJson());
    if (encoded.length > maxMetaStoredChars) {
      throw const FormatException('清单元数据大小已达上限');
    }
    await _write(metaStorageKey, encoded);
    _updateMetaCache(encoded, _MetaState(data: data));
  }

  SavedReadingList _hydrateEntry(_StoredList entry, _MetaData meta) {
    final worksMeta = meta.worksByListId[entry.id];
    final items = <ReadingListWorkEntry>[];
    for (final work in entry.works) {
      Object? rawMeta;
      if (worksMeta != null) {
        rawMeta = worksMeta[work.compositeKey];
        if (rawMeta == null) {
          final legacyMeta = worksMeta['${work.id}'];
          if (legacyMeta is Map) {
            if (work.sourceHost.isEmpty) {
              rawMeta = legacyMeta;
            } else {
              final rawHost = legacyMeta['h'] is String
                  ? legacyMeta['h'] as String
                  : '';
              if (readingListHostsCompatible(rawHost, work.sourceHost)) {
                rawMeta = legacyMeta;
              }
            }
          }
        }
      }
      final hydrated = rawMeta == null
          ? null
          : ReadingListWorkEntry.fromMetaJson(work, rawMeta);
      items.add(
        hydrated ??
            ReadingListWorkEntry(
              id: work.id,
              title: work.title,
              sourceHost: work.sourceHost,
            ),
      );
    }
    return SavedReadingList(
      id: entry.id,
      name: entry.name,
      works: entry.works,
      items: items,
      batchMeta: meta.batchByListId[entry.id],
    );
  }

  Future<void> _writeEntries(List<_StoredList> entries) async {
    final encoded = jsonEncode(<String, Object>{
      'v': 1,
      'lists': <Map<String, String>>[
        for (final entry in entries)
          <String, String>{
            'id': entry.id,
            'name': entry.name,
            'works': entry.encodedWorks,
          },
      ],
    });
    if (encoded.length > maxStoredChars) {
      throw const FormatException('阅读列表总大小已达上限');
    }
    await _write(storageKey, encoded);
    _updateEntriesCache(encoded, List<_StoredList>.unmodifiable(entries));
  }

  static String _normalizeName(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('列表名称不能为空');
    }
    if (trimmed.length > maxNameLength) {
      throw const FormatException('列表名称过长');
    }
    if (_controlChars.hasMatch(trimmed)) {
      throw const FormatException('列表名称包含无效字符');
    }
    return trimmed;
  }

  static String _nextDefaultName(List<_StoredList> entries) {
    final used = <String>{for (final entry in entries) entry.name};
    for (var i = 1; ; i++) {
      final candidate = '阅读列表 $i';
      if (!used.contains(candidate)) {
        return candidate;
      }
    }
  }

  static String _newId(List<_StoredList> entries) {
    final used = <String>{for (final entry in entries) entry.id};
    while (true) {
      final stamp = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
      final counter = (_idCounter++).toRadixString(36);
      final candidate = 'rl_${stamp}_$counter';
      if (!used.contains(candidate)) {
        return candidate;
      }
    }
  }

  static String? _normalizeMetaWorkKey(String rawKey) {
    final trimmed = rawKey.trim();
    if (trimmed.isEmpty) {
      return null;
    }
    final hashIdx = trimmed.indexOf('#');
    if (hashIdx < 0) {
      final parsedId = int.tryParse(trimmed);
      if (parsedId == null || parsedId <= 0) {
        return null;
      }
      return '$parsedId';
    }
    if (trimmed.indexOf('#', hashIdx + 1) >= 0) {
      return null;
    }
    final host = canonicalizeReadingListHost(trimmed.substring(0, hashIdx));
    final parsedId = int.tryParse(trimmed.substring(hashIdx + 1));
    if (host.isEmpty || parsedId == null || parsedId <= 0) {
      return null;
    }
    return readingListCompositeKey(parsedId, sourceHost: host);
  }

  static bool _sameWorks(List<SharedWork> left, List<SharedWork> right) {
    if (left.length != right.length) {
      return false;
    }
    for (var i = 0; i < left.length; i++) {
      if (left[i].id != right[i].id ||
          left[i].title != right[i].title ||
          canonicalizeReadingListHost(left[i].sourceHost) !=
              canonicalizeReadingListHost(right[i].sourceHost)) {
        return false;
      }
    }
    return true;
  }

  static bool _isValidStoredId(String id) {
    return id.isNotEmpty &&
        id.length <= 128 &&
        id == id.trim() &&
        !_controlChars.hasMatch(id);
  }

  static bool _isValidStoredName(String name) {
    return name.isNotEmpty &&
        name.length <= maxNameLength &&
        name == name.trim() &&
        !_controlChars.hasMatch(name);
  }
}

class _MetaState {
  const _MetaState({required this.data, this.corrupted = false, this.warning});

  final _MetaData data;
  final bool corrupted;
  final String? warning;
}

class _MetaData {
  const _MetaData({required this.worksByListId, required this.batchByListId});

  static const _MetaData empty = _MetaData(
    worksByListId: <String, Map<String, Object?>>{},
    batchByListId: <String, ReadingListBatchMeta>{},
  );

  final Map<String, Map<String, Object?>> worksByListId;
  final Map<String, ReadingListBatchMeta> batchByListId;

  bool hasList(String listId) =>
      worksByListId.containsKey(listId) || batchByListId.containsKey(listId);

  _MetaData withList(
    String listId,
    List<ReadingListWorkEntry> items, {
    ReadingListBatchMeta? batchMeta,
  }) {
    final nextWorks = Map<String, Map<String, Object?>>.of(worksByListId);
    final nextBatch = Map<String, ReadingListBatchMeta>.of(batchByListId);
    final listWorks = <String, Object?>{};
    for (final item in items) {
      if (item.hasRichMetadata) {
        listWorks[item.compositeKey] = item.toMetaJson();
      }
    }
    if (listWorks.isEmpty) {
      nextWorks.remove(listId);
    } else {
      nextWorks[listId] = listWorks;
    }
    if (batchMeta == null || batchMeta.isEmpty) {
      nextBatch.remove(listId);
    } else {
      nextBatch[listId] = batchMeta;
    }
    return _MetaData(worksByListId: nextWorks, batchByListId: nextBatch);
  }

  _MetaData withoutList(String listId) {
    final nextWorks = Map<String, Map<String, Object?>>.of(worksByListId)
      ..remove(listId);
    final nextBatch = Map<String, ReadingListBatchMeta>.of(batchByListId)
      ..remove(listId);
    return _MetaData(worksByListId: nextWorks, batchByListId: nextBatch);
  }

  Map<String, Object?> toJson() {
    final allIds = <String>{...worksByListId.keys, ...batchByListId.keys};
    final listsJson = <String, Object?>{};
    for (final id in allIds) {
      final batch = batchByListId[id];
      final works = worksByListId[id];
      listsJson[id] = <String, Object?>{
        if (batch != null && !batch.isEmpty) 'batch': batch.toJson(),
        if (works != null && works.isNotEmpty)
          'works': <String, Object?>{
            for (final entry in works.entries) entry.key: entry.value,
          },
      };
    }
    return <String, Object?>{'v': 1, 'lists': listsJson};
  }
}

class _StoredList {
  _StoredList({
    required this.id,
    required this.name,
    required this.encodedWorks,
    required List<SharedWork> works,
  }) : works = List<SharedWork>.unmodifiable(works);

  final String id;
  final String name;
  final String encodedWorks;
  final List<SharedWork> works;

  SavedReadingList toPublic() {
    return SavedReadingList(id: id, name: name, works: works);
  }

  _StoredList withName(String newName) {
    return _StoredList(
      id: id,
      name: newName,
      encodedWorks: encodedWorks,
      works: works,
    );
  }
}
