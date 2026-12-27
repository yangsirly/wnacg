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
/// `filterLoadedFeed()` application for Home feed personalization.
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

  bool get discoverFeedExclusionsActive =>
      _discoverFeedExclusionsEnabledReader();

  Future<DiscoverRuleSet> loadSourceRules(DiscoverSource source) =>
      _loadSourceRules(source);

  Future<BridgedRecommendPreferences> loadBridgedPreferences() =>
      _loadBridgedPreferences();

  Future<DiscoverTextMatcher> ensureMatcherLoaded() => _ensureMatcherLoaded();

  DiscoverFilterMetadataIndex get metadataIndex => _metadataIndex;

  ComicTagCache? get tagCache => _tagCache;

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

  /// Runs passive Creator Watch observation for fetched Home comics without
  /// mutating or discarding excluded items.
  void observeHomeComics({
    required String origin,
    required List<ComicSimple> comics,
    required bool Function() isStillCurrent,
  }) {
    if (comics.isEmpty) {
      return;
    }
    final normalizedOrigin = normalizeDiscoverOrigin(origin);
    final scopeBefore = _accountScopeReader();
    if (!_isScopeCurrent(
      expectedOrigin: normalizedOrigin,
      expectedAccountScope: scopeBefore,
      isStillCurrent: isStillCurrent,
    )) {
      return;
    }
    unawaited(
      Future<void>.sync(
        () => _observeCreators(comics),
      ).catchError((Object _) {}),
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
      comics: allComics,
      isStillCurrent: isStillCurrent,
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
    required List<ComicSimple> comics,
    required bool Function() isStillCurrent,
  }) async {
    final normalizedOrigin = normalizeDiscoverOrigin(origin);
    final scopeBefore = _accountScopeReader();
    final fresh = _isScopeCurrent(
      expectedOrigin: normalizedOrigin,
      expectedAccountScope: scopeBefore,
      isStillCurrent: isStillCurrent,
    );
    if (!fresh) {
      return comics;
    }
    if (comics.isNotEmpty) {
      unawaited(
        Future<void>.sync(
          () => _observeCreators(comics),
        ).catchError((Object _) {}),
      );
    }

    final perSourceRules = <DiscoverSource, DiscoverRuleSet>{};
    late final BridgedRecommendPreferences bridged;
    if (_discoverFeedExclusionsEnabledReader()) {
      final sourceFutures = <Future<DiscoverRuleSet>>[
        for (final source in DiscoverSource.values)
          Future<DiscoverRuleSet>.sync(
            () => _loadSourceRules(source),
          ).catchError((Object _) => DiscoverRuleSet.empty),
      ];
      final bridgedFuture = _loadBridgedPreferences();
      final results = await Future.wait<Object>(<Future<Object>>[
        bridgedFuture,
        ...sourceFutures,
      ]);
      bridged = results[0] as BridgedRecommendPreferences;
      for (var i = 0; i < DiscoverSource.values.length; i++) {
        perSourceRules[DiscoverSource.values[i]] =
            results[i + 1] as DiscoverRuleSet;
      }
    } else {
      for (final source in DiscoverSource.values) {
        perSourceRules[source] = DiscoverRuleSet.empty;
      }
      bridged = await _loadBridgedPreferences();
    }
    if (!_isScopeCurrent(
      expectedOrigin: normalizedOrigin,
      expectedAccountScope: scopeBefore,
      isStillCurrent: isStillCurrent,
    )) {
      return comics;
    }

    final discoverActive = _discoverFeedExclusionsEnabledReader();
    final effectivePerSource = <DiscoverSource, DiscoverRuleSet>{};
    for (final source in DiscoverSource.values) {
      final effective = discoverActive
          ? (perSourceRules[source] ?? DiscoverRuleSet.empty)
          : DiscoverRuleSet.empty;
      effectivePerSource[source] = effective;
      _metadataIndex.setRules(source, effective);
    }
    _metadataIndex.setBridgedNeedsMetadata(bridged.needsTagMetadata);

    final combinedRules = _combineRules(effectivePerSource);
    final exclusionsActive =
        (discoverActive && combinedRules.hasExcludes) || bridged.hasExclusions;
    if (!exclusionsActive) {
      return comics;
    }

    final exclusions = buildFeedExclusionRuleSet(
      rules: combinedRules,
      bridgedPreferences: bridged,
    );
    if (comics.isEmpty || !exclusions.hasExcludes) {
      return comics;
    }

    final items = <DiscoverLoadedItem>[
      for (final comic in comics)
        DiscoverLoadedItem(
          origin: origin,
          source: DiscoverSource.updates,
          channelKey: 'home',
          channelLabel: '首页',
          page: 1,
          comic: comic,
        ),
    ];

    final matcherFuture = _ensureMatcherLoaded();
    final metadataFuture = loadDiscoverFilterMetadata(
      enabled: true,
      origin: origin,
      items: items,
      rules: exclusions,
      index: _metadataIndex,
      tagCache: _tagCache,
    );
    final results = await Future.wait<Object>(<Future<Object>>[
      matcherFuture,
      metadataFuture,
    ]);
    if (!_isScopeCurrent(
      expectedOrigin: normalizedOrigin,
      expectedAccountScope: scopeBefore,
      isStillCurrent: isStillCurrent,
    )) {
      return comics;
    }

    final matcher = results[0] as DiscoverTextMatcher;
    final metadata = results[1] as Map<String, DiscoverDetailMetadata>;
    final evaluation = evaluateLoadedFeedExclusionsSync(
      origin: origin,
      source: DiscoverSource.updates,
      comics: comics,
      exclusions: exclusions,
      matcher: matcher,
      metadata: metadata,
      channelKey: 'home',
      channelLabel: '首页',
      page: 1,
    );

    return List<ComicSimple>.unmodifiable(<ComicSimple>[
      for (final comic in comics)
        if (!evaluation.isExcluded(comic)) comic,
    ]);
  }

  DiscoverRuleSet _combineRules(
    Map<DiscoverSource, DiscoverRuleSet> perSource,
  ) {
    final merged = <DiscoverRule>[];
    for (final source in DiscoverSource.values) {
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
