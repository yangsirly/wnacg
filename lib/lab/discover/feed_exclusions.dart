import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';

import 'discover_access.dart';
import 'discover_filter.dart';
import 'discover_matcher.dart';
import 'discover_models.dart';
import 'discover_store.dart';
import 'recommend_preference_bridge.dart';

const String discoverFeedExclusionsEnabledPropertyKey =
    'lab_discover_feed_exclusions_enabled_v1';

/// Persisted user opt-in for optional exclusion filtering in Updates / Rank
/// feeds. Defaults to `false` for new users.
final ValueNotifier<bool> discoverFeedExclusionsOptIn =
    ValueNotifier<bool>(false);

/// Effective exclusion filtering flag for Updates / Rank feeds.
///
/// Automatically deactivates whenever the Discover lab switch
/// ([discoverEnabled]) is turned off without deleting saved rules.
bool get discoverFeedExclusionsEnabled =>
    discoverEnabled.value && discoverFeedExclusionsOptIn.value;

DiscoverKvReader _readFeedExclusionsProperty = (key) =>
    methods.loadProperty(k: key);
DiscoverKvWriter _writeFeedExclusionsProperty = (key, value) =>
    methods.saveProperty(k: key, v: value);

bool _feedExclusionsLoaded = false;
Future<void>? _inFlightFeedExclusionsLoad;
Future<void>? _feedExclusionsWriteLock;
int _feedExclusionsMutationGen = 0;
int _feedExclusionsResetEpoch = 0;

bool _parseFeedExclusionsEnabled(String raw) =>
    raw.trim().toLowerCase() == 'true';

/// Lazily loads the persisted feed exclusion opt-in once and caches it in
/// memory. Never triggers any network request.
Future<void> loadDiscoverFeedExclusionsEnabled() {
  if (_feedExclusionsLoaded) {
    return Future<void>.value();
  }
  final existing = _inFlightFeedExclusionsLoad;
  if (existing != null) {
    return existing;
  }

  final loadGen = _feedExclusionsMutationGen;
  final loadResetEpoch = _feedExclusionsResetEpoch;
  final reader = _readFeedExclusionsProperty;
  final pendingWrites = _feedExclusionsWriteLock;

  final completion = Completer<void>();
  final current = completion.future;
  _inFlightFeedExclusionsLoad = current;
  unawaited(() async {
    try {
      if (pendingWrites != null) {
        await pendingWrites;
      }
      if (_feedExclusionsResetEpoch != loadResetEpoch ||
          _feedExclusionsMutationGen != loadGen ||
          _feedExclusionsLoaded) {
        return;
      }
      final raw = await reader(discoverFeedExclusionsEnabledPropertyKey);
      if (_feedExclusionsResetEpoch != loadResetEpoch ||
          _feedExclusionsMutationGen != loadGen) {
        return;
      }
      final enabled = _parseFeedExclusionsEnabled(raw);
      _feedExclusionsLoaded = true;
      if (discoverFeedExclusionsOptIn.value != enabled) {
        discoverFeedExclusionsOptIn.value = enabled;
      }
    } catch (_) {
      // Local storage failures degrade safely to opt-out and remain retryable.
    } finally {
      if (identical(_inFlightFeedExclusionsLoad, current)) {
        _inFlightFeedExclusionsLoad = null;
      }
      completion.complete();
    }
  }());

  return current;
}

/// Persists the feed exclusion opt-in toggle and updates
/// [discoverFeedExclusionsOptIn]. Returns `true` on success, `false` on
/// storage failure.
Future<bool> setDiscoverFeedExclusionsEnabled(bool value) {
  final mutationResetEpoch = _feedExclusionsResetEpoch;
  _feedExclusionsMutationGen++;
  final writer = _writeFeedExclusionsProperty;

  return _runFeedExclusionsWriteSerialized(() async {
    if (_feedExclusionsResetEpoch != mutationResetEpoch) {
      return false;
    }
    try {
      await writer(
        discoverFeedExclusionsEnabledPropertyKey,
        value ? 'true' : 'false',
      );
    } catch (_) {
      return false;
    }
    if (_feedExclusionsResetEpoch != mutationResetEpoch) {
      return false;
    }
    _feedExclusionsLoaded = true;
    if (discoverFeedExclusionsOptIn.value != value) {
      discoverFeedExclusionsOptIn.value = value;
    }
    return true;
  });
}

Future<T> _runFeedExclusionsWriteSerialized<T>(
  Future<T> Function() action,
) async {
  final previous = _feedExclusionsWriteLock;
  final current = Completer<void>();
  final currentFuture = current.future;
  _feedExclusionsWriteLock = currentFuture;
  try {
    if (previous != null) {
      await previous;
    }
    return await action();
  } finally {
    if (identical(_feedExclusionsWriteLock, currentFuture)) {
      _feedExclusionsWriteLock = null;
    }
    current.complete();
  }
}

