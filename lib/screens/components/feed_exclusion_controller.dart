import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/discover/discover_access.dart';
import 'package:wnacg/lab/discover/discover_filter.dart';
import 'package:wnacg/lab/discover/discover_matcher.dart';
import 'package:wnacg/lab/discover/discover_models.dart';
import 'package:wnacg/lab/discover/discover_store.dart';
import 'package:wnacg/lab/discover/feed_exclusions.dart';
import 'package:wnacg/lab/discover/recommend_preference_bridge.dart';
import 'package:wnacg/lab/recommend/comic_tag_cache.dart';
import 'package:wnacg/lab/recommend/discovery_state_store.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';

class _LoadedScopeData {
  final String origin;
  final String channelKey;
  final String channelLabel;
  final List<ComicSimple> comics;

  const _LoadedScopeData({
    required this.origin,
    required this.channelKey,
    required this.channelLabel,
    required this.comics,
  });
}

class _ScopeEvaluationState {
  final Set<int> seenIds;
  final Set<int> excludedIds;
  final Set<ComicSimple> excludedUnknownIdComics;
  int hiddenCount;
  bool metadataStale = false;

  _ScopeEvaluationState({
    required this.seenIds,
    required this.excludedIds,
    required this.excludedUnknownIdComics,
    required this.hiddenCount,
  });

  factory _ScopeEvaluationState.empty() => _ScopeEvaluationState(
    seenIds: <int>{},
    excludedIds: <int>{},
    excludedUnknownIdComics: <ComicSimple>{},
    hiddenCount: 0,
  );

  bool isExcluded(ComicSimple comic) => comic.id > 0
      ? excludedIds.contains(comic.id)
      : excludedUnknownIdComics.contains(comic);
}

/// Shared feed-exclusion state controller for Home ([HomeScreen]), Updates
/// ([BrowserScreen]), and Ranking ([RankScreen]).
///
/// Evaluates exclusion rules locally and read-only over loaded feed items,
/// tracks hidden counts per scope (e.g., Home, Updates feed, or each Ranking
/// period tab), manages the per-tab temporary show-all toggle, and listens to
/// [labTagRecommendController], [discoverFeedExclusionsOptIn],
/// [discoverEnabled], and [discoverFeedRuleCache.version] so mounted feeds
/// re-filter immediately in memory with zero extra network requests.
class FeedExclusionController extends ChangeNotifier {
  final DiscoverSource source;
  final List<DiscoverSource> sources;
  final TagRecommendController _recommendController;
  final RecommendPreferenceBridge _preferenceBridge;
  final DiscoverFilterMetadataIndex? _metadataIndex;
  final DiscoverFilterMetadataIndex Function()? _metadataIndexProvider;
  final ComicTagCache? _tagCache;
  final ComicTagCache? Function()? _tagCacheProvider;
  final bool Function() _discoverFeedExclusionsEnabledReader;
  final Future<DiscoverRuleSet> Function(DiscoverSource source)
  _loadSourceRules;
  final Future<BridgedRecommendPreferences> Function() _loadBridgedPreferences;
  final Future<DiscoverTextMatcher> Function() _ensureMatcherLoaded;
  final int _maxMetadataCacheEntries;

  DiscoverRuleSet _activeExclusions = DiscoverRuleSet.empty;
  DiscoverTextMatcher _matcher = discoverMatcherProvider.current;
  Set<String> _exemptTagQueries = const <String>{};
  late PreparedDiscoverExclusionRules _preparedRules = _matcher
      .prepareExclusionRules(_effectiveExclusions());
  bool _hasActiveExclusions = false;
  bool _showAllExcluded = false;
  int _filterRevision = 0;
  int _refreshGeneration = 0;
  bool _refreshScheduled = false;
  bool _disposed = false;

  int _debugEvaluatedComicCount = 0;
  int _debugScopeEvaluationCount = 0;

  final LinkedHashMap<String, DiscoverDetailMetadata> _metadataCache =
      LinkedHashMap<String, DiscoverDetailMetadata>();
  final Map<String, _LoadedScopeData> _loadedByScope =
      <String, _LoadedScopeData>{};
  final Map<String, _ScopeEvaluationState> _evaluationsByScope =
      <String, _ScopeEvaluationState>{};
  final Map<String, ({int revision, bool Function(ComicSimple) filter})>
  _itemFilterCache =
      <String, ({int revision, bool Function(ComicSimple) filter})>{};

