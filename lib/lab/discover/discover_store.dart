import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/basic/serial_async_queue.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart'
    show recommendAccountScopeId, recommendGuestAccountScope;
import 'package:wnacg/configs/host.dart';

import 'discover_matcher.dart';
import 'discover_models.dart';

/// Safely resolves the active normalized site origin without throwing if
/// `host` has not yet been initialized (e.g. isolated widget tests).
String currentDiscoverOrigin() {
  try {
    return normalizeDiscoverOrigin(host);
  } catch (_) {
    return defaultSiteHost;
  }
}

/// Normalizes a site origin string, falling back to [defaultSiteHost].
String normalizeDiscoverOrigin(String raw) {
  final normalized = normalizeValidHttpsHost(raw);
  if (normalized != null) {
    return normalized;
  }
  final trimmed = raw.trim();
  return trimmed.isNotEmpty ? trimmed : defaultSiteHost;
}

/// Bounded, RAM-only store of loaded public feed pages partitioned by
/// `(origin, source)`. Never persists any comic titles, IDs, or covers to disk.
class DiscoverFeedStore extends ChangeNotifier {
  static const int defaultMaxItemsPerSource = 300;
  static const int defaultMaxOrigins = 4;

  final int maxItemsPerSource;
  final int maxOrigins;

  final LinkedHashMap<String, Map<DiscoverSource, _SourceBucket>> _byOrigin =
      LinkedHashMap<String, Map<DiscoverSource, _SourceBucket>>();

  DiscoverFeedStore({
    this.maxItemsPerSource = defaultMaxItemsPerSource,
    this.maxOrigins = defaultMaxOrigins,
  })  : assert(maxItemsPerSource > 0),
        assert(maxOrigins > 0);

  /// Records comics from an already-completed public page fetch without
  /// modifying [result] or triggering any network activity.
  void recordLoadedPage({
    required String origin,
    required DiscoverSource source,
    required String channelKey,
    required String channelLabel,
    required int page,
    required FetchComicResult result,
  }) {
    final normalizedOrigin = normalizeDiscoverOrigin(origin);
    final normalizedChannel = channelKey.trim().isEmpty ? 'default' : channelKey.trim();
    final normalizedLabel =
        channelLabel.trim().isEmpty ? source.fullLabel : channelLabel.trim();

    final originMap = _touchOrigin(normalizedOrigin);
    final bucket = originMap.putIfAbsent(source, _SourceBucket.new);
    final pageKey = '$normalizedChannel#$page';
    final isHeadRefresh =
        page == 1 &&
        bucket.headChannelKey == normalizedChannel &&
        bucket.loadedPageKeys.contains(pageKey);

    final incoming = <DiscoverLoadedItem>[];
    final seenInBatch = <int>{};
    for (final comic in result.comics) {
      if (comic.id > 0 && !seenInBatch.add(comic.id)) {
        continue;
      }
      incoming.add(
        DiscoverLoadedItem(
          origin: normalizedOrigin,
          source: source,
          channelKey: normalizedChannel,
          channelLabel: normalizedLabel,
          page: page,
          comic: comic,
        ),
      );
    }

    if (bucket.items.isEmpty) {
      bucket.headChannelKey = normalizedChannel;
    }

    if (isHeadRefresh) {
      final merged = <DiscoverLoadedItem>[...incoming];
      for (final existing in bucket.items) {
        if (existing.comic.id <= 0 || !seenInBatch.contains(existing.comic.id)) {
          merged.add(existing);
          if (existing.comic.id > 0) {
            seenInBatch.add(existing.comic.id);
          }
        }
      }
      if (merged.length > maxItemsPerSource) {
        bucket.evictedCount += merged.length - maxItemsPerSource;
        merged.removeRange(maxItemsPerSource, merged.length);
      }
      bucket.items
        ..clear()
        ..addAll(merged);
      bucket.rebuildSeenIds();
    } else {
      for (final item in incoming) {
        if (item.comic.id <= 0 || bucket.seenIds.add(item.comic.id)) {
          bucket.items.add(item);
        }
      }
      if (bucket.items.length > maxItemsPerSource) {
        final overflow = bucket.items.length - maxItemsPerSource;
        bucket.items.removeRange(0, overflow);
        bucket.evictedCount += overflow;
        bucket.rebuildSeenIds();
      }
    }

    bucket.recordPageKey(pageKey);
    notifyListeners();
  }

