// Bounded in-memory wide-discovery session for wnacg Lab.
//
// Attribution:
// - Original independent Dart implementation with zero new dependencies and no
//   direct network access; all tag-page requests go through the explicit
//   planner/loader handoff on user action.
// - Conceptual inspiration for wider tag interests and deeper-page discovery
//   acknowledges HongShi2333/jmcomic-next @ 50428f13efd23e359897972442afb0ebdd0c7dfd
//   (GPL-3.0) as read-only reference; no upstream source code was copied.

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:wnacg/backend/convert.dart' show ZhConverter;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/discover/creator_watch.dart'
    show PreparedCreatorWatchMatcher, WatchedArtist;
import 'package:wnacg/lab/discover/discover_filter.dart'
    show DiscoverDetailMetadata;
import 'package:wnacg/lab/discover/discover_matcher.dart'
    show discoverMatcherProvider;

import 'discover_exclusion_bridge.dart';
import 'discovery_mixer.dart';
import 'discovery_session.dart';
import 'folder_analysis_task.dart' show folderAnalysisRetryAfter;
import 'recommend_helpers.dart';
import 'recommend_request_governor.dart';
import 'tag_engine.dart';
import 'wide_discovery_plan.dart';
import 'wide_discovery_rank.dart';
import 'wide_feed_gate.dart';

const int _wideBatchLimit = 18;
const int _wideMaxDisplayed = 150;
const int _wideMaxPoolDistinct = 360;
const int _wideMaxTagPool = 50;

/// Default total loader-request budget for one explicit quality scan.
const int defaultWideQualityScanRequestBudget = 12;

/// Hard upper bound on loader requests for one explicit quality scan.
const int maxWideQualityScanRequestBudget = 30;

/// Default sequential spacing between requests during a quality scan.
const Duration defaultWideQualityScanRequestDelay = Duration(milliseconds: 300);

/// Hard upper bound for honoring a server-provided `Retry-After` wait during
/// a sequential quality scan.
const Duration maxWideQualityScanRetryAfter = Duration(seconds: 8);

const Duration _scanSleepPollStep = Duration(milliseconds: 100);

/// Default older-stratum request limit for one [WideDiscoverySession.load].
const int defaultMaxOlderStratumRequests = 2;

/// Hard upper bound on older-stratum requests for one [WideDiscoverySession.load].
const int maxOlderStratumRequestsCeiling = 2;

/// Reason why [WideDiscoverySession.runBudgetedScan] stopped.
enum WideDiscoveryScanStopReason {
  none,
  completed,
  budgetExhausted,
  cancelled,
  rateLimited,
  siteBlocked,
  transientFailure,
  allFailed,
  noMoreProgress,
}

/// Progress snapshot streamed by [WideDiscoverySession.runBudgetedScan].
class WideDiscoveryScanProgress {
  final int requestsUsed;
  final int maxRequests;
  final int batchCount;
  final int addedPickCount;
  final int failedCount;
  final bool cancelled;
  final bool budgetExhausted;
  final bool completed;
  final bool rateLimited;
  final Duration? retryAfterApplied;
  final String? lastErrorMessage;
  final WideDiscoveryScanStopReason stopReason;

  const WideDiscoveryScanProgress({
    required this.requestsUsed,
    required this.maxRequests,
    required this.batchCount,
    required this.addedPickCount,
    required this.failedCount,
    required this.cancelled,
    required this.budgetExhausted,
    required this.completed,
    this.rateLimited = false,
    this.retryAfterApplied,
    this.lastErrorMessage,
    this.stopReason = WideDiscoveryScanStopReason.none,
  });
}

/// One in-memory wide-discovery session owned by the UI per style/origin/profile.
///
/// Construction performs no loader calls. Each explicit [load] delegates a
/// bounded budget to [WideDiscoveryPlan], merges successful tag-page results
/// into a bounded unseen candidate pool, and reveals at most 18 ranked picks.
/// Displayed picks are capped at 150, never repeat, and never include known or
/// excluded IDs. Buffered candidates persist across explicit actions so they
/// can be refilled, while newly fetched candidates always enter the bounded
/// pool (evicting the oldest buffered entries when necessary).
class WideDiscoverySession {
  final TagPreferenceProfile _profile;
  final int _seed;
  final List<WatchedArtist> _watchedArtists;
  BridgedDiscoverExclusions _discoverExclusions;
  DiscoverDetailMetadata? Function(int workId)? _discoverMetadataLookup;
  late final Set<int> _profileKnownIds;
  late final List<String> _tags;
  late final WideDiscoveryPlan _plan;
  final Set<int> _hiddenIds = <int>{};
  final Set<int> _hardExcludedIds = <int>{};
  final Set<int> _savedListIds = <int>{};
  final Set<int> _displayedIds = <int>{};
  final Set<int> _priorSeenIds = <int>{};
  final Set<int> _explicitlySelectedIds = <int>{};
  final Map<String, int> _observedTagMaxPages = <String, int>{};
  // Bounded provenance for currently visible picks only; pending candidates
  // keep their provenance in the bounded _pool placements.
  final Set<int> _displayedDeeperIds = <int>{};
  final List<DiscoveryPick> _picks = <DiscoveryPick>[];
  final Map<int, _WidePoolEntry> _pool = <int, _WidePoolEntry>{};
  final Map<int, _WidePoolEntry> _allCandidates = <int, _WidePoolEntry>{};
  WideDiscoverySessionConfig _sessionConfig;
  bool _loading = false;
  int _sequence = 0;
  RecommendGovernorCircuitOpenException? _lastCircuitOpenError;
  PreparedCreatorWatchMatcher? _cachedCreatorWatchMatcher;
  ZhConverter? _cachedCreatorWatchConverter;

  WideDiscoverySession({
    required TagPreferenceProfile profile,
    int seed = 0,
    List<WatchedArtist> watchedArtists = const <WatchedArtist>[],
    BridgedDiscoverExclusions discoverExclusions =
        BridgedDiscoverExclusions.empty,
    DiscoverDetailMetadata? Function(int workId)? discoverMetadataLookup,
    Map<String, int>? initialTagMaxPages,
    WideDiscoverySessionConfig sessionConfig =
        WideDiscoverySessionConfig.defaults,
  }) : _profile = profile,
       _seed = seed,
       _watchedArtists = List<WatchedArtist>.unmodifiable(watchedArtists),
       _discoverExclusions = discoverExclusions,
       _discoverMetadataLookup = discoverMetadataLookup,
       _sessionConfig = sessionConfig {
    if (initialTagMaxPages != null && initialTagMaxPages.isNotEmpty) {
      _observedTagMaxPages.addAll(initialTagMaxPages);
    }
    _profileKnownIds = Set<int>.unmodifiable(
      profile.resolvedWorkSources.keys.where((id) => id > 0),
    );
    _tags = List<String>.unmodifiable(
      _buildWideTags(
        profile,
        tagMaxPages: _observedTagMaxPages.isEmpty ? null : _observedTagMaxPages,
      ),
    );
    _plan = WideDiscoveryPlan(
      _tags,
      seed: seed,
      sessionConfig: _sessionConfig,
      tagKey: _profile.tagKey,
    );
  }

  /// Ordered positive tag labels assigned to the planner (up to 50).
  List<String> get tags => _tags;

  /// Active immutable session-scoped preset and tag steering configuration.
  WideDiscoverySessionConfig get sessionConfig => _sessionConfig;