  FeedExclusionController({
    required this.source,
    List<DiscoverSource>? sources,
    TagRecommendController? recommendController,
    RecommendPreferenceBridge? preferenceBridge,
    DiscoverFilterMetadataIndex? metadataIndex,
    DiscoverFilterMetadataIndex Function()? metadataIndexProvider,
    ComicTagCache? tagCache,
    ComicTagCache? Function()? tagCacheProvider,
    bool Function()? discoverFeedExclusionsEnabledReader,
    Future<DiscoverRuleSet> Function(DiscoverSource source)? loadSourceRules,
    Future<BridgedRecommendPreferences> Function()? loadBridgedPreferences,
    Future<DiscoverTextMatcher> Function()? ensureMatcherLoaded,
    Iterable<String> exemptTagQueries = const <String>[],
    int maxMetadataCacheEntries = 600,
  }) : sources = List<DiscoverSource>.unmodifiable(
         sources == null || sources.isEmpty
             ? <DiscoverSource>[source]
             : sources,
       ),
       _recommendController = recommendController ?? labTagRecommendController,
       _preferenceBridge = preferenceBridge ?? recommendPreferenceBridge,
       _metadataIndex = metadataIndex,
       _metadataIndexProvider = metadataIndexProvider,
       _tagCache = tagCache,
       _tagCacheProvider = tagCacheProvider,
       _discoverFeedExclusionsEnabledReader =
           discoverFeedExclusionsEnabledReader ??
           (() => discoverFeedExclusionsEnabled),
       _loadSourceRules =
           loadSourceRules ??
           ((s) => discoverFeedRuleCache.load(
             s,
             () => discoverRuleRepository.load(s),
           )),
       _loadBridgedPreferences =
           loadBridgedPreferences ??
           (() => (preferenceBridge ?? recommendPreferenceBridge)
               .loadForFiltering()),
       _ensureMatcherLoaded =
           ensureMatcherLoaded ??
           (() => discoverMatcherProvider.ensureLoaded()),
       _maxMetadataCacheEntries = maxMetadataCacheEntries {
    _exemptTagQueries = _normalizeExemptTagQueries(exemptTagQueries);
    _recommendController.addListener(_onPreferencesChanged);
    _preferenceBridge.addListener(_onPreferencesChanged);
    discoverFeedExclusionsOptIn.addListener(_onPreferencesChanged);
    discoverEnabled.addListener(_onPreferencesChanged);
    discoverFeedRuleCache.version.addListener(_onPreferencesChanged);
    DiscoveryStateStore.changes.addListener(_onPreferencesChanged);
  }

  /// Total number of comic rule evaluations performed since construction or
  /// [debugResetEvaluationCountersForTest].
  @visibleForTesting
  int get debugEvaluatedComicCount => _debugEvaluatedComicCount;

  /// Total number of full scope evaluations performed since construction or
  /// [debugResetEvaluationCountersForTest].
  @visibleForTesting
  int get debugScopeEvaluationCount => _debugScopeEvaluationCount;

  /// Resets test instrumentation counters.
  @visibleForTesting
  void debugResetEvaluationCountersForTest() {
    _debugEvaluatedComicCount = 0;
    _debugScopeEvaluationCount = 0;
  }

  bool get showAllExcluded => _showAllExcluded;

  bool get hasActiveExclusions =>
      _hasActiveExclusions && !_preparedRules.isEmpty;

  int hiddenCountFor(String scopeKey) =>
      _evaluationsByScope[scopeKey]?.hiddenCount ?? 0;

  /// Updates the exact explicitly requested tag or positive search query terms
  /// that should be exempted from automatic [DiscoverRuleTarget.tag] hiding
  /// while keeping dismissed/disliked works and all other blocked tags active.
  void setExemptTagQueries(Iterable<String> queries) {
    if (_disposed) {
      return;
    }
    final next = _normalizeExemptTagQueries(queries);
    if (setEquals(next, _exemptTagQueries)) {
      return;
    }
    _exemptTagQueries = next;
    _rebuildPreparedRules();
    _reevaluateAllScopes();
    _bumpFilterRevision();
    notifyListeners();
  }

