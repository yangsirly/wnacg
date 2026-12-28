import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:wnacg/backend/account.dart' as account;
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

/// Coordinates passive Creator Watch observation (`observeHomeComics`) and
/// shared Discover + bridged Reading Preferences dependency accessors for
/// `HomeScreen`'s `FeedExclusionController`.
///
/// Local-only: performs zero network requests and enforces origin, account
/// scope, and caller freshness boundaries before triggering observation.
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