  /// Updates the session-scoped preset/steering configuration and immediately
  /// reranks already-buffered candidates locally with zero network requests.
  void applySessionConfig(
    WideDiscoverySessionConfig nextConfig, {
    Set<int> excludedIds = const <int>{},
    Map<int, int> resolvedPageCountById = const <int, int>{},
    Map<int, int> resolvedFavoriteCountById = const <int, int>{},
    DateTime? nowUtc,
  }) {
    if (_sessionConfig == nextConfig) {
      return;
    }
    _sessionConfig = nextConfig;
    _plan.updateSessionConfig(nextConfig);
    if (_allCandidates.isEmpty) {
      return;
    }
    final effectiveExcluded = _effectiveExcluded(excludedIds);
    final revealExcluded = _savedListIds.isEmpty
        ? effectiveExcluded
        : <int>{
            ...effectiveExcluded,
            for (final id in _savedListIds)
              if (!_explicitlySelectedIds.contains(id)) id,
          };
    final targetCount = _picks.isNotEmpty
        ? (_picks.length < _wideBatchLimit ? _wideBatchLimit : _picks.length)
        : _wideBatchLimit;
    final limit = targetCount > _wideMaxDisplayed
        ? _wideMaxDisplayed
        : targetCount;
    final byTag = _buildByTagFrom(_allCandidates);
    final deeperIds = <int>{
      for (final entry in _allCandidates.values)
        if (entry.isDeeper) entry.id,
    };
    final ranked = byTag.isEmpty
        ? const <DiscoveryPick>[]
        : rankWidePicks(
            profile: _profile,
            byTag: byTag,
            excludedIds: Set<int>.unmodifiable(revealExcluded),
            seenIds: const <int>{},
            deeperIds: Set<int>.unmodifiable(deeperIds),
            priorSeenIds: Set<int>.unmodifiable(_priorSeenIds),
            explicitlySelectedIds: Set<int>.unmodifiable(
              _explicitlySelectedIds,
            ),
            hardExcludedIds: Set<int>.unmodifiable(_hardExcludedIds),
            resolvedPageCountById: resolvedPageCountById,
            resolvedFavoriteCountById: resolvedFavoriteCountById,
            nowUtc: nowUtc,
            sessionConfig: _sessionConfig,
            limit: limit,
            applyTagRarity: true,
            tagMaxPages: _observedTagMaxPages.isEmpty
                ? null
                : Map<String, int>.unmodifiable(_observedTagMaxPages),
            watchedArtists: _watchedArtists,
            discoverExclusions: _discoverExclusions,
            discoverMetadataLookup: _discoverMetadataLookup,
          );
    _picks.clear();
    _displayedIds.clear();
    _displayedDeeperIds.clear();
    _pool.clear();
    for (final pick in ranked) {
      final id = pick.comic.id;
      if (id <= 0 ||
          revealExcluded.contains(id) ||
          _displayedIds.contains(id)) {
        continue;
      }
      _picks.add(pick);
      _displayedIds.add(id);
      if (deeperIds.contains(id)) {
        _displayedDeeperIds.add(id);
      }
    }
    for (final entry in _allCandidates.entries) {
      if (!_displayedIds.contains(entry.key) &&
          !revealExcluded.contains(entry.key)) {
        _pool[entry.key] = entry.value;
      }
    }
  }

  /// Displayed picks in discovery order, capped at 150.
  List<DiscoveryPick> get picks => List<DiscoveryPick>.unmodifiable(_picks);

  /// Current retryable planner failure count.
  int get failedCount => _plan.failedCount;

  /// Circuit-open exception encountered during the most recent [load], if any.
  RecommendGovernorCircuitOpenException? get lastCircuitOpenError =>
      _lastCircuitOpenError;

  /// True while another explicit load can reveal picks or attempt more pages.
  bool get hasMore {
    if (_picks.length >= _wideMaxDisplayed) {
      return false;
    }
    return _plan.canLoadMore || _pool.isNotEmpty;
  }

  /// Currently visible pick IDs sourced beyond page 1; page position only.
  Set<int> get deeperIds => Set<int>.unmodifiable(<int>{
    for (final pick in _picks)
      if (_displayedDeeperIds.contains(pick.comic.id)) pick.comic.id,
  });

  /// Observed tag page-count hints collected during this session.
  Map<String, int> get observedTagMaxPages =>
      Map<String, int>.unmodifiable(_observedTagMaxPages);

  /// Cross-session prior-seen work IDs tracked by this session.
  Set<int> get priorSeenIds => Set<int>.unmodifiable(_priorSeenIds);

  /// Updates bridged Discover exclusions for this session and prunes any
  /// currently displayed picks that match the new exclusions without resetting
  /// the session.
  void updateDiscoverExclusions(
    BridgedDiscoverExclusions exclusions, {
    DiscoverDetailMetadata? Function(int workId)? metadataLookup,
  }) {
    _discoverExclusions = exclusions;
    if (metadataLookup != null) {
      _discoverMetadataLookup = metadataLookup;
    }
    if (!exclusions.hasExclusions) {
      return;
    }
    _picks.removeWhere((pick) {
      final excluded = exclusions.isComicExcluded(
        pick.comic,
        knownTags: pick.matchedTags,
        detailMetadata: _discoverMetadataLookup?.call(pick.comic.id),
      );
      if (excluded) {
        _displayedDeeperIds.remove(pick.comic.id);
      }
      return excluded;
    });
  }

  /// Removes [excludedIds] from displayed picks and buffered candidates, and
  /// keeps them hidden from future explicit loads.
  void hideKnown(Set<int> excludedIds) {
    if (excludedIds.isEmpty) {
      return;
    }
    var added = false;
    for (final id in excludedIds) {
      if (id > 0 && _hiddenIds.add(id)) {
        added = true;
      }
    }
    if (!added) {
      return;
    }
    _picks.removeWhere((pick) {
      final id = pick.comic.id;
      if (_hiddenIds.contains(id)) {
        _displayedDeeperIds.remove(id);
        return true;
      }
      return false;
    });
    if (_pool.isNotEmpty) {
      final hiddenPoolIds = <int>[
        for (final id in _pool.keys)
          if (_hiddenIds.contains(id)) id,
      ];
      for (final id in hiddenPoolIds) {
        _pool.remove(id);
      }
    }
    if (_allCandidates.isNotEmpty) {
      final hiddenAllIds = <int>[
        for (final id in _allCandidates.keys)
          if (_hiddenIds.contains(id)) id,
      ];
      for (final id in hiddenAllIds) {
        _allCandidates.remove(id);
      }
    }
  }

  /// Unhides a previously dismissed [pick] and restores it at [index] (clamped
  /// to bounds) unless it is currently in [_hardExcludedIds].
  bool unhideAndRestore(
    DiscoveryPick pick,
    int index, {
    bool isDeeper = false,
  }) {
    final id = pick.comic.id;
    if (id <= 0 || _hardExcludedIds.contains(id)) {
      return false;
    }
    _hiddenIds.remove(id);
    if (_picks.any((existing) => existing.comic.id == id)) {
      return false;
    }
    final insertAt = index.clamp(0, _picks.length);
    _picks.insert(insertAt, pick);
    _displayedIds.add(id);
    if (isDeeper) {
      _displayedDeeperIds.add(id);
    }
    final entry = _allCandidates.putIfAbsent(id, () => _WidePoolEntry(id));
    final page = isDeeper ? 2 : 1;
    final tags = pick.matchedTags.isNotEmpty
        ? pick.matchedTags
        : (_tags.isNotEmpty ? <String>[_tags.first] : const <String>[]);
    for (final raw in tags) {
      final tag = raw.trim();
      if (tag.isEmpty) {
        continue;
      }
      entry.placements.putIfAbsent(
        tag,
        () => _WideTagPlacement(
          comic: pick.comic,
          page: page,
          ordinal: insertAt,
          sequence: _sequence++,
        ),
      );
    }
    return true;
  }