  /// Returns whether [comic] is currently excluded by saved feed exclusion
  /// rules for [scopeKey], ignoring temporary show-all state.
  bool isComicExcluded(String scopeKey, ComicSimple comic) {
    if (!hasActiveExclusions) {
      return false;
    }
    final eval = _evaluationsByScope[scopeKey];
    if (eval != null) {
      return eval.isExcluded(comic);
    }
    final scope = _loadedByScope[scopeKey];
    final item = DiscoverLoadedItem(
      origin: scope?.origin ?? '',
      source: source,
      channelKey: scope?.channelKey ?? '',
      channelLabel: scope?.channelLabel ?? '',
      page: 1,
      comic: comic,
    );
    return _matcher.isItemExcludedPrepared(
      item: item,
      prepared: _preparedRules,
      metadata: _metadataCache,
    );
  }

  /// Returns the [ComicPager.itemFilter] closure for [scopeKey], or `null`
  /// when exclusions are inactive or temporary show-all is enabled.
  ///
  /// The returned closure identity is cached per `(scopeKey, _filterRevision)`
  /// so [ComicPager._visibleData] keeps its fast-path cache hit during scroll
  /// and recomputes immediately whenever exclusions, metadata, or show-all
  /// state change.
  bool Function(ComicSimple)? itemFilterFor(String scopeKey) {
    if (!hasActiveExclusions || _showAllExcluded) {
      return null;
    }
    final cached = _itemFilterCache[scopeKey];
    if (cached != null && cached.revision == _filterRevision) {
      return cached.filter;
    }
    final revision = _filterRevision;
    bool filter(ComicSimple comic) => !isComicExcluded(scopeKey, comic);

    _itemFilterCache[scopeKey] = (revision: revision, filter: filter);
    return filter;
  }

  void setShowAllExcluded(bool value) {
    if (_disposed || _showAllExcluded == value) {
      return;
    }
    _showAllExcluded = value;
    _bumpFilterRevision();
    notifyListeners();
  }

  void toggleShowAllExcluded() => setShowAllExcluded(!_showAllExcluded);

  void resetShowAllExcluded() {
    if (_disposed || !_showAllExcluded) {
      return;
    }
    _showAllExcluded = false;
    _bumpFilterRevision();
    notifyListeners();
  }

  void clearScope(String scopeKey, {bool resetShowAll = false}) {
    if (_disposed) {
      return;
    }
    final hadScope =
        _loadedByScope.remove(scopeKey) != null ||
        _evaluationsByScope.remove(scopeKey) != null;
    _itemFilterCache.remove(scopeKey);
    final showAllChanged = resetShowAll && _showAllExcluded;
    if (showAllChanged) {
      _showAllExcluded = false;
      _bumpFilterRevision();
    }
    if (hadScope || showAllChanged) {
      notifyListeners();
    }
  }

  void clearAllScopes({bool resetShowAll = true}) {
    if (_disposed) {
      return;
    }
    final hadAny =
        _loadedByScope.isNotEmpty ||
        _evaluationsByScope.isNotEmpty ||
        _metadataCache.isNotEmpty;
    _loadedByScope.clear();
    _evaluationsByScope.clear();
    _itemFilterCache.clear();
    _metadataCache.clear();
    final showAllChanged = resetShowAll && _showAllExcluded;
    if (showAllChanged) {
      _showAllExcluded = false;
      _bumpFilterRevision();
    }
    if (hadAny || showAllChanged) {
      notifyListeners();
    }
  }

