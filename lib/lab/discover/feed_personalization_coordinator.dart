import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/home.dart' as home_backend;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/lab/recommend/comic_tag_cache.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart'
    show recommendAccountScopeId;

import 'creator_watch.dart';
import 'discover_filter.dart';
import 'discover_matcher.dart';
import 'discover_models.dart';
import 'discover_store.dart';
import 'feed_exclusions.dart';
import 'recommend_preference_bridge.dart';

typedef FeedCreatorObserver = Future<void> Function(List<ComicSimple> comics);
typedef FeedRuleLoader =
    Future<DiscoverRuleSet> Function(DiscoverSource source);

/// Coordinates passive Creator Watch observation, Discover + bridged Reading
/// Preferences exclusion loading, `discoverFilterMetadata` synchronization, and
/// `filterLoadedFeed()` application across primary browse surfaces (Home,
/// Updates, Rank).
///
/// Local-only: performs zero network requests and enforces origin, account
/// scope, and caller freshness boundaries across every async step.
class FeedPersonalizationCoordinator {
  final FeedCreatorObserver _observeCreators;
  final bool Function() _discoverFeedExclusionsEnabledReader;
  final FeedRuleLoader _loadSourceRules;
  final Future<BridgedRecommendPreferences> Function() _loadBridgedPreferences;
  final Future<DiscoverTextMatcher> Function() _ensureMatcherLoaded;
  final DiscoverFilterMetadataIndex _metadataIndex;
  final ComicTagCache? _tagCache;
  final String Function() _hostReader;
  final String Function() _accountScopeReader;

  FeedPersonalizationCoordinator({
    FeedCreatorObserver? observeCreators,
    bool Function()? discoverFeedExclusionsEnabledReader,
    FeedRuleLoader? loadSourceRules,
    Future<BridgedRecommendPreferences> Function()? loadBridgedPreferences,
    Future<DiscoverTextMatcher> Function()? ensureMatcherLoaded,
    DiscoverFilterMetadataIndex? metadataIndex,
    ComicTagCache? tagCache,
    String Function()? hostReader,
    String Function()? accountScopeReader,
  }) : _observeCreators = observeCreators ?? observeLoadedCreatorPage,
       _discoverFeedExclusionsEnabledReader =
           discoverFeedExclusionsEnabledReader ??
           (() => discoverFeedExclusionsEnabled),
       _loadSourceRules =
           loadSourceRules ??
           ((source) => discoverFeedRuleCache.load(
             source,
             () => discoverRuleRepository.load(source),
           )),
       _loadBridgedPreferences =
           loadBridgedPreferences ??
           (() => recommendPreferenceBridge.loadForFiltering()),
       _ensureMatcherLoaded =
           ensureMatcherLoaded ??
           (() => discoverMatcherProvider.ensureLoaded()),
       _metadataIndex = metadataIndex ?? discoverFilterMetadata,
       _tagCache = tagCache,
       _hostReader = hostReader ?? (() => host_config.host),
       _accountScopeReader =
           accountScopeReader ??
           (() => recommendAccountScopeId(account.activeAccountScope()));

  bool _isScopeCurrent({
    required String expectedOrigin,
    required String expectedAccountScope,
    required bool Function() isStillCurrent,
  }) {
    if (!isStillCurrent()) {
      return false;
    }
    if (normalizeDiscoverOrigin(_hostReader()) != expectedOrigin) {
      return false;
    }
    if (_accountScopeReader() != expectedAccountScope) {
      return false;
    }
    return true;
  }

