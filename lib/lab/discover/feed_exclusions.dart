import 'package:flutter/foundation.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/recommend/comic_tag_cache.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart'
    show recommendAccountScopeId;

import 'discover_access.dart';
import 'discover_filter.dart';
import 'discover_kv_toggle.dart';
import 'discover_matcher.dart';
import 'discover_models.dart';
import 'discover_store.dart';
import 'recommend_preference_bridge.dart';

const String discoverFeedExclusionsEnabledPropertyKey =
    'lab_discover_feed_exclusions_enabled_v1';

/// Persisted user opt-in for optional exclusion filtering in Updates / Rank
/// feeds. Defaults to `false` for new users.
final ValueNotifier<bool> discoverFeedExclusionsOptIn = ValueNotifier<bool>(
  false,
);

/// Effective Lab Discover exclusion filtering flag for Updates / Rank feeds.
///
/// Automatically deactivates whenever the Discover lab switch
/// ([discoverEnabled]) is turned off without deleting saved rules.
///
/// Graduated Reading Preferences exclusions are evaluated independently via
/// [recommendPreferenceBridge] and [feedExclusionsActiveFor].
bool get discoverFeedExclusionsEnabled =>
    discoverEnabled.value && discoverFeedExclusionsOptIn.value;

/// Returns `true` when Updates / Rank feeds have any active exclusion rules,
/// either from Lab Discover (when [discoverFeedExclusionsEnabled] is on) or
/// from graduated Reading Preferences ([bridgedPreferences]).
bool feedExclusionsActiveFor({
  required DiscoverRuleSet discoverRules,
  required BridgedRecommendPreferences bridgedPreferences,
}) =>
    (discoverFeedExclusionsEnabled && discoverRules.hasExcludes) ||
    bridgedPreferences.hasExclusions;

final DiscoverKvToggle _feedExclusionsToggle = DiscoverKvToggle(
  propertyKey: discoverFeedExclusionsEnabledPropertyKey,
  notifier: discoverFeedExclusionsOptIn,
);

/// Lazily loads the persisted feed exclusion opt-in once and caches it in
/// memory. Never triggers any network request.
Future<void> loadDiscoverFeedExclusionsEnabled() =>
    _feedExclusionsToggle.load();

/// Forces a fresh read of the feed exclusion opt-in from storage after
/// external writes (such as local backup restore or cloud sync).
Future<void> reloadDiscoverFeedExclusionsEnabled() =>
    _feedExclusionsToggle.reload();

/// Persists the feed exclusion opt-in toggle and updates
/// [discoverFeedExclusionsOptIn]. Returns `true` on success, `false` on
/// storage failure.
Future<bool> setDiscoverFeedExclusionsEnabled(bool value) =>
    _feedExclusionsToggle.setEnabled(value);

/// Configures fake KV dependencies for isolated offline unit tests.
@visibleForTesting
void configureDiscoverFeedExclusionsForTest({
  DiscoverKvReader? readProperty,
  DiscoverKvWriter? writeProperty,
  bool initialOptIn = false,
  bool markLoaded = false,
}) {
  // ignore: invalid_use_of_visible_for_testing_member
  _feedExclusionsToggle.configureForTest(
    readProperty: readProperty,
    writeProperty: writeProperty,
    initialValue: initialOptIn,
    markLoaded: markLoaded,
  );
}

/// Restores default feed exclusion state and dependencies after tests.
@visibleForTesting
void resetDiscoverFeedExclusionsForTest() {
  configureDiscoverFeedExclusionsForTest();
}

/// Shares loaded rules across feed pages and screens, partitioned by active
/// account scope and [DiscoverSource]. Failed reads are evicted, so the next
/// feed fetch can retry instead of retaining a failed future.
class DiscoverFeedRuleCache {
  final String? Function() _scopeProvider;
  final Map<({String scope, DiscoverSource source}), Future<DiscoverRuleSet>>
  _loads = <({String scope, DiscoverSource source}), Future<DiscoverRuleSet>>{};

  DiscoverFeedRuleCache({String? Function()? scopeProvider})
    : _scopeProvider = scopeProvider ?? account.activeAccountScope;

  String _currentScopeKey() => recommendAccountScopeId(_scopeProvider());

  Future<DiscoverRuleSet> load(
    DiscoverSource source,
    Future<DiscoverRuleSet> Function() read,
  ) {
    final key = (scope: _currentScopeKey(), source: source);
    final cached = _loads[key];
    if (cached != null) return cached;
    final future = Future<DiscoverRuleSet>.sync(read);
    _loads[key] = future;
    return future.catchError((Object error, StackTrace stackTrace) {
      if (identical(_loads[key], future)) _loads.remove(key);
      Error.throwWithStackTrace(error, stackTrace);
    });
  }