  /// Pre-hydrates exclusion rules, matcher tables, and local tag/history
  /// metadata for a freshly fetched page before [ComicPager] receives the
  /// unfiltered [FetchComicResult].
  Future<void> preparePage({
    required String origin,
    required String scopeKey,
    required List<ComicSimple> comics,
    String channelKey = '',
    String channelLabel = '',
    int page = 1,
    bool Function()? isStillCurrent,
  }) async {
    if (_disposed) {
      return;
    }
    var generation = _refreshGeneration;
    var loaded = await _loadRuleState();
    if (_disposed || (isStillCurrent != null && !isStillCurrent())) {
      return;
    }
    if (generation != _refreshGeneration) {
      generation = _refreshGeneration;
      loaded = await _loadRuleState();
      if (_disposed || (isStillCurrent != null && !isStillCurrent())) {
        return;
      }
    }
    _applyRuleState(loaded);
    if (!loaded.active) {
      return;
    }
    final matcherFuture = _ensureMatcherLoaded();
    Future<Map<String, DiscoverDetailMetadata>>? metadataFuture;
    if (comics.isNotEmpty) {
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
      metadataFuture = loadDiscoverFilterMetadata(
        enabled: true,
        origin: origin,
        items: items,
        rules: _effectiveExclusions(),
        index: _resolveMetadataIndex(),
        tagCache: _resolveTagCache(),
      );
    }
    late final DiscoverTextMatcher matcher;
    Map<String, DiscoverDetailMetadata>? hydrated;
    if (metadataFuture != null) {
      final results = await Future.wait<Object>(<Future<Object>>[
        matcherFuture,
        metadataFuture,
      ]);
      matcher = results[0] as DiscoverTextMatcher;
      hydrated = results[1] as Map<String, DiscoverDetailMetadata>;
    } else {
      matcher = await matcherFuture;
    }
    if (_disposed ||
        generation != _refreshGeneration ||
        (isStillCurrent != null && !isStillCurrent())) {
      return;
    }
    final matcherChanged = !identical(_matcher, matcher);
    if (matcherChanged) {
      _matcher = matcher;
      _rebuildPreparedRules();
    }
    if (hydrated != null) {
      _mergeMetadata(hydrated);
    }
    if (matcherChanged) {
      _reevaluateAllScopes();
      _bumpFilterRevision();
      notifyListeners();
    }
  }

  /// Synchronizes the exact unfiltered loaded items currently held by
  /// [ComicPager] for [scopeKey], recomputing hidden counts synchronously.
  void syncLoadedItems(
    String scopeKey,
    List<ComicSimple> comics, {
    required String origin,
    String channelKey = '',
    String channelLabel = '',
  }) {
    if (_disposed) {
      return;
    }
    final previousScope = _loadedByScope[scopeKey];
    final previousState = _evaluationsByScope[scopeKey];
    final nextScope = _LoadedScopeData(
      origin: origin,
      channelKey: channelKey,
      channelLabel: channelLabel,
      comics: comics,
    );
    _loadedByScope[scopeKey] = nextScope;

    if (previousScope != null &&
        previousState != null &&
        !previousState.metadataStale &&
        _isAppendOnlyUpdate(previousScope, nextScope)) {
      final addedHidden = _evaluateIncremental(
        scope: nextScope,
        state: previousState,
        startIndex: previousScope.comics.length,
      );
      if (addedHidden > 0) {
        _bumpFilterRevision();
        notifyListeners();
      }
      return;
    }

    final previousHidden = previousState?.hiddenCount ?? 0;
    final nextState = _evaluateScopeFull(nextScope);
    _evaluationsByScope[scopeKey] = nextState;
    final evalChanged =
        previousHidden != nextState.hiddenCount ||
        previousState == null ||
        !setEquals(previousState.excludedIds, nextState.excludedIds) ||
        !setEquals(
          previousState.excludedUnknownIdComics,
          nextState.excludedUnknownIdComics,
        );
    if (evalChanged) {
      _bumpFilterRevision();
      notifyListeners();
    }
  }

  void _onPreferencesChanged() {
    if (_disposed || _refreshScheduled) {
      return;
    }
    _refreshScheduled = true;
    scheduleMicrotask(() {
      _refreshScheduled = false;
      if (_disposed) {
        return;
      }
      unawaited(refreshExclusions());
    });
  }