/// Configures fake KV dependencies for isolated offline unit tests.
@visibleForTesting
void configureDiscoverFeedExclusionsForTest({
  DiscoverKvReader? readProperty,
  DiscoverKvWriter? writeProperty,
  bool initialOptIn = false,
  bool markLoaded = false,
}) {
  _feedExclusionsResetEpoch++;
  _feedExclusionsMutationGen++;
  _feedExclusionsLoaded = markLoaded;
  _inFlightFeedExclusionsLoad = null;
  _feedExclusionsWriteLock = null;
  _readFeedExclusionsProperty =
      readProperty ?? ((key) => methods.loadProperty(k: key));
  _writeFeedExclusionsProperty =
      writeProperty ?? ((key, value) => methods.saveProperty(k: key, v: value));
  discoverFeedExclusionsOptIn.value = initialOptIn;
}

/// Restores default feed exclusion state and dependencies after tests.
@visibleForTesting
void resetDiscoverFeedExclusionsForTest() {
  configureDiscoverFeedExclusionsForTest();
}

/// Shares loaded rules across feed pages and screens. Failed reads are evicted,
/// so the next feed fetch can retry instead of retaining a failed future.
class DiscoverFeedRuleCache {
  final Map<DiscoverSource, Future<DiscoverRuleSet>> _loads =
      <DiscoverSource, Future<DiscoverRuleSet>>{};

  Future<DiscoverRuleSet> load(
    DiscoverSource source,
    Future<DiscoverRuleSet> Function() read,
  ) {
    final cached = _loads[source];
    if (cached != null) return cached;
    final future = Future<DiscoverRuleSet>.sync(read);
    _loads[source] = future;
    return future.catchError((Object error, StackTrace stackTrace) {
      if (identical(_loads[source], future)) _loads.remove(source);
      Error.throwWithStackTrace(error, stackTrace);
    });
  }

  void invalidate(DiscoverSource source) => _loads.remove(source);
}

final discoverFeedRuleCache = DiscoverFeedRuleCache();

/// Applies only exclusion and keep-exception rules (plus optional bridged
/// Recommend excluded tags and dismissed work IDs) to an already-loaded feed.
///
/// Call outside build/scroll, after the caller has loaded its page and rules.
/// [enabled] must be explicitly supplied. Disabled calls return the original
/// list unchanged. No pagination, fetching, library, or search state is touched.
Future<List<ComicSimple>> filterLoadedFeed({
  required bool enabled,
  required String origin,
  required DiscoverSource source,
  required List<ComicSimple> comics,
  required DiscoverRuleSet rules,
  required DiscoverTextMatcher matcher,
  BridgedRecommendPreferences? bridgedPreferences,
  DiscoverFilterMetadataIndex? metadataIndex,
  String channelKey = '',
  String channelLabel = '',
  int page = 1,
}) async {
  final bridgedRules = bridgedPreferences?.toExclusionRules() ??
      const <DiscoverRule>[];
  if (!enabled ||
      comics.isEmpty ||
      (!rules.hasExcludes && bridgedRules.isEmpty)) {
    return comics;
  }

  final exclusions = DiscoverRuleSet(List<DiscoverRule>.unmodifiable([
    ...rules.excludes,
    ...bridgedRules,
    ...rules.keepExceptions,
  ]));
  final items = <DiscoverLoadedItem>[
    for (final comic in comics)
      DiscoverLoadedItem(
        origin: origin,
        source: source,
        channelKey: channelKey,
        channelLabel: channelLabel,
        page: page,
        comic: comic,
      ),
  ];
  final metadata = await loadDiscoverFilterMetadata(
    enabled: true,
    origin: origin,
    items: items,
    rules: exclusions,
    index: metadataIndex,
  );
  final evaluation = matcher.evaluateWithMetadata(
    items: items,
    rules: exclusions,
    metadata: metadata,
  );
  final excludedIds = <int>{
    for (final entry in evaluation.allItems)
      if (entry.isExcluded && entry.item.comic.id > 0) entry.item.comic.id,
  };
  final excludedUnknownIdComics = <ComicSimple>{
    for (final entry in evaluation.allItems)
      if (entry.isExcluded && entry.item.comic.id <= 0) entry.item.comic,
  };
  return List<ComicSimple>.unmodifiable([
    for (final comic in comics)
      if (comic.id > 0
          ? !excludedIds.contains(comic.id)
          : !excludedUnknownIdComics.contains(comic))
        comic,
  ]);
}