  /// Builds a new session using [nextProfile] (and its fresh tag pool) while
  /// carrying over and locally re-scoring [previousPicks] without issuing any
  /// network requests. Works in [hardExcludedIds] or [excludedIds] are pruned
  /// and never flow back in.
  factory WideDiscoverySession.fromRerankedPicks({
    required TagPreferenceProfile profile,
    int seed = 0,
    required List<DiscoveryPick> previousPicks,
    required Set<int> excludedIds,
    required Set<int> hardExcludedIds,
    Map<int, List<String>> resolvedTagsById = const <int, List<String>>{},
    Map<int, int> resolvedPageCountById = const <int, int>{},
    Map<int, int> resolvedFavoriteCountById = const <int, int>{},
    DateTime? nowUtc,
    Map<String, int>? initialTagMaxPages,
    int? minPageCount,
    WideDiscoverySessionConfig sessionConfig =
        WideDiscoverySessionConfig.defaults,
    Set<int> priorSeenIds = const <int>{},
    Set<int> explicitlySelectedIds = const <int>{},
    Set<int> displayedDeeperIds = const <int>{},
    List<WatchedArtist> watchedArtists = const <WatchedArtist>[],
    BridgedDiscoverExclusions discoverExclusions =
        BridgedDiscoverExclusions.empty,
    DiscoverDetailMetadata? Function(int workId)? discoverMetadataLookup,
  }) {
    final effectiveMinPageCount = minPageCount ?? sessionConfig.minPageCount;
    final session = WideDiscoverySession(
      profile: profile,
      seed: seed,
      watchedArtists: watchedArtists,
      discoverExclusions: discoverExclusions,
      discoverMetadataLookup: discoverMetadataLookup,
      initialTagMaxPages: initialTagMaxPages,
      sessionConfig: sessionConfig,
    );
    session._updatePreferenceSets(
      priorSeenIds: priorSeenIds,
      explicitlySelectedIds: explicitlySelectedIds,
      hardExcludedIds: hardExcludedIds,
    );
    final effectiveExcluded = session._effectiveExcluded(excludedIds);
    if (previousPicks.isEmpty) {
      return session;
    }
    final byTag = <String, List<ComicSimple>>{};
    final safePrevious = <DiscoveryPick>[];
    final sourceTagsById = <int, List<String>>{};
    for (final pick in previousPicks) {
      final id = pick.comic.id;
      if (id <= 0 || effectiveExcluded.contains(id)) {
        continue;
      }
      final resolved = resolvedTagsById[id];
      final sourceTags = (resolved != null && resolved.isNotEmpty)
          ? resolved
          : pick.matchedTags;
      final resolvedPageCount = resolveCandidatePageCount(
        id,
        resolvedPageCountById: resolvedPageCountById,
        comicPageCount: pick.comic.pageCount,
      );
      if (!passesStrictWideFeedGate(
        workId: id,
        score: 1.0,
        tags: sourceTags,
        profile: profile,
        excludedIds: effectiveExcluded,
        hardExcludedIds: session._hardExcludedIds,
        pageCount: resolvedPageCount,
        minPageCount: effectiveMinPageCount,
        requirePositiveScore: false,
        title: pick.comic.title,
        discoverExclusions: discoverExclusions,
        discoverMetadata: discoverMetadataLookup?.call(id),
      )) {
        continue;
      }
      safePrevious.add(pick);
      sourceTagsById[id] = sourceTags;
      for (final tag in sourceTags) {
        final key = profile.tagKey(tag);
        if (key.isEmpty) continue;
        byTag.putIfAbsent(key, () => <ComicSimple>[]).add(pick.comic);
      }
    }
    final reranked = byTag.isEmpty
        ? const <DiscoveryPick>[]
        : rankWidePicks(
            profile: profile,
            byTag: byTag,
            excludedIds: Set<int>.unmodifiable(effectiveExcluded),
            seenIds: const <int>{},
            deeperIds: Set<int>.unmodifiable(displayedDeeperIds),
            priorSeenIds: Set<int>.unmodifiable(session._priorSeenIds),
            explicitlySelectedIds: Set<int>.unmodifiable(
              session._explicitlySelectedIds,
            ),
            hardExcludedIds: Set<int>.unmodifiable(session._hardExcludedIds),
            resolvedPageCountById: resolvedPageCountById,
            resolvedFavoriteCountById: resolvedFavoriteCountById,
            nowUtc: nowUtc,
            minPageCount: effectiveMinPageCount,
            sessionConfig: sessionConfig,
            limit: safePrevious.length,
            applyTagRarity: true,
            tagMaxPages: session._observedTagMaxPages.isEmpty
                ? null
                : Map<String, int>.unmodifiable(session._observedTagMaxPages),
            watchedArtists: session._watchedArtists,
            discoverExclusions: discoverExclusions,
            discoverMetadataLookup: discoverMetadataLookup,
          );
    final placed = <int>{};
    for (final pick in reranked) {
      final id = pick.comic.id;
      final sourceTags = sourceTagsById[id] ?? pick.matchedTags;
      final resolvedPageCount = resolveCandidatePageCount(
        id,
        resolvedPageCountById: resolvedPageCountById,
        comicPageCount: pick.comic.pageCount,
      );
      if (passesStrictWideFeedGate(
            workId: id,
            score: pick.score,
            tags: sourceTags,
            profile: profile,
            excludedIds: effectiveExcluded,
            hardExcludedIds: session._hardExcludedIds,
            pageCount: resolvedPageCount,
            minPageCount: effectiveMinPageCount,
            title: pick.comic.title,
            discoverExclusions: discoverExclusions,
            discoverMetadata: discoverMetadataLookup?.call(id),
          ) &&
          placed.add(id)) {
        session._picks.add(pick);
        session._displayedIds.add(id);
        if (displayedDeeperIds.contains(id)) {
          session._displayedDeeperIds.add(id);
        }
      }
    }
    for (var ordinal = 0; ordinal < safePrevious.length; ordinal++) {
      final pick = safePrevious[ordinal];
      final id = pick.comic.id;
      final sourceTags = sourceTagsById[id];
      if (id <= 0 || sourceTags == null || sourceTags.isEmpty) {
        continue;
      }
      final page = displayedDeeperIds.contains(id) ? 2 : 1;
      final entry = session._allCandidates.putIfAbsent(
        id,
        () => _WidePoolEntry(id),
      );
      for (final raw in sourceTags) {
        final tag = raw.trim();
        if (tag.isEmpty) {
          continue;
        }
        entry.placements.putIfAbsent(
          tag,
          () => _WideTagPlacement(
            comic: pick.comic,
            page: page,
            ordinal: ordinal,
            sequence: session._sequence++,
          ),
        );
      }
    }
    return session;
  }

  /// Runs one explicit bounded planner step and appends up to 18 unseen picks.
  ///
  /// Reentrant or stale calls return without starting new loader work. Results
  /// arriving after [isCurrent] turns false are discarded without mutating
  /// displayed picks or the candidate pool.
  Future<void> load(
    DiscoveryTagPageLoader loader, {
    required Set<int> excludedIds,
    required bool Function() isCurrent,
    bool retryOnly = false,
    bool ensureOlderStratum = false,
    int maxOlderStratumRequests = defaultMaxOlderStratumRequests,
    Duration olderStratumDelay = defaultWideQualityScanRequestDelay,
    RecommendRequestGovernor? governor,
    String siteOrigin = '',
    RecommendTapBudget? tapBudget,
    Set<int> priorSeenIds = const <int>{},
    Set<int> explicitlySelectedIds = const <int>{},
    Set<int> hardExcludedIds = const <int>{},
    Set<int> savedListIds = const <int>{},
  }) async {
    if (_loading || !isCurrent() || _picks.length >= _wideMaxDisplayed) {
      return;
    }
    _loading = true;
    _lastCircuitOpenError = null;
    try {
      _updateSavedListIds(savedListIds);
      _updatePreferenceSets(
        priorSeenIds: priorSeenIds,
        explicitlySelectedIds: explicitlySelectedIds,
        hardExcludedIds: hardExcludedIds,
      );
      _pruneExcluded(_effectiveExcluded(excludedIds));
      if (_picks.length >= _wideMaxDisplayed) {
        return;
      }

      final List<DiscoveryTagFetchOutcome> outcomes;
      if (_plan.canLoadMore) {
        outcomes = await _plan.next(
          loader,
          isCurrent: isCurrent,
          retryOnly: retryOnly,
          governor: governor,
          siteOrigin: siteOrigin,
          tapBudget: tapBudget,
        );
      } else {
        outcomes = const <DiscoveryTagFetchOutcome>[];
      }

      if (!isCurrent()) {
        return;
      }

      _lastCircuitOpenError = _firstCircuitOpenError(outcomes);

      final excludedNow = _effectiveExcluded(excludedIds);
      _pruneExcluded(excludedNow);

      if (outcomes.isNotEmpty) {
        final anySucceeded = outcomes.any((outcome) => outcome.succeeded);
        if (!anySucceeded) {
          return;
        }
        _ingestOutcomes(outcomes, excludedNow);
      } else if (retryOnly) {
        // No retry was actually attempted; do not turn a retry into a refill.
        return;
      }

      var batchBlocked = _hasRateLimitOrSiteBlock(outcomes);
      final maxOlderAttempts = maxOlderStratumRequests < 0
          ? 0
          : (maxOlderStratumRequests > maxOlderStratumRequestsCeiling
                ? maxOlderStratumRequestsCeiling
                : maxOlderStratumRequests);
      var olderAttempts = 0;
      while (ensureOlderStratum &&
          !retryOnly &&
          !batchBlocked &&
          olderAttempts < maxOlderAttempts &&
          isCurrent() &&
          (tapBudget == null || !tapBudget.isExhausted) &&
          !_hasOlderStratumCandidate(excludedIds: excludedNow) &&
          _observedTagMaxPages.values.any((maxPage) => maxPage >= 4)) {
        final ok = governor == null && olderStratumDelay > Duration.zero
            ? await _cancellableDelay(olderStratumDelay, isCurrent)
            : isCurrent();
        if (!ok) {
          break;
        }
        olderAttempts++;
        final olderOutcome = await _plan.loadOlderStratum(
          loader,
          isCurrent: isCurrent,
          governor: governor,
          siteOrigin: siteOrigin,
          tapBudget: tapBudget,
        );
        if (!isCurrent() || olderOutcome == null) {
          break;
        }
        if (olderOutcome.succeeded) {
          _ingestOutcomes(<DiscoveryTagFetchOutcome>[
            olderOutcome,
          ], excludedNow);
        } else if (_hasRateLimitOrSiteBlock(<DiscoveryTagFetchOutcome>[
          olderOutcome,
        ])) {
          _lastCircuitOpenError ??= _firstCircuitOpenError(
            <DiscoveryTagFetchOutcome>[olderOutcome],
          );
          batchBlocked = true;
          break;
        }
      }

      _reveal(excludedNow);
    } finally {
      _loading = false;
    }
  }