  /// Reloads local exclusion rules and bridged preferences and re-evaluates
  /// all currently loaded scopes in memory with zero network requests.
  Future<void> refreshExclusions() async {
    if (_disposed) {
      return;
    }
    final generation = ++_refreshGeneration;
    final loaded = await _loadRuleState();
    if (_disposed || generation != _refreshGeneration) {
      return;
    }
    _applyRuleState(loaded, reevaluate: false);
    if (!loaded.active) {
      if (_showAllExcluded) {
        _showAllExcluded = false;
      }
      _reevaluateAllScopes();
      _bumpFilterRevision();
      notifyListeners();
      return;
    }
    final matcherFuture = _ensureMatcherLoaded();
    final scopesToHydrate = _loadedByScope.values
        .where((scope) => scope.comics.isNotEmpty)
        .toList(growable: false);
    final metadataFutures = <Future<Map<String, DiscoverDetailMetadata>>>[
      for (final scope in scopesToHydrate)
        loadDiscoverFilterMetadata(
          enabled: true,
          origin: scope.origin,
          items: <DiscoverLoadedItem>[
            for (final comic in scope.comics)
              DiscoverLoadedItem(
                origin: scope.origin,
                source: source,
                channelKey: scope.channelKey,
                channelLabel: scope.channelLabel,
                page: 1,
                comic: comic,
              ),
          ],
          rules: _effectiveExclusions(),
          index: _resolveMetadataIndex(),
          tagCache: _resolveTagCache(),
        ),
    ];
    final results = await Future.wait<Object>(<Future<Object>>[
      matcherFuture,
      ...metadataFutures,
    ]);
    if (_disposed || generation != _refreshGeneration) {
      return;
    }
    final matcher = results[0] as DiscoverTextMatcher;
    if (!identical(_matcher, matcher)) {
      _matcher = matcher;
      _rebuildPreparedRules();
    }
    for (var i = 1; i < results.length; i++) {
      _mergeMetadata(results[i] as Map<String, DiscoverDetailMetadata>);
    }
    _reevaluateAllScopes();
    _bumpFilterRevision();
    notifyListeners();
  }

  DiscoverFilterMetadataIndex? _resolveMetadataIndex() =>
      _metadataIndex ?? _metadataIndexProvider?.call();

  ComicTagCache? _resolveTagCache() => _tagCache ?? _tagCacheProvider?.call();

  DiscoverRuleSet _combineSourceRules(
    Map<DiscoverSource, DiscoverRuleSet> perSource,
  ) {
    if (sources.length == 1) {
      return perSource[sources.first] ?? DiscoverRuleSet.empty;
    }
    final merged = <DiscoverRule>[];
    for (final s in sources) {
      final ruleSet = perSource[s] ?? DiscoverRuleSet.empty;
      for (final rule in ruleSet.rules) {
        if (rule.kind != DiscoverRuleKind.exclude &&
            rule.kind != DiscoverRuleKind.keepException) {
          continue;
        }
        merged.add(rule.copyWith(id: '${s.id}:${rule.id}'));
      }
    }
    return DiscoverRuleSet(merged);
  }

  Future<({bool active, DiscoverRuleSet exclusions})> _loadRuleState() async {
    final perSourceRules = <DiscoverSource, DiscoverRuleSet>{};
    late final BridgedRecommendPreferences bridged;
    if (_discoverFeedExclusionsEnabledReader()) {
      final sourceFutures = <Future<DiscoverRuleSet>>[
        for (final s in sources)
          Future<DiscoverRuleSet>.sync(
            () => _loadSourceRules(s),
          ).catchError((Object _) => DiscoverRuleSet.empty),
      ];
      final bridgedFuture = _loadBridgedPreferences();
      final results = await Future.wait<Object>(<Future<Object>>[
        bridgedFuture,
        ...sourceFutures,
      ]);
      bridged = results[0] as BridgedRecommendPreferences;
      for (var i = 0; i < sources.length; i++) {
        perSourceRules[sources[i]] = results[i + 1] as DiscoverRuleSet;
      }
    } else {
      for (final s in sources) {
        perSourceRules[s] = DiscoverRuleSet.empty;
      }
      bridged = await _loadBridgedPreferences();
    }
    final discoverActive = _discoverFeedExclusionsEnabledReader();
    final effectiveMetadataIndex =
        _resolveMetadataIndex() ?? discoverFilterMetadata;
    final effectivePerSource = <DiscoverSource, DiscoverRuleSet>{};
    for (final s in sources) {
      final effective = discoverActive
          ? (perSourceRules[s] ?? DiscoverRuleSet.empty)
          : DiscoverRuleSet.empty;
      effectivePerSource[s] = effective;
      effectiveMetadataIndex.setFeedExclusionRules(s, effective);
    }
    effectiveMetadataIndex.setFeedExclusionBridgedNeedsMetadata(
      bridged.needsTagMetadata,
    );
    final effectiveRules = _combineSourceRules(effectivePerSource);
    final active =
        (discoverActive && effectiveRules.hasExcludes) || bridged.hasExclusions;
    final exclusions = active
        ? buildFeedExclusionRuleSet(
            rules: effectiveRules,
            bridgedPreferences: bridged,
          )
        : DiscoverRuleSet.empty;
    return (active: active, exclusions: exclusions);
  }