  /// Returns an immutable snapshot of currently recorded items for
  /// `(origin, source)`.
  DiscoverSourceSnapshot snapshotFor({
    required String origin,
    required DiscoverSource source,
  }) {
    final normalizedOrigin = normalizeDiscoverOrigin(origin);
    final bucket = _byOrigin[normalizedOrigin]?[source];
    if (bucket == null || bucket.items.isEmpty) {
      return DiscoverSourceSnapshot(
        origin: normalizedOrigin,
        source: source,
        items: const <DiscoverLoadedItem>[],
        loadedPageCount: bucket?.loadedPageKeys.length ?? 0,
        evictedCount: bucket?.evictedCount ?? 0,
      );
    }
    return DiscoverSourceSnapshot(
      origin: normalizedOrigin,
      source: source,
      items: List<DiscoverLoadedItem>.unmodifiable(bucket.items),
      loadedPageCount: bucket.loadedPageKeys.length,
      evictedCount: bucket.evictedCount,
    );
  }

  /// Number of tracked origins currently retained in memory.
  int get trackedOriginCount => _byOrigin.length;

  /// Clears in-memory loaded items (all, or scoped by [origin]/[source]).
  void clear({String? origin, DiscoverSource? source}) {
    if (origin == null && source == null) {
      if (_byOrigin.isEmpty) {
        return;
      }
      _byOrigin.clear();
      notifyListeners();
      return;
    }
    if (origin != null) {
      final normalizedOrigin = normalizeDiscoverOrigin(origin);
      if (source == null) {
        if (_byOrigin.remove(normalizedOrigin) != null) {
          notifyListeners();
        }
      } else {
        final map = _byOrigin[normalizedOrigin];
        if (map != null && map.remove(source) != null) {
          if (map.isEmpty) {
            _byOrigin.remove(normalizedOrigin);
          }
          notifyListeners();
        }
      }
      return;
    }
    var changed = false;
    final emptyOrigins = <String>[];
    for (final entry in _byOrigin.entries) {
      if (entry.value.remove(source) != null) {
        changed = true;
      }
      if (entry.value.isEmpty) {
        emptyOrigins.add(entry.key);
      }
    }
    for (final key in emptyOrigins) {
      _byOrigin.remove(key);
    }
    if (changed) {
      notifyListeners();
    }
  }

  Map<DiscoverSource, _SourceBucket> _touchOrigin(String origin) {
    final existing = _byOrigin.remove(origin);
    if (existing != null) {
      _byOrigin[origin] = existing;
      return existing;
    }
    while (_byOrigin.length >= maxOrigins) {
      _byOrigin.remove(_byOrigin.keys.first);
    }
    final created = <DiscoverSource, _SourceBucket>{};
    _byOrigin[origin] = created;
    return created;
  }
}

class _SourceBucket {
  static const int _maxTrackedPageKeys = 64;

  final List<DiscoverLoadedItem> items = <DiscoverLoadedItem>[];
  final Set<int> seenIds = <int>{};
  final LinkedHashSet<String> loadedPageKeys = LinkedHashSet<String>();
  String? headChannelKey;
  int evictedCount = 0;

  void rebuildSeenIds() {
    seenIds
      ..clear()
      ..addAll(items.where((e) => e.comic.id > 0).map((e) => e.comic.id));
  }

  void recordPageKey(String pageKey) {
    loadedPageKeys.remove(pageKey);
    loadedPageKeys.add(pageKey);
    while (loadedPageKeys.length > _maxTrackedPageKeys) {
      loadedPageKeys.remove(loadedPageKeys.first);
    }
  }
}