  RecommendGovernorCircuitOpenException? _firstCircuitOpenError(
    List<DiscoveryTagFetchOutcome> outcomes,
  ) {
    for (final outcome in outcomes) {
      final error = outcome.error;
      if (error is RecommendGovernorCircuitOpenException) {
        return error;
      }
    }
    return null;
  }

  bool _hasRateLimitOrSiteBlock(List<DiscoveryTagFetchOutcome> outcomes) {
    for (final outcome in outcomes) {
      final error = outcome.error;
      if (error == null) {
        continue;
      }
      if (error is RecommendGovernorCircuitOpenException) {
        return true;
      }
      if (error is site.SiteHttpException && error.statusCode == 429) {
        return true;
      }
      if (folderAnalysisRetryAfter(error) != null) {
        return true;
      }
      if (error is site.SiteChallengeException ||
          error is site.SiteCrossOriginException) {
        return true;
      }
    }
    return false;
  }

  Future<bool> _cancellableDelay(
    Duration duration,
    bool Function() isCurrent,
  ) async {
    var remaining = duration;
    while (remaining > Duration.zero) {
      if (!isCurrent()) {
        return false;
      }
      final step = remaining < _scanSleepPollStep
          ? remaining
          : _scanSleepPollStep;
      await Future<void>.delayed(step);
      remaining -= step;
    }
    return isCurrent();
  }