  void _applyRuleState(
    ({bool active, DiscoverRuleSet exclusions}) loaded, {
    bool reevaluate = true,
  }) {
    final changed =
        _hasActiveExclusions != loaded.active ||
        !listEquals(_activeExclusions.rules, loaded.exclusions.rules);
    _hasActiveExclusions = loaded.active;
    _activeExclusions = loaded.exclusions;
    if (!loaded.active && _showAllExcluded) {
      _showAllExcluded = false;
    }
    if (changed) {
      _rebuildPreparedRules();
      if (reevaluate) {
        _reevaluateAllScopes();
        _bumpFilterRevision();
        notifyListeners();
      }
    }
  }

  static Set<String> _normalizeExemptTagQueries(Iterable<String> queries) {
    final normalized = <String>{};
    for (final raw in queries) {
      final cleaned = DiscoverTextMatcher.normalizeRaw(raw);
      if (cleaned.isNotEmpty) {
        normalized.add(cleaned);
      }
    }
    return normalized.isEmpty
        ? const <String>{}
        : Set<String>.unmodifiable(normalized);
  }

  DiscoverRuleSet _effectiveExclusions() {
    if (!_hasActiveExclusions || _activeExclusions.isEmpty) {
      return DiscoverRuleSet.empty;
    }
    if (_exemptTagQueries.isEmpty) {
      return _activeExclusions;
    }
    final foldedExempts = _matcher.supportsZhScriptFolding
        ? <String>{
            for (final raw in _exemptTagQueries)
              if (_matcher.foldRaw(raw).isNotEmpty) _matcher.foldRaw(raw),
          }
        : const <String>{};
    final filtered = <DiscoverRule>[];
    for (final rule in _activeExclusions.rules) {
      if (rule.kind == DiscoverRuleKind.exclude &&
          rule.target == DiscoverRuleTarget.tag) {
        final rawKeyword = DiscoverTextMatcher.normalizeRaw(rule.keyword);
        if (rawKeyword.isNotEmpty && _exemptTagQueries.contains(rawKeyword)) {
          continue;
        }
        if (foldedExempts.isNotEmpty) {
          final foldedKeyword = _matcher.foldRaw(rawKeyword);
          if (foldedKeyword.isNotEmpty &&
              foldedExempts.contains(foldedKeyword)) {
            continue;
          }
        }
      }
      filtered.add(rule);
    }
    return filtered.isEmpty
        ? DiscoverRuleSet.empty
        : DiscoverRuleSet(List<DiscoverRule>.unmodifiable(filtered));
  }

  void _rebuildPreparedRules() {
    final effective = _effectiveExclusions();
    _preparedRules = effective.hasExcludes
        ? _matcher.prepareExclusionRules(effective)
        : _matcher.prepareExclusionRules(DiscoverRuleSet.empty);
  }

  bool _isAppendOnlyUpdate(_LoadedScopeData previous, _LoadedScopeData next) {
    if (previous.origin != next.origin ||
        previous.channelKey != next.channelKey ||
        previous.channelLabel != next.channelLabel) {
      return false;
    }
    final prevComics = previous.comics;
    final nextComics = next.comics;
    if (prevComics.isEmpty || nextComics.length <= prevComics.length) {
      return false;
    }
    for (var i = 0; i < prevComics.length; i++) {
      final prevComic = prevComics[i];
      final nextComic = nextComics[i];
      if (!identical(prevComic, nextComic) && prevComic != nextComic) {
        return false;
      }
    }
    return true;
  }