  /// Runs passive Creator Watch observation and optional exclusion filtering
  /// for a single-source feed page (Updates or Rank).
  Future<List<ComicSimple>> personalizeFeedPage({
    required String origin,
    required DiscoverSource source,
    required List<ComicSimple> comics,
    required bool Function() isStillCurrent,
    bool applyExclusions = true,
    String channelKey = '',
    String channelLabel = '',
    int page = 1,
  }) {
    return _personalizeComics(
      origin: origin,
      sources: <DiscoverSource>[source],
      filterSource: source,
      comics: comics,
      isStillCurrent: isStillCurrent,
      applyExclusions: applyExclusions,
      channelKey: channelKey,
      channelLabel: channelLabel,
      page: page,
    );
  }

  /// Runs passive Creator Watch observation and cross-source exclusion
  /// filtering for a fetched [home_backend.HomePageResult], filtering each
  /// [home_backend.HomeSection] item list and omitting any section whose
  /// visible items become empty.
  Future<home_backend.HomePageResult> personalizeHomePage({
    required String origin,
    required home_backend.HomePageResult pageResult,
    required bool Function() isStillCurrent,
  }) async {
    final allComics = <ComicSimple>[
      for (final section in pageResult.sections)
        for (final item in section.items) item.comic,
    ];
    if (allComics.isEmpty) {
      return pageResult;
    }

    final visibleComics = await _personalizeComics(
      origin: origin,
      sources: DiscoverSource.values,
      filterSource: DiscoverSource.updates,
      comics: allComics,
      isStillCurrent: isStillCurrent,
      applyExclusions: true,
      channelKey: 'home',
      channelLabel: '首页',
      page: 1,
    );

    if (identical(visibleComics, allComics)) {
      return pageResult;
    }

    final visibleIds = <int>{
      for (final comic in visibleComics)
        if (comic.id > 0) comic.id,
    };
    final visibleUnknownIdComics = <ComicSimple>{
      for (final comic in visibleComics)
        if (comic.id <= 0) comic,
    };

    final filteredSections = <home_backend.HomeSection>[];
    for (final section in pageResult.sections) {
      final visibleItems = <home_backend.HomeComicItem>[
        for (final item in section.items)
          if (item.comic.id > 0
              ? visibleIds.contains(item.comic.id)
              : visibleUnknownIdComics.contains(item.comic))
            item,
      ];
      if (visibleItems.isEmpty) {
        continue;
      }
      filteredSections.add(
        home_backend.HomeSection(
          id: section.id,
          title: section.title,
          morePath: section.morePath,
          cateId: section.cateId,
          items: List<home_backend.HomeComicItem>.unmodifiable(visibleItems),
        ),
      );
    }

    return home_backend.HomePageResult(
      sections: List<home_backend.HomeSection>.unmodifiable(filteredSections),
      sourceUri: pageResult.sourceUri,
    );
  }