  /// Runs sequential bounded planner batches up to [maxRequests] total loader
  /// calls, streaming partial results after each batch via [onProgress].
  ///
  /// Guarantees:
  /// - Requests are strictly sequential (never concurrent).
  /// - Respects [isCurrent] before every request, during [requestDelay], and
  ///   after every await; stops cleanly when cancelled.
  /// - Preserves already-fetched partial results on failure or cancellation.
  /// - Does not guarantee execution after process termination.
  Future<WideDiscoveryScanProgress> runBudgetedScan(
    DiscoveryTagPageLoader loader, {
    required Set<int> excludedIds,
    required bool Function() isCurrent,
    int maxRequests = defaultWideQualityScanRequestBudget,
    Duration requestDelay = defaultWideQualityScanRequestDelay,
    Duration retryAfterCap = maxWideQualityScanRetryAfter,
    bool waitOnRetryAfter = true,
    RecommendRequestGovernor? governor,
    RecommendTapBudget? tapBudget,
    String siteOrigin = '',
    Set<int> priorSeenIds = const <int>{},
    Set<int> explicitlySelectedIds = const <int>{},
    Set<int> hardExcludedIds = const <int>{},
    Set<int> savedListIds = const <int>{},
    bool ensureOlderStratum = true,
    int maxOlderStratumRequests = defaultMaxOlderStratumRequests,
    void Function(WideDiscoveryScanProgress progress)? onProgress,
  }) async {
    final effectiveBudget = maxRequests <= 0
        ? 0
        : (maxRequests > maxWideQualityScanRequestBudget
              ? maxWideQualityScanRequestBudget
              : maxRequests);
    final tapBudgetExhaustedAtStart =
        tapBudget != null && tapBudget.isExhausted;
    if (_loading ||
        !isCurrent() ||
        effectiveBudget <= 0 ||
        tapBudgetExhaustedAtStart ||
        _picks.length >= _wideMaxDisplayed) {
      final reason = !isCurrent()
          ? WideDiscoveryScanStopReason.cancelled
          : ((effectiveBudget <= 0 || tapBudgetExhaustedAtStart)
                ? WideDiscoveryScanStopReason.budgetExhausted
                : WideDiscoveryScanStopReason.completed);
      return WideDiscoveryScanProgress(
        requestsUsed: 0,
        maxRequests: effectiveBudget,
        batchCount: 0,
        addedPickCount: 0,
        failedCount: _plan.failedCount,
        cancelled: !isCurrent(),
        budgetExhausted: effectiveBudget <= 0 || tapBudgetExhaustedAtStart,
        completed: _picks.length >= _wideMaxDisplayed,
        stopReason: reason,
      );
    }

    _loading = true;
    var requestsUsed = 0;
    var batchCount = 0;
    var addedTotal = 0;
    var cancelled = false;
    var budgetHit = false;
    var rateLimited = false;
    var siteBlocked = false;
    var transientFailure = false;
    Duration? retryAfterApplied;
    String? lastErrorMessage;
    var stopReason = WideDiscoveryScanStopReason.completed;
    final delay = requestDelay.isNegative ? Duration.zero : requestDelay;
    final safeRetryCap = retryAfterCap.isNegative
        ? Duration.zero
        : retryAfterCap;

    Future<bool> cancellableSleep(Duration duration) async {
      var remaining = duration;
      while (remaining > Duration.zero) {
        if (!isCurrent()) {
          return false;
        }
        final step = remaining < _scanSleepPollStep
            ? remaining
            : _scanSleepPollStep;
        await Future<void>.delayed(step);
        remaining -= step;
      }
      return isCurrent();
    }

    Future<FetchComicResult> budgetedLoader(String tag, int page) async {
      if (!isCurrent()) {
        cancelled = true;
        throw const RecommendGovernorCancelledException();
      }
      if (rateLimited || siteBlocked || transientFailure) {
        throw RecommendGovernorCircuitOpenException(
          origin: siteOrigin,
          reason: rateLimited
              ? RecommendCircuitTripReason.rateLimited
              : (transientFailure
                    ? RecommendCircuitTripReason.transientFailure
                    : RecommendCircuitTripReason.siteBlocked),
          retryAfter: retryAfterApplied,
        );
      }
      if (requestsUsed >= effectiveBudget) {
        budgetHit = true;
        throw RecommendGovernorBudgetExhaustedException(
          used: requestsUsed,
          limit: effectiveBudget,
        );
      }
      if (tapBudget != null && tapBudget.isExhausted) {
        budgetHit = true;
        throw RecommendGovernorBudgetExhaustedException(
          used: tapBudget.used,
          limit: tapBudget.limit,
        );
      }
      if (governor == null && requestsUsed > 0 && delay > Duration.zero) {
        final ok = await cancellableSleep(delay);
        if (!ok) {
          cancelled = true;
          throw const RecommendGovernorCancelledException();
        }
      }
      if (governor == null && tapBudget != null && !tapBudget.tryConsume()) {
        budgetHit = true;
        throw RecommendGovernorBudgetExhaustedException(
          used: tapBudget.used,
          limit: tapBudget.limit,
        );
      }
      requestsUsed++;
      try {
        if (governor != null) {
          return await governor.run(
            origin: siteOrigin,
            action: () => loader(tag, page),
            isCurrent: isCurrent,
            tapBudget: tapBudget,
            minIntervalOverride: delay > governor.minInterval ? delay : null,
          );
        }
        return await loader(tag, page);
      } catch (error) {
        if (error is RecommendGovernorCancelledException) {
          requestsUsed--;
          cancelled = true;
          rethrow;
        }
        if (error is RecommendGovernorBudgetExhaustedException) {
          requestsUsed--;
          budgetHit = true;
          rethrow;
        }
        if (error is RecommendGovernorCircuitOpenException) {
          if (error.cause == null) {
            requestsUsed--;
          }
          if (error.isRateLimited) {
            rateLimited = true;
            final clamped = clampRetryAfter(error.retryAfter, safeRetryCap);
            if (clamped != null) {
              retryAfterApplied = clamped;
            }
            lastErrorMessage = '触发上游限流（HTTP 429），已暂停请求并保留已有结果';
          } else if (error.isTransientFailure) {
            transientFailure = true;
            lastErrorMessage = '当前分流连续异常，已暂停深度查找并保留已有结果';
          } else {
            siteBlocked = true;
            lastErrorMessage = '触发站点安全限制，已停止扫描并保留已有结果';
          }
          rethrow;
        }
        lastErrorMessage = sanitizeWideSiteError(
          error,
          retryAfterCap: safeRetryCap,
          challengeMessage: '触发站点验证，已停止深度查找',
          crossOriginMessage: '发生跨站重定向，已停止深度查找',
          parseMessage: '页面格式异常，已保留已获取结果',
          timeoutMessage: '请求超时，已保留已获取结果',
          fallbackMessage: '请求失败，已保留已获取结果',
        );
        final serverRetryAfter = folderAnalysisRetryAfter(error);
        final isHttp429 =
            error is site.SiteHttpException && error.statusCode == 429;
        final isSiteBlocked =
            error is site.SiteChallengeException ||
            error is site.SiteCrossOriginException;
        if (isHttp429 || serverRetryAfter != null) {
          rateLimited = true;
          final clamped = clampRetryAfter(serverRetryAfter, safeRetryCap);
          if (clamped != null) {
            retryAfterApplied = clamped;
          }
          // Do not sleep here: runBudgetedScan stops immediately on rate limit
          // and never retries within the same scan.
          if (!isCurrent()) {
            cancelled = true;
          }
        } else if (isSiteBlocked) {
          siteBlocked = true;
          // Stop immediately within the batch on challenge/cross-origin block
          // and never retry within the same scan.
          if (!isCurrent()) {
            cancelled = true;
          }
        } else if (governor != null &&
            governor.circuitTripReason(siteOrigin) ==
                RecommendCircuitTripReason.transientFailure) {
          transientFailure = true;
          lastErrorMessage = '当前分流连续异常，已暂停深度查找并保留已有结果';
          if (!isCurrent()) {
            cancelled = true;
          }
        }
        rethrow;
      }
    }

    bool canContinue() =>
        !cancelled &&
        !budgetHit &&
        !rateLimited &&
        !siteBlocked &&
        !transientFailure &&
        isCurrent();

    try {
      _updatePreferenceSets(
        priorSeenIds: priorSeenIds,
        explicitlySelectedIds: explicitlySelectedIds,
        hardExcludedIds: hardExcludedIds,
      );
      _updateSavedListIds(savedListIds);
      _pruneExcluded(_effectiveExcluded(excludedIds));
      while (hasMore &&
          requestsUsed < effectiveBudget &&
          !cancelled &&
          !budgetHit &&
          !rateLimited &&
          !siteBlocked &&
          !transientFailure &&
          (tapBudget == null || !tapBudget.isExhausted)) {
        if (!isCurrent()) {
          cancelled = true;
          break;
        }
        final picksBefore = _picks.length;
        final List<DiscoveryTagFetchOutcome> outcomes;
        if (_plan.canLoadMore) {
          outcomes = await _plan.next(
            budgetedLoader,
            isCurrent: canContinue,
            maxRequests: effectiveBudget - requestsUsed,
          );
        } else {
          outcomes = const <DiscoveryTagFetchOutcome>[];
        }

        if (!isCurrent()) {
          cancelled = true;
          break;
        }

        final excludedNow = _effectiveExcluded(excludedIds);
        _pruneExcluded(excludedNow);

        var anySucceeded = false;
        if (outcomes.isNotEmpty) {
          anySucceeded = outcomes.any((outcome) => outcome.succeeded);
          if (anySucceeded) {
            _ingestOutcomes(outcomes, excludedNow);
          }
        }

        final maxOlderAttempts = maxOlderStratumRequests <= 0
            ? 0
            : (maxOlderStratumRequests > maxOlderStratumRequestsCeiling
                  ? maxOlderStratumRequestsCeiling
                  : maxOlderStratumRequests);
        var olderAttempts = 0;
        var olderIngested = false;
        if (outcomes.isEmpty || anySucceeded) {
          while (ensureOlderStratum &&
              canContinue() &&
              olderAttempts < maxOlderAttempts &&
              requestsUsed < effectiveBudget &&
              (tapBudget == null || !tapBudget.isExhausted) &&
              !_hasOlderStratumCandidate(excludedIds: excludedNow) &&
              _observedTagMaxPages.values.any((maxPage) => maxPage >= 4)) {
            olderAttempts++;
            final olderOutcome = await _plan.loadOlderStratum(
              budgetedLoader,
              isCurrent: canContinue,
            );
            if (!isCurrent()) {
              cancelled = true;
              break;
            }
            if (olderOutcome == null) {
              break;
            }
            if (olderOutcome.succeeded) {
              olderIngested = true;
              _ingestOutcomes(<DiscoveryTagFetchOutcome>[
                olderOutcome,
              ], excludedNow);
            } else if (rateLimited ||
                siteBlocked ||
                transientFailure ||
                cancelled ||
                budgetHit) {
              break;
            }
          }
        }

        if (outcomes.isEmpty || anySucceeded || olderIngested) {
          _reveal(excludedNow);
        }

        final addedNow = _picks.length - picksBefore;
        if (addedNow > 0) {
          addedTotal += addedNow;
        }
        batchCount++;

        final batchReason = rateLimited
            ? WideDiscoveryScanStopReason.rateLimited
            : (siteBlocked
                  ? WideDiscoveryScanStopReason.siteBlocked
                  : (transientFailure
                        ? WideDiscoveryScanStopReason.transientFailure
                        : (cancelled
                              ? WideDiscoveryScanStopReason.cancelled
                              : (budgetHit
                                    ? WideDiscoveryScanStopReason
                                          .budgetExhausted
                                    : (outcomes.isNotEmpty &&
                                              !anySucceeded &&
                                              !olderIngested
                                          ? WideDiscoveryScanStopReason
                                                .allFailed
                                          : (outcomes.isEmpty &&
                                                    !olderIngested &&
                                                    addedNow <= 0
                                                ? WideDiscoveryScanStopReason
                                                      .noMoreProgress
                                                : (!hasMore
                                                      ? WideDiscoveryScanStopReason
                                                            .completed
                                                      : WideDiscoveryScanStopReason
                                                            .budgetExhausted)))))));

        final progress = WideDiscoveryScanProgress(
          requestsUsed: requestsUsed,
          maxRequests: effectiveBudget,
          batchCount: batchCount,
          addedPickCount: addedTotal,
          failedCount: _plan.failedCount,
          cancelled: cancelled,
          budgetExhausted:
              requestsUsed >= effectiveBudget ||
              budgetHit ||
              (tapBudget != null && tapBudget.isExhausted),
          completed: !hasMore,
          rateLimited: rateLimited,
          retryAfterApplied: retryAfterApplied,
          lastErrorMessage: lastErrorMessage,
          stopReason: batchReason,
        );
        onProgress?.call(progress);
        stopReason = batchReason;

        if (rateLimited ||
            siteBlocked ||
            transientFailure ||
            cancelled ||
            budgetHit) {
          break;
        }
        // Stop if a batch made no progress and no more pages remain, or if all
        // requests in the batch failed so we do not hammer a failing endpoint.
        if (outcomes.isNotEmpty && !anySucceeded && !olderIngested) {
          break;
        }
        if (outcomes.isEmpty && !olderIngested && addedNow <= 0) {
          break;
        }
      }
    } finally {
      _loading = false;
    }

    final finalCancelled = cancelled || !isCurrent();
    if (finalCancelled) {
      stopReason = WideDiscoveryScanStopReason.cancelled;
    } else if (rateLimited) {
      stopReason = WideDiscoveryScanStopReason.rateLimited;
    } else if (siteBlocked) {
      stopReason = WideDiscoveryScanStopReason.siteBlocked;
    } else if (transientFailure) {
      stopReason = WideDiscoveryScanStopReason.transientFailure;
    } else if (stopReason == WideDiscoveryScanStopReason.allFailed ||
        stopReason == WideDiscoveryScanStopReason.noMoreProgress) {
      // Preserve explicit terminal batch failure / no-progress reason even
      // when it occurred on the final or only budgeted request.
    } else if (!hasMore) {
      stopReason = WideDiscoveryScanStopReason.completed;
    } else if (requestsUsed >= effectiveBudget || budgetHit) {
      stopReason = WideDiscoveryScanStopReason.budgetExhausted;
    }

    return WideDiscoveryScanProgress(
      requestsUsed: requestsUsed,
      maxRequests: effectiveBudget,
      batchCount: batchCount,
      addedPickCount: addedTotal,
      failedCount: _plan.failedCount,
      cancelled: finalCancelled,
      budgetExhausted: requestsUsed >= effectiveBudget || budgetHit,
      completed: !hasMore,
      rateLimited: rateLimited,
      retryAfterApplied: retryAfterApplied,
      lastErrorMessage: lastErrorMessage,
      stopReason: stopReason,
    );
  }