  int _evaluateIncremental({
    required _LoadedScopeData scope,
    required _ScopeEvaluationState state,
    required int startIndex,
  }) {
    if (!_hasActiveExclusions ||
        _preparedRules.isEmpty ||
        startIndex >= scope.comics.length) {
      return 0;
    }
    var addedHidden = 0;
    for (var i = startIndex; i < scope.comics.length; i++) {
      final comic = scope.comics[i];
      if (comic.id > 0) {
        if (!state.seenIds.add(comic.id)) {
          if (state.excludedIds.contains(comic.id)) {
            state.hiddenCount++;
            addedHidden++;
          }
          continue;
        }
        _debugEvaluatedComicCount++;
        final item = DiscoverLoadedItem(
          origin: scope.origin,
          source: source,
          channelKey: scope.channelKey,
          channelLabel: scope.channelLabel,
          page: 1,
          comic: comic,
        );
        if (_matcher.isItemExcludedPrepared(
          item: item,
          prepared: _preparedRules,
          metadata: _metadataCache,
        )) {
          state.excludedIds.add(comic.id);
          state.hiddenCount++;
          addedHidden++;
        }
      } else {
        _debugEvaluatedComicCount++;
        final item = DiscoverLoadedItem(
          origin: scope.origin,
          source: source,
          channelKey: scope.channelKey,
          channelLabel: scope.channelLabel,
          page: 1,
          comic: comic,
        );
        if (_matcher.isItemExcludedPrepared(
          item: item,
          prepared: _preparedRules,
          metadata: _metadataCache,
        )) {
          state.excludedUnknownIdComics.add(comic);
          state.hiddenCount++;
          addedHidden++;
        }
      }
    }
    return addedHidden;
  }

  _ScopeEvaluationState _evaluateScopeFull(_LoadedScopeData scope) {
    _debugScopeEvaluationCount++;
    final state = _ScopeEvaluationState.empty();
    if (!_hasActiveExclusions ||
        _preparedRules.isEmpty ||
        scope.comics.isEmpty) {
      return state;
    }
    _evaluateIncremental(scope: scope, state: state, startIndex: 0);
    return state;
  }

  void _reevaluateAllScopes() {
    for (final entry in _loadedByScope.entries) {
      _evaluationsByScope[entry.key] = _evaluateScopeFull(entry.value);
    }
  }

  void _mergeMetadata(Map<String, DiscoverDetailMetadata> hydrated) {
    if (hydrated.isEmpty) {
      return;
    }
    final updatedIdsByOrigin = <String, Set<int>>{};
    for (final entry in hydrated.entries) {
      _metadataCache.remove(entry.key);
      _metadataCache[entry.key] = entry.value;
      final hashIndex = entry.key.lastIndexOf('#');
      if (hashIndex > 0 && hashIndex + 1 < entry.key.length) {
        final comicId = int.tryParse(entry.key.substring(hashIndex + 1));
        if (comicId != null && comicId > 0) {
          final origin = entry.key.substring(0, hashIndex);
          (updatedIdsByOrigin[origin] ??= <int>{}).add(comicId);
        }
      }
    }
    while (_metadataCache.length > _maxMetadataCacheEntries) {
      _metadataCache.remove(_metadataCache.keys.first);
    }
    if (updatedIdsByOrigin.isNotEmpty) {
      for (final entry in _loadedByScope.entries) {
        final updatedIds = updatedIdsByOrigin[entry.value.origin];
        if (updatedIds == null) continue;
        final state = _evaluationsByScope[entry.key];
        if (state == null || state.metadataStale) continue;
        for (final id in updatedIds) {
          if (state.seenIds.contains(id)) {
            state.metadataStale = true;
            break;
          }
        }
      }
    }
  }

  void _bumpFilterRevision() {
    _filterRevision++;
    _itemFilterCache.clear();
  }

  @override
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _recommendController.removeListener(_onPreferencesChanged);
    _preferenceBridge.removeListener(_onPreferencesChanged);
    discoverFeedExclusionsOptIn.removeListener(_onPreferencesChanged);
    discoverEnabled.removeListener(_onPreferencesChanged);
    discoverFeedRuleCache.version.removeListener(_onPreferencesChanged);
    DiscoveryStateStore.changes.removeListener(_onPreferencesChanged);
    super.dispose();
  }
}