  Future<List<ComicSimple>> _personalizeComics({
    required String origin,
    required List<DiscoverSource> sources,
    required DiscoverSource filterSource,
    required List<ComicSimple> comics,
    required bool Function() isStillCurrent,
    required bool applyExclusions,
    required String channelKey,
    required String channelLabel,
    required int page,
  }) async {
    final normalizedOrigin = normalizeDiscoverOrigin(origin);
    final scopeBefore = _accountScopeReader();
    final fresh = _isScopeCurrent(
      expectedOrigin: normalizedOrigin,
      expectedAccountScope: scopeBefore,
      isStillCurrent: isStillCurrent,
    );
    if (fresh && comics.isNotEmpty) {
      unawaited(
        Future<void>.sync(
          () => _observeCreators(comics),
        ).catchError((Object _) {}),
      );
    }
    if (!applyExclusions || !fresh) {
      return comics;
    }

    final perSourceRules = <DiscoverSource, DiscoverRuleSet>{};
    if (_discoverFeedExclusionsEnabledReader()) {
      for (final source in sources) {
        try {
          perSourceRules[source] = await _loadSourceRules(source);
        } catch (_) {
          perSourceRules[source] = DiscoverRuleSet.empty;
        }
        if (!_isScopeCurrent(
          expectedOrigin: normalizedOrigin,
          expectedAccountScope: scopeBefore,
          isStillCurrent: isStillCurrent,
        )) {
          return comics;
        }
      }
    } else {
      for (final source in sources) {
        perSourceRules[source] = DiscoverRuleSet.empty;
      }
    }

    final bridged = await _loadBridgedPreferences();
    if (!_isScopeCurrent(
      expectedOrigin: normalizedOrigin,
      expectedAccountScope: scopeBefore,
      isStillCurrent: isStillCurrent,
    )) {
      return comics;
    }

    final discoverActive = _discoverFeedExclusionsEnabledReader();
    final effectivePerSource = <DiscoverSource, DiscoverRuleSet>{};
    for (final source in sources) {
      final effective = discoverActive
          ? (perSourceRules[source] ?? DiscoverRuleSet.empty)
          : DiscoverRuleSet.empty;
      effectivePerSource[source] = effective;
      _metadataIndex.setRules(source, effective);
    }
    _metadataIndex.setBridgedNeedsMetadata(bridged.needsTagMetadata);

    final combinedRules = _combineRules(sources, effectivePerSource);
    final exclusionsActive =
        (discoverActive && combinedRules.hasExcludes) || bridged.hasExclusions;
    if (!exclusionsActive) {
      return comics;
    }

    final matcher = await _ensureMatcherLoaded();
    if (!_isScopeCurrent(
      expectedOrigin: normalizedOrigin,
      expectedAccountScope: scopeBefore,
      isStillCurrent: isStillCurrent,
    )) {
      return comics;
    }

    final visible = await filterLoadedFeed(
      enabled: true,
      origin: origin,
      source: filterSource,
      comics: comics,
      rules: combinedRules,
      matcher: matcher,
      bridgedPreferences: bridged,
      metadataIndex: _metadataIndex,
      tagCache: _tagCache,
      channelKey: channelKey,
      channelLabel: channelLabel,
      page: page,
    );

    if (sources.length > 1 &&
        _isScopeCurrent(
          expectedOrigin: normalizedOrigin,
          expectedAccountScope: scopeBefore,
          isStillCurrent: isStillCurrent,
        )) {
      // Restore accurate per-source metadata flags after passing combined rules
      // through filterLoadedFeed under filterSource.
      for (final source in sources) {
        _metadataIndex.setRules(
          source,
          effectivePerSource[source] ?? DiscoverRuleSet.empty,
        );
      }
      _metadataIndex.setBridgedNeedsMetadata(bridged.needsTagMetadata);
    }

    return visible;
  }

  DiscoverRuleSet _combineRules(
    List<DiscoverSource> sources,
    Map<DiscoverSource, DiscoverRuleSet> perSource,
  ) {
    if (sources.length == 1) {
      return perSource[sources.first] ?? DiscoverRuleSet.empty;
    }
    final merged = <DiscoverRule>[];
    for (final source in sources) {
      final ruleSet = perSource[source] ?? DiscoverRuleSet.empty;
      for (final rule in ruleSet.rules) {
        if (rule.kind != DiscoverRuleKind.exclude &&
            rule.kind != DiscoverRuleKind.keepException) {
          continue;
        }
        merged.add(rule.copyWith(id: '${source.id}:${rule.id}'));
      }
    }
    return DiscoverRuleSet(merged);
  }
}

FeedPersonalizationCoordinator feedPersonalizationCoordinator =
    FeedPersonalizationCoordinator();

/// Replaces the global [feedPersonalizationCoordinator] for isolated tests.
@visibleForTesting
void configureFeedPersonalizationCoordinatorForTest(
  FeedPersonalizationCoordinator coordinator,
) {
  feedPersonalizationCoordinator = coordinator;
}

/// Restores the default [feedPersonalizationCoordinator] after tests.
@visibleForTesting
void resetFeedPersonalizationCoordinatorForTest() {
  feedPersonalizationCoordinator = FeedPersonalizationCoordinator();
}