  void _updatePreferenceSets({
    required Set<int> priorSeenIds,
    required Set<int> explicitlySelectedIds,
    Set<int> hardExcludedIds = const <int>{},
  }) {
    if (hardExcludedIds.isNotEmpty) {
      for (final id in hardExcludedIds) {
        if (id > 0) {
          _hardExcludedIds.add(id);
          _explicitlySelectedIds.remove(id);
          _hiddenIds.add(id);
        }
      }
    }
    if (priorSeenIds.isNotEmpty) {
      for (final id in priorSeenIds) {
        if (id > 0) {
          _priorSeenIds.add(id);
        }
      }
    }
    if (explicitlySelectedIds.isNotEmpty) {
      for (final id in explicitlySelectedIds) {
        if (id > 0 && !_hardExcludedIds.contains(id)) {
          _explicitlySelectedIds.add(id);
          _hiddenIds.remove(id);
        }
      }
    }
  }

  Set<int> _effectiveExcluded(Set<int> excludedIds) {
    final excluded = <int>{..._hardExcludedIds};
    for (final id in excludedIds) {
      if (id > 0 &&
          (_hardExcludedIds.contains(id) ||
              !_explicitlySelectedIds.contains(id))) {
        excluded.add(id);
      }
    }
    for (final id in _profileKnownIds) {
      if (_hardExcludedIds.contains(id) ||
          !_explicitlySelectedIds.contains(id)) {
        excluded.add(id);
      }
    }
    for (final id in _hiddenIds) {
      if (_hardExcludedIds.contains(id) ||
          !_explicitlySelectedIds.contains(id)) {
        excluded.add(id);
      }
    }
    return excluded;
  }

  void _updateSavedListIds(Set<int> savedListIds) {
    _savedListIds.clear();
    for (final id in savedListIds) {
      if (id > 0) {
        _savedListIds.add(id);
      }
    }
    if (_savedListIds.isNotEmpty && _pool.isNotEmpty) {
      final savedPoolIds = <int>[
        for (final id in _pool.keys)
          if (_savedListIds.contains(id) &&
              !_explicitlySelectedIds.contains(id))
            id,
      ];
      for (final id in savedPoolIds) {
        _pool.remove(id);
      }
    }
  }

  void _pruneExcluded(Set<int> excluded) {
    if (excluded.isEmpty) {
      return;
    }
    if (_picks.isNotEmpty) {
      _picks.removeWhere((pick) {
        final id = pick.comic.id;
        if (excluded.contains(id)) {
          _displayedDeeperIds.remove(id);
          return true;
        }
        return false;
      });
    }
    if (_pool.isNotEmpty) {
      final excludedPoolIds = <int>[
        for (final id in _pool.keys)
          if (excluded.contains(id)) id,
      ];
      for (final id in excludedPoolIds) {
        _pool.remove(id);
      }
    }
  }

  void _ingestOutcomes(
    List<DiscoveryTagFetchOutcome> outcomes,
    Set<int> excluded,
  ) {
    for (final outcome in outcomes) {
      if (!outcome.succeeded) {
        continue;
      }
      final tag = outcome.tag.trim();
      if (tag.isEmpty) {
        continue;
      }
      final result = outcome.result!;
      final clampedBack =
          result.currentPage >= 1 && result.currentPage < outcome.page;
      if (clampedBack) {
        continue;
      }
      if (result.maxPage > (_observedTagMaxPages[tag] ?? 0)) {
        _observedTagMaxPages[tag] = result.maxPage;
      }
      final comics = result.comics;
      for (var ordinal = 0; ordinal < comics.length; ordinal++) {
        final comic = comics[ordinal];
        final id = comic.id;
        if (id <= 0 ||
            excluded.contains(id) ||
            _displayedIds.contains(id) ||
            (_savedListIds.contains(id) &&
                !_explicitlySelectedIds.contains(id))) {
          continue;
        }
        _addPlacement(
          tag: tag,
          id: id,
          comic: comic,
          page: outcome.page,
          ordinal: ordinal,
        );
      }
    }
  }

  void _addPlacement({
    required String tag,
    required int id,
    required ComicSimple comic,
    required int page,
    required int ordinal,
  }) {
    var entry = _pool[id];
    if (entry == null) {
      entry = _WidePoolEntry(id);
      _pool[id] = entry;
    }
    final previous = entry.placements[tag];
    if (previous == null) {
      entry.placements[tag] = _WideTagPlacement(
        comic: comic,
        page: page,
        ordinal: ordinal,
        sequence: _sequence++,
      );
    } else {
      final mergedComic = _mergeMoreCompleteComic(previous.comic, comic);
      final preferIncomingPosition =
          page < previous.page ||
          (page == previous.page && ordinal < previous.ordinal);
      entry.placements[tag] = _WideTagPlacement(
        comic: mergedComic,
        page: preferIncomingPosition ? page : previous.page,
        ordinal: preferIncomingPosition ? ordinal : previous.ordinal,
        sequence: preferIncomingPosition ? _sequence++ : previous.sequence,
      );
    }
    // Keep the unseen candidate pool bounded. Insertion order makes the oldest
    // buffered entry the eviction target, so fresh interests are never starved
    // by an already-full buffer.
    while (_pool.length > _wideMaxPoolDistinct) {
      final oldestId = _pool.keys.first;
      if (oldestId == id) {
        break;
      }
      _pool.remove(oldestId);
    }
    _allCandidates[id] = entry;
    while (_allCandidates.length > _wideMaxPoolDistinct) {
      int? evictId;
      for (final candidateId in _allCandidates.keys) {
        if (candidateId != id && !_displayedIds.contains(candidateId)) {
          evictId = candidateId;
          break;
        }
      }
      if (evictId == null) {
        break;
      }
      _allCandidates.remove(evictId);
    }
  }

  static const int _minUnseenOlderStratumCandidates = 2;

  PreparedCreatorWatchMatcher? _creatorWatchMatcher() {
    if (_watchedArtists.isEmpty) {
      return null;
    }
    final currentConverter = discoverMatcherProvider.currentConverter;
    if (_cachedCreatorWatchMatcher == null ||
        !identical(_cachedCreatorWatchConverter, currentConverter)) {
      _cachedCreatorWatchConverter = currentConverter;
      _cachedCreatorWatchMatcher = PreparedCreatorWatchMatcher(
        _watchedArtists,
        zhConverter: currentConverter,
      );
    }
    return _cachedCreatorWatchMatcher;
  }