  final ValueNotifier<int> version = ValueNotifier<int>(0);

  void invalidate(DiscoverSource source) {
    _loads.removeWhere((key, _) => key.source == source);
    version.value++;
  }

  void clear() {
    _loads.clear();
    version.value++;
  }
}

final discoverFeedRuleCache = DiscoverFeedRuleCache();

/// Builds the transient exclusion + keep-exception rule set combining Lab
/// Discover rules and bridged Reading Preferences.
DiscoverRuleSet buildFeedExclusionRuleSet({
  required DiscoverRuleSet rules,
  BridgedRecommendPreferences? bridgedPreferences,
}) {
  final bridgedRules =
      bridgedPreferences?.toExclusionRules() ?? const <DiscoverRule>[];
  if (!rules.hasExcludes && bridgedRules.isEmpty) {
    return DiscoverRuleSet.empty;
  }
  return DiscoverRuleSet(
    List<DiscoverRule>.unmodifiable(<DiscoverRule>[
      ...rules.excludes,
      ...bridgedRules,
      ...rules.keepExceptions,
    ]),
  );
}

/// Immutable evaluation snapshot for a loaded feed list.
class FeedExclusionEvaluation {
  static const FeedExclusionEvaluation empty = FeedExclusionEvaluation(
    excludedIds: <int>{},
    excludedUnknownIdComics: <ComicSimple>{},
    hiddenCount: 0,
  );

  final Set<int> excludedIds;
  final Set<ComicSimple> excludedUnknownIdComics;
  final int hiddenCount;

  const FeedExclusionEvaluation({
    required this.excludedIds,
    required this.excludedUnknownIdComics,
    required this.hiddenCount,
  });

  bool isExcluded(ComicSimple comic) => comic.id > 0
      ? excludedIds.contains(comic.id)
      : excludedUnknownIdComics.contains(comic);
}

/// Synchronously evaluates exclusion rules against already-loaded comics using
/// pre-hydrated local metadata. Performs zero I/O or network requests.
FeedExclusionEvaluation evaluateLoadedFeedExclusionsSync({
  required String origin,
  required DiscoverSource source,
  required List<ComicSimple> comics,
  required DiscoverRuleSet exclusions,
  required DiscoverTextMatcher matcher,
  required Map<String, DiscoverDetailMetadata> metadata,
  String channelKey = '',
  String channelLabel = '',
  int page = 1,
}) {
  if (comics.isEmpty || !exclusions.hasExcludes) {
    return FeedExclusionEvaluation.empty;
  }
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
  var hiddenCount = 0;
  for (final comic in comics) {
    if (comic.id > 0
        ? excludedIds.contains(comic.id)
        : excludedUnknownIdComics.contains(comic)) {
      hiddenCount++;
    }
  }
  return FeedExclusionEvaluation(
    excludedIds: Set<int>.unmodifiable(excludedIds),
    excludedUnknownIdComics: Set<ComicSimple>.unmodifiable(
      excludedUnknownIdComics,
    ),
    hiddenCount: hiddenCount,
  );
}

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
  ComicTagCache? tagCache,
  String channelKey = '',
  String channelLabel = '',
  int page = 1,
}) async {
  if (!enabled) {
    return comics;
  }
  final effectiveMetadataIndex = metadataIndex ?? discoverFilterMetadata;
  effectiveMetadataIndex.setRules(source, rules);
  if (bridgedPreferences != null) {
    effectiveMetadataIndex.setBridgedNeedsMetadata(
      bridgedPreferences.needsTagMetadata,
    );
  }
  final exclusions = buildFeedExclusionRuleSet(
    rules: rules,
    bridgedPreferences: bridgedPreferences,
  );
  if (comics.isEmpty || !exclusions.hasExcludes) {
    return comics;
  }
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
    tagCache: tagCache,
  );
  final evaluation = evaluateLoadedFeedExclusionsSync(
    origin: origin,
    source: source,
    comics: comics,
    exclusions: exclusions,
    matcher: matcher,
    metadata: metadata,
    channelKey: channelKey,
    channelLabel: channelLabel,
    page: page,
  );
  return List<ComicSimple>.unmodifiable([
    for (final comic in comics)
      if (!evaluation.isExcluded(comic)) comic,
  ]);
}