typedef DiscoverKvReader = Future<String> Function(String key);
typedef DiscoverKvWriter = Future<void> Function(String key, String value);

/// Operation type reported by [DiscoverRuleStorageException].
enum DiscoverStorageOperation {
  load,
  save,
}

/// Exception raised when local KV storage fails to read or write Discover rules.
class DiscoverRuleStorageException implements Exception {
  final DiscoverSource source;
  final DiscoverStorageOperation operation;
  final Object cause;

  const DiscoverRuleStorageException({
    required this.source,
    required this.operation,
    required this.cause,
  });

  @override
  String toString() =>
      'DiscoverRuleStorageException(${operation.name} ${source.id}): $cause';
}

/// Persists only user-defined Discover rules per [DiscoverSource] using the
/// existing local KV store (`properties` table). Never stores comic content.
///
/// Operations for the same [DiscoverSource] are strictly serialized so rapid
/// consecutive reads/writes cannot reorder and overwrite newer rules.
class DiscoverRuleRepository {
  static const String keyPrefix = 'lab_discover_rules_v1:';

  final DiscoverKvReader _readProperty;
  final DiscoverKvWriter _writeProperty;
  final String? Function() _scopeProvider;
  final KeyedSerialAsyncQueue<DiscoverSource> _sourceQueues =
      KeyedSerialAsyncQueue<DiscoverSource>();

  DiscoverRuleRepository({
    DiscoverKvReader? readProperty,
    DiscoverKvWriter? writeProperty,
    String? Function()? scopeProvider,
  })  : _readProperty = readProperty ?? ((key) => methods.loadProperty(k: key)),
        _writeProperty =
            writeProperty ?? ((key, value) => methods.saveProperty(k: key, v: value)),
        _scopeProvider = scopeProvider ?? account.activeAccountScope;

  static String storageKeyFor(
    DiscoverSource source, {
    String? accountScope,
  }) {
    final base = '$keyPrefix${source.id}';
    final scopeId = recommendAccountScopeId(accountScope);
    if (scopeId == recommendGuestAccountScope) {
      return base;
    }
    return '${base}_$scopeId';
  }

  String currentStorageKeyFor(DiscoverSource source) =>
      storageKeyFor(source, accountScope: _scopeProvider());

  Future<DiscoverRuleSet> load(DiscoverSource source) {
    return _sourceQueues.run(source, () async {
      try {
        final raw = await _readProperty(currentStorageKeyFor(source));
        return DiscoverRuleSet.parseJsonStrict(raw);
      } catch (error, stackTrace) {
        Error.throwWithStackTrace(
          DiscoverRuleStorageException(
            source: source,
            operation: DiscoverStorageOperation.load,
            cause: error,
          ),
          stackTrace,
        );
      }
    });
  }

  Future<void> save(DiscoverSource source, DiscoverRuleSet ruleSet) {
    return _sourceQueues.run(source, () async {
      try {
        await _writeProperty(currentStorageKeyFor(source), ruleSet.encodeJson());
      } catch (error, stackTrace) {
        Error.throwWithStackTrace(
          DiscoverRuleStorageException(
            source: source,
            operation: DiscoverStorageOperation.save,
            cause: error,
          ),
          stackTrace,
        );
      }
    });
  }
}

final DiscoverFeedStore discoverStore = DiscoverFeedStore();
DiscoverRuleRepository discoverRuleRepository = DiscoverRuleRepository();

/// Resets global Lab Discover memory state for isolated tests.
@visibleForTesting
void resetDiscoverForTest({
  DiscoverRuleRepository? ruleRepository,
  bool resetMatcher = true,
}) {
  discoverStore.clear();
  discoverRuleRepository = ruleRepository ?? DiscoverRuleRepository();
  if (resetMatcher) {
    discoverMatcherProvider.resetForTest();
  }
}