  /// Exposes [_hasOlderStratumCandidate] for equivalence and performance
  /// regression tests.
  @visibleForTesting
  bool hasOlderStratumCandidateForTest({
    Set<int> excludedIds = const <int>{},
    int minDays = 90,
    int minCount = _minUnseenOlderStratumCandidates,
  }) => _hasOlderStratumCandidate(
    excludedIds: excludedIds,
    minDays: minDays,
    minCount: minCount,
  );

  bool _hasOlderStratumCandidate({
    Set<int> excludedIds = const <int>{},
    int? minDays,
    int minCount = _minUnseenOlderStratumCandidates,
  }) {
    final effectiveMinDays = minDays ?? _sessionConfig.olderStratumMinAgeDays;
    if (_pool.isEmpty) {
      return false;
    }
    final requiredCount = minCount <= 0 ? 1 : minCount;
    final revealExcluded = _savedListIds.isEmpty
        ? excludedIds
        : <int>{
            ...excludedIds,
            for (final id in _savedListIds)
              if (!_explicitlySelectedIds.contains(id)) id,
          };

    // O(N) listedDate pre-check: find newest date across displayed picks and
    // unseen pool entries, then collect unseen entries meeting the age cutoff.
    var newest = DateTime.now().toUtc();
    for (final pick in _picks) {
      final d = pick.comic.listedDate?.toUtc();
      if (d != null && d.isAfter(newest)) {
        newest = d;
      }
    }

    final unseenEntries = <_WidePoolEntry>[];
    final oldestDateById = <int, DateTime>{};
    for (final entry in _pool.values) {
      if (_displayedIds.contains(entry.id)) {
        continue;
      }
      unseenEntries.add(entry);
      DateTime? oldestDate;
      for (final placement in entry.placements.values) {
        final d = placement.comic.listedDate?.toUtc();
        if (d != null) {
          if (d.isAfter(newest)) {
            newest = d;
          }
          if (oldestDate == null || d.isBefore(oldestDate)) {
            oldestDate = d;
          }
        }
      }
      if (oldestDate != null) {
        oldestDateById[entry.id] = oldestDate;
      }
    }
    if (unseenEntries.isEmpty || oldestDateById.length < requiredCount) {
      return false;
    }

    final olderEntryIds = <int>{};
    for (final entry in unseenEntries) {
      final oldestDate = oldestDateById[entry.id];
      if (oldestDate == null ||
          newest.difference(oldestDate).inDays < effectiveMinDays) {
        continue;
      }
      if (_hardExcludedIds.contains(entry.id) ||
          revealExcluded.contains(entry.id)) {
        continue;
      }
      olderEntryIds.add(entry.id);
    }
    if (olderEntryIds.length < requiredCount) {
      return false;
    }

    final entryById = <int, _WidePoolEntry>{};
    final candidates = <TagWorkCandidate>[];
    for (final entry in unseenEntries) {
      entryById[entry.id] = entry;
      candidates.add(
        TagWorkCandidate(
          workId: entry.id,
          tags: entry.placements.keys.toList(growable: false),
        ),
      );
    }

    final ranking = const TagRecommendationEngine().rankCandidates(
      profile: _profile,
      candidates: candidates,
      tagMaxPages: _observedTagMaxPages.isEmpty ? null : _observedTagMaxPages,
      applyTagRarity: true,
      applyOrderedTagFallback: true,
    );

    final positiveRanked = <RankedTagWork>[];
    final olderPositiveRanked = <RankedTagWork>[];
    for (final ranked in ranking.items) {
      if (ranked.score <= 0.0 || !entryById.containsKey(ranked.workId)) {
        continue;
      }
      positiveRanked.add(ranked);
      if (olderEntryIds.contains(ranked.workId)) {
        olderPositiveRanked.add(ranked);
      }
    }
    if (olderPositiveRanked.length < requiredCount) {
      return false;
    }

    final titleById = <int, String>{};
    final gatePassedById = <int, bool>{};
    final canonicalTagsById = <int, Set<String>>{};
    final boostedScoreById = <int, double>{};

    Set<String> canonicalTagsFor(int workId) {
      return canonicalTagsById.putIfAbsent(workId, () {
        final entry = entryById[workId];
        if (entry == null) {
          return const <String>{};
        }
        return <String>{
          for (final raw in entry.placements.keys)
            if (_profile.tagKey(raw).isNotEmpty) _profile.tagKey(raw),
        };
      });
    }

    double boostedScoreFor(RankedTagWork ranked) {
      return boostedScoreById.putIfAbsent(ranked.workId, () {
        var score = ranked.score;
        if (score > 0.0 && _sessionConfig.boostedTagKeys.isNotEmpty) {
          final boostFactor = _sessionConfig.sessionBoostFactor(
            canonicalTagsFor(ranked.workId),
          );
          if (boostFactor != 1.0) {
            score = quantizeRecommendScore(score * boostFactor);
          }
        }
        return score;
      });
    }

    bool passesGate(RankedTagWork ranked) {
      final cached = gatePassedById[ranked.workId];
      if (cached != null) {
        return cached;
      }
      final entry = entryById[ranked.workId]!;
      if (_sessionConfig.mutedTagKeys.isNotEmpty &&
          _sessionConfig.isMutedForTags(canonicalTagsFor(ranked.workId))) {
        gatePassedById[ranked.workId] = false;
        return false;
      }
      int? pageCount;
      var title = '';
      for (final placement in entry.placements.values) {
        final t = placement.comic.title.trim();
        if (t.length > title.length) {
          title = t;
        }
        final p = placement.comic.pageCount;
        if (p != null && p > 0 && (pageCount == null || p > pageCount)) {
          pageCount = p;
        }
      }
      titleById[ranked.workId] = title;
      final passed = passesStrictWideFeedGate(
        workId: entry.id,
        score: boostedScoreFor(ranked),
        tags: entry.placements.keys,
        profile: _profile,
        excludedIds: revealExcluded,
        hardExcludedIds: _hardExcludedIds,
        pageCount: pageCount,
        minPageCount: _sessionConfig.minPageCount,
        title: title,
        discoverExclusions: _discoverExclusions,
        discoverMetadata: _discoverMetadataLookup?.call(entry.id),
      );
      gatePassedById[ranked.workId] = passed;
      return passed;
    }

    // Lazily compute olderRelevanceFloor: sort positive items by single-tag
    // equivalent score descending and stop at the first item passing the strict
    // wide feed gate.
    positiveRanked.sort((a, b) {
      final aTagCount = a.positiveMatchCount > 1 ? a.positiveMatchCount : 1;
      final bTagCount = b.positiveMatchCount > 1 ? b.positiveMatchCount : 1;
      return (boostedScoreFor(b) / bTagCount).compareTo(
        boostedScoreFor(a) / aTagCount,
      );
    });
    RankedTagWork? floorAnchor;
    for (final ranked in positiveRanked) {
      if (passesGate(ranked)) {
        floorAnchor = ranked;
        break;
      }
    }
    if (floorAnchor == null) {
      return false;
    }
    final anchorTagCount = floorAnchor.positiveMatchCount > 0
        ? floorAnchor.positiveMatchCount
        : 1;
    final olderRelevanceFloor = computeOlderStratumRelevanceFloor(
      <({double score, int tagCount})>[
        (score: boostedScoreFor(floorAnchor), tagCount: anchorTagCount),
      ],
    );

    var unseenOlderCount = 0;
    for (final ranked in olderPositiveRanked) {
      if (!passesGate(ranked)) {
        continue;
      }
      final candidateScore = boostedScoreFor(ranked);
      var qualifies = meetsOlderStratumRelevanceFloor(
        score: candidateScore,
        relevanceFloor: olderRelevanceFloor,
      );
      if (!qualifies && _watchedArtists.isNotEmpty) {
        final matcher = _creatorWatchMatcher();
        if (matcher != null) {
          final title = titleById[ranked.workId] ?? '';
          final creatorBoost = matcher.scoreBoost(title).boost;
          if (creatorBoost > 0.0) {
            final rankingScore = quantizeRecommendScore(
              candidateScore + creatorBoost,
            );
            qualifies = meetsOlderStratumRelevanceFloor(
              score: rankingScore,
              relevanceFloor: olderRelevanceFloor,
            );
          }
        }
      }
      if (!qualifies) {
        continue;
      }
      unseenOlderCount++;
      if (unseenOlderCount >= requiredCount) {
        return true;
      }
    }
    return false;
  }

