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

/// Shared feed-exclusion state controller for Updates ([BrowserScreen]) and
/// Ranking ([RankScreen]).
///
/// Evaluates exclusion rules locally and read-only over loaded [ComicPager]
/// items, tracks hidden counts per scope (e.g., Updates feed or each Ranking
/// period tab), manages the per-tab temporary show-all toggle, and listens to
/// [labTagRecommendController], [discoverFeedExclusionsOptIn],
/// [discoverEnabled], and [discoverFeedRuleCache.version] so mounted feeds
/// re-filter immediately in memory with zero extra network requests.
class FeedExclusionController extends ChangeNotifier {
  final DiscoverSource source;
  final TagRecommendController _recommendController;
  final DiscoverFilterMetadataIndex? _metadataIndex;
  final ComicTagCache? _tagCache;
  final int _maxMetadataCacheEntries;

  DiscoverRuleSet _activeExclusions = DiscoverRuleSet.empty;
  DiscoverTextMatcher _matcher = discoverMatcherProvider.current;
  bool _hasActiveExclusions = false;
  bool _showAllExcluded = false;
  int _filterRevision = 0;
  int _refreshGeneration = 0;
  bool _disposed = false;

  final LinkedHashMap<String, DiscoverDetailMetadata> _metadataCache =
      LinkedHashMap<String, DiscoverDetailMetadata>();
  final Map<String, _LoadedScopeData> _loadedByScope =
      <String, _LoadedScopeData>{};
  final Map<String, FeedExclusionEvaluation> _evaluationsByScope =
      <String, FeedExclusionEvaluation>{};
  final Map<String, ({int revision, bool Function(ComicSimple) filter})>
  _itemFilterCache =
      <String, ({int revision, bool Function(ComicSimple) filter})>{};

  FeedExclusionController({
    required this.source,
    TagRecommendController? recommendController,
    DiscoverFilterMetadataIndex? metadataIndex,
    ComicTagCache? tagCache,
    int maxMetadataCacheEntries = 600,
  }) : _recommendController = recommendController ?? labTagRecommendController,
       _metadataIndex = metadataIndex,
       _tagCache = tagCache,
       _maxMetadataCacheEntries = maxMetadataCacheEntries {
    _recommendController.addListener(_onPreferencesChanged);
    discoverFeedExclusionsOptIn.addListener(_onPreferencesChanged);
    discoverEnabled.addListener(_onPreferencesChanged);
    discoverFeedRuleCache.version.addListener(_onPreferencesChanged);
  }

  bool get showAllExcluded => _showAllExcluded;
  bool get hasActiveExclusions => _hasActiveExclusions;

  int hiddenCountFor(String scopeKey) =>
      _evaluationsByScope[scopeKey]?.hiddenCount ?? 0;

  bool shouldShowStatusStripFor(String scopeKey) =>
      hiddenCountFor(scopeKey) > 0 || _showAllExcluded;

  /// Returns the [ComicPager.itemFilter] closure for [scopeKey], or `null`
  /// when exclusions are inactive or temporary show-all is enabled.
  ///
  /// The returned closure identity is cached per `(scopeKey, _filterRevision)`
  /// so [ComicPager._visibleData] keeps its fast-path cache hit during scroll
  /// and recomputes immediately whenever exclusions, metadata, or show-all
  /// state change.
  bool Function(ComicSimple)? itemFilterFor(String scopeKey) {
    if (!_hasActiveExclusions || _showAllExcluded) {
      return null;
    }
    final cached = _itemFilterCache[scopeKey];
    if (cached != null && cached.revision == _filterRevision) {
      return cached.filter;
    }
    final revision = _filterRevision;
    bool filter(ComicSimple comic) {
      final eval = _evaluationsByScope[scopeKey];
      if (eval != null) {
        return !eval.isExcluded(comic);
      }
      final scope = _loadedByScope[scopeKey];
      final single = evaluateLoadedFeedExclusionsSync(
        origin: scope?.origin ?? '',
        source: source,
        comics: <ComicSimple>[comic],
        exclusions: _activeExclusions,
        matcher: _matcher,
        metadata: _metadataCache,
        channelKey: scope?.channelKey ?? '',
        channelLabel: scope?.channelLabel ?? '',
      );
      return !single.isExcluded(comic);
    }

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
    final generation = _refreshGeneration;
    final loaded = await _loadRuleState();
    if (_disposed ||
        generation != _refreshGeneration ||
        (isStillCurrent != null && !isStillCurrent())) {
      return;
    }
    _applyRuleState(loaded);
    if (!loaded.active) {
      return;
    }
    final matcher = await discoverMatcherProvider.ensureLoaded();
    if (_disposed ||
        generation != _refreshGeneration ||
        (isStillCurrent != null && !isStillCurrent())) {
      return;
    }
    final matcherChanged = !identical(_matcher, matcher);
    _matcher = matcher;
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
      final hydrated = await loadDiscoverFilterMetadata(
        enabled: true,
        origin: origin,
        items: items,
        rules: loaded.exclusions,
        index: _metadataIndex,
        tagCache: _tagCache,
      );
      if (_disposed ||
          generation != _refreshGeneration ||
          (isStillCurrent != null && !isStillCurrent())) {
        return;
      }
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
    final previousHidden = hiddenCountFor(scopeKey);
    final previousEval = _evaluationsByScope[scopeKey];
    _loadedByScope[scopeKey] = _LoadedScopeData(
      origin: origin,
      channelKey: channelKey,
      channelLabel: channelLabel,
      comics: comics,
    );
    final nextEval = _evaluateScope(_loadedByScope[scopeKey]!);
    _evaluationsByScope[scopeKey] = nextEval;
    final evalChanged =
        previousHidden != nextEval.hiddenCount ||
        previousEval == null ||
        !setEquals(previousEval.excludedIds, nextEval.excludedIds) ||
        !setEquals(
          previousEval.excludedUnknownIdComics,
          nextEval.excludedUnknownIdComics,
        );
    if (evalChanged) {
      _bumpFilterRevision();
      notifyListeners();
    }
  }