  void _reveal(Set<int> excluded) {
    final remaining = _wideMaxDisplayed - _picks.length;
    if (remaining <= 0 || _pool.isEmpty) {
      return;
    }
    final byTag = _buildByTag();
    if (byTag.isEmpty) {
      return;
    }
    final limit = remaining < _wideBatchLimit ? remaining : _wideBatchLimit;
    final pendingDeeperIds = <int>{
      for (final entry in _pool.values)
        if (entry.isDeeper) entry.id,
    };
    final revealExcluded = _savedListIds.isEmpty
        ? excluded
        : <int>{
            ...excluded,
            for (final id in _savedListIds)
              if (!_explicitlySelectedIds.contains(id)) id,
          };
    final ranked = rankWidePicks(
      profile: _profile,
      byTag: byTag,
      excludedIds: Set<int>.unmodifiable(revealExcluded),
      seenIds: Set<int>.unmodifiable(_displayedIds),
      deeperIds: Set<int>.unmodifiable(pendingDeeperIds),
      priorSeenIds: Set<int>.unmodifiable(_priorSeenIds),
      explicitlySelectedIds: Set<int>.unmodifiable(_explicitlySelectedIds),
      hardExcludedIds: Set<int>.unmodifiable(_hardExcludedIds),
      priorPicks: List<DiscoveryPick>.unmodifiable(_picks),
      sessionConfig: _sessionConfig,
      limit: limit,
      applyTagRarity: true,
      tagMaxPages: _observedTagMaxPages.isEmpty
          ? null
          : Map<String, int>.unmodifiable(_observedTagMaxPages),
      watchedArtists: _watchedArtists,
      discoverExclusions: _discoverExclusions,
      discoverMetadataLookup: _discoverMetadataLookup,
    );
    for (final pick in ranked) {
      if (_picks.length >= _wideMaxDisplayed) {
        break;
      }
      final id = pick.comic.id;
      if (id <= 0 || excluded.contains(id) || _displayedIds.contains(id)) {
        continue;
      }
      final entry = _pool[id];
      final isDeeper = entry != null && entry.isDeeper;
      _picks.add(pick);
      _displayedIds.add(id);
      if (isDeeper) {
        _displayedDeeperIds.add(id);
      }
      _pool.remove(id);
    }
  }

  Map<String, List<ComicSimple>> _buildByTag() => _buildByTagFrom(_pool);

  Map<String, List<ComicSimple>> _buildByTagFrom(
    Map<int, _WidePoolEntry> source,
  ) {
    final perTag = <String, List<_WidePlacedComic>>{};
    for (final entry in source.values) {
      for (final placement in entry.placements.entries) {
        perTag
            .putIfAbsent(placement.key, () => <_WidePlacedComic>[])
            .add(_WidePlacedComic(entry.id, placement.value));
      }
    }
    final tags = perTag.keys.toList()..sort();
    final byTag = <String, List<ComicSimple>>{};
    for (final tag in tags) {
      final items = perTag[tag]!;
      byTag[tag] = _interleaveWideTagPlacements(tag, items, seed: _seed);
    }
    return byTag;
  }
}

List<ComicSimple> _interleaveWideTagPlacements(
  String tag,
  List<_WidePlacedComic> items, {
  required int seed,
}) {
  if (items.length <= 1) {
    return List<ComicSimple>.unmodifiable(
      items.map((item) => item.placement.comic),
    );
  }
  final byPage = <int, List<_WidePlacedComic>>{};
  for (final item in items) {
    byPage
        .putIfAbsent(item.placement.page, () => <_WidePlacedComic>[])
        .add(item);
  }
  final pages = byPage.keys.toList()..sort();
  if (pages.length > 2 && seed != 0) {
    // Keep page 1 (if present) anchored first and deterministically rotate
    // deeper pages by seed so explicit seeds replay identically while varying
    // deeper-page tie order across sessions.
    final start = pages.first == 1 ? 1 : 0;
    final deeper = pages.sublist(start);
    final shift = _seededWideOffset(tag, seed, deeper.length);
    if (shift > 0) {
      final rotated = <int>[
        ...deeper.sublist(shift),
        ...deeper.sublist(0, shift),
      ];
      pages.replaceRange(start, pages.length, rotated);
    }
  }

  final pageLists = <List<ComicSimple>>[];
  for (final page in pages) {
    final pageItems = byPage[page]!;
    pageItems.sort((a, b) {
      final byOrdinal = a.placement.ordinal.compareTo(b.placement.ordinal);
      if (byOrdinal != 0) {
        return byOrdinal;
      }
      final bySequence = a.placement.sequence.compareTo(b.placement.sequence);
      if (bySequence != 0) {
        return bySequence;
      }
      return a.id.compareTo(b.id);
    });
    pageLists.add(
      interleaveTagPageComics(<ComicSimple>[
        for (final item in pageItems) item.placement.comic,
      ]),
    );
  }

  if (pageLists.length == 1) {
    return pageLists.first;
  }

  final merged = <ComicSimple>[];
  var maxLen = 0;
  for (final list in pageLists) {
    if (list.length > maxLen) {
      maxLen = list.length;
    }
  }
  for (var i = 0; i < maxLen; i++) {
    for (final list in pageLists) {
      if (i < list.length) {
        merged.add(list[i]);
      }
    }
  }
  return List<ComicSimple>.unmodifiable(merged);
}

ComicSimple _mergeMoreCompleteComic(
  ComicSimple existing,
  ComicSimple incoming,
) {
  final cover = existing.cover.trim().isNotEmpty
      ? existing.cover
      : incoming.cover;
  final title = incoming.title.trim().length > existing.title.trim().length
      ? incoming.title
      : existing.title;
  final favouriteId = existing.favouriteId > 0
      ? existing.favouriteId
      : incoming.favouriteId;
  final listedDate = existing.listedDate ?? incoming.listedDate;
  final pageCount = (existing.pageCount != null && existing.pageCount! > 0)
      ? existing.pageCount
      : incoming.pageCount;
  if (identical(cover, existing.cover) &&
      identical(title, existing.title) &&
      favouriteId == existing.favouriteId &&
      listedDate == existing.listedDate &&
      pageCount == existing.pageCount) {
    return existing;
  }
  return ComicSimple(
    id: existing.id,
    cover: cover,
    title: title,
    favouriteId: favouriteId,
    listedDate: listedDate,
    pageCount: pageCount,
  );
}

int _seededWideOffset(String tag, int seed, int count) {
  if (count <= 1) {
    return 0;
  }
  var hash = 0x811c9dc5 ^ (seed & 0xffffffff);
  hash = (hash * 0x01000193) & 0xffffffff;
  for (final unit in tag.codeUnits) {
    hash ^= unit;
    hash = (hash * 0x01000193) & 0xffffffff;
  }
  return (hash & 0x7fffffff) % count;
}

List<String> _buildWideTags(
  TagPreferenceProfile profile, {
  Map<String, int>? tagMaxPages,
}) {
  final tags = <String>[];
  final seenKeys = <String>{};
  for (final raw in suggestedDiscoveryTags(
    profile,
    limit: _wideMaxTagPool,
    tagMaxPages: tagMaxPages,
  )) {
    if (tags.length >= _wideMaxTagPool) {
      break;
    }
    final trimmed = raw.trim();
    if (trimmed.isEmpty || profile.isExcluded(trimmed)) {
      continue;
    }
    final key = profile.tagKey(trimmed);
    if (key.isEmpty || profile.excludedTags.contains(key)) {
      continue;
    }
    if (seenKeys.add(key)) {
      tags.add(trimmed);
    }
  }
  return tags;
}

class _WidePoolEntry {
  final int id;
  final Map<String, _WideTagPlacement> placements =
      <String, _WideTagPlacement>{};
  bool get isDeeper => placements.values.any((placement) => placement.page > 1);

  _WidePoolEntry(this.id);
}

class _WideTagPlacement {
  final ComicSimple comic;
  final int page;
  final int ordinal;
  final int sequence;

  const _WideTagPlacement({
    required this.comic,
    required this.page,
    required this.ordinal,
    required this.sequence,
  });
}

class _WidePlacedComic {
  final int id;
  final _WideTagPlacement placement;

  const _WidePlacedComic(this.id, this.placement);
}