  void _onPreferencesChanged() {
    if (_disposed) {
      return;
    }
    unawaited(refreshExclusions());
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
    _applyRuleState(loaded);
    if (!loaded.active) {
      if (_showAllExcluded) {
        _showAllExcluded = false;
      }
      _reevaluateAllScopes();
      _bumpFilterRevision();
      notifyListeners();
      return;
    }
    final matcher = await discoverMatcherProvider.ensureLoaded();
    if (_disposed || generation != _refreshGeneration) {
      return;
    }
    _matcher = matcher;
    final scopesSnapshot = Map<String, _LoadedScopeData>.of(_loadedByScope);
    for (final scope in scopesSnapshot.values) {
      if (scope.comics.isEmpty) {
        continue;
      }
      final items = <DiscoverLoadedItem>[
        for (final comic in scope.comics)
          DiscoverLoadedItem(
            origin: scope.origin,
            source: source,
            channelKey: scope.channelKey,
            channelLabel: scope.channelLabel,
            page: 1,
            comic: comic,
          ),
      ];
      final hydrated = await loadDiscoverFilterMetadata(
        enabled: true,
        origin: scope.origin,
        items: items,
        rules: loaded.exclusions,
        index: _metadataIndex,
        tagCache: _tagCache,
      );
      if (_disposed || generation != _refreshGeneration) {
        return;
      }
      _mergeMetadata(hydrated);
    }
    _reevaluateAllScopes();
    _bumpFilterRevision();
    notifyListeners();
  }

  Future<({bool active, DiscoverRuleSet exclusions})> _loadRuleState() async {
    DiscoverRuleSet rules = DiscoverRuleSet.empty;
    if (discoverFeedExclusionsEnabled) {
      try {
        rules = await discoverFeedRuleCache.load(
          source,
          () => discoverRuleRepository.load(source),
        );
      } catch (_) {
        rules = DiscoverRuleSet.empty;
      }
    }
    final bridged = await recommendPreferenceBridge.loadForFiltering();
    final effectiveRules = discoverFeedExclusionsEnabled
        ? rules
        : DiscoverRuleSet.empty;
    final effectiveMetadataIndex = _metadataIndex ?? discoverFilterMetadata;
    effectiveMetadataIndex.setRules(source, effectiveRules);
    effectiveMetadataIndex.setBridgedNeedsMetadata(bridged.needsTagMetadata);
    final active = feedExclusionsActiveFor(
      discoverRules: effectiveRules,
      bridgedPreferences: bridged,
    );
    final exclusions = active
        ? buildFeedExclusionRuleSet(
            rules: effectiveRules,
            bridgedPreferences: bridged,
          )
        : DiscoverRuleSet.empty;
    return (active: active, exclusions: exclusions);
  }

  void _applyRuleState(({bool active, DiscoverRuleSet exclusions}) loaded) {
    final changed =
        _hasActiveExclusions != loaded.active ||
        !listEquals(_activeExclusions.rules, loaded.exclusions.rules);
    _hasActiveExclusions = loaded.active;
    _activeExclusions = loaded.exclusions;
    if (!loaded.active && _showAllExcluded) {
      _showAllExcluded = false;
    }
    if (changed) {
      _reevaluateAllScopes();
      _bumpFilterRevision();
      notifyListeners();
    }
  }

  FeedExclusionEvaluation _evaluateScope(_LoadedScopeData scope) {
    if (!_hasActiveExclusions || scope.comics.isEmpty) {
      return FeedExclusionEvaluation.empty;
    }
    return evaluateLoadedFeedExclusionsSync(
      origin: scope.origin,
      source: source,
      comics: scope.comics,
      exclusions: _activeExclusions,
      matcher: _matcher,
      metadata: _metadataCache,
      channelKey: scope.channelKey,
      channelLabel: scope.channelLabel,
    );
  }

  void _reevaluateAllScopes() {
    for (final entry in _loadedByScope.entries) {
      _evaluationsByScope[entry.key] = _evaluateScope(entry.value);
    }
  }

  void _mergeMetadata(Map<String, DiscoverDetailMetadata> hydrated) {
    for (final entry in hydrated.entries) {
      _metadataCache.remove(entry.key);
      _metadataCache[entry.key] = entry.value;
    }
    while (_metadataCache.length > _maxMetadataCacheEntries) {
      _metadataCache.remove(_metadataCache.keys.first);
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
    discoverFeedExclusionsOptIn.removeListener(_onPreferencesChanged);
    discoverEnabled.removeListener(_onPreferencesChanged);
    discoverFeedRuleCache.version.removeListener(_onPreferencesChanged);
    super.dispose();
  }
}
