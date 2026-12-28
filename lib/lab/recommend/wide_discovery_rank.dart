// Experimental second-stage ranker for wide (multi-page) tag discovery in
// wnacg Lab.
//
// Attribution & boundaries:
// - Original independent Dart implementation with zero IO and zero network
//   access; the existing manual-mode `mixDiscovery` paths stay untouched.
// - Conceptual inspiration for multi-tag discovery diversity acknowledges
//   HongShi2333/jmcomic-next (GPL-3.0) as a read-only design reference; no
//   upstream source code was copied.
// - Only explicit observed `byTag` matches determine relevance (never title
//   keywords or covers). Exact normalized titles only dampen duplicate labels.
//   Exclusions, sign tiers, resolved affinity aggregation, and multi-match
//   scoring are delegated to [mixDiscovery]. `deeperIds` only marks works
//   observed beyond page 1; it carries no age or recency meaning.
//
// Algorithm & complexity:
// - Stage 1 calls [mixDiscovery] once with a wide-enough limit (<=360 distinct
//   unseen candidates) to reuse its observed affinity aggregation, hard
//   exclusions, sign tiers, and deterministic candidate deduplication.
// - Stage 2 greedily re-orders positive tiers using exposure across every
//   non-ubiquitous positive matched tag, tag-set, and exact title from selected
//   and prior visible picks; only the base score is
//   multiplied by a factor in (0, 1], and affinities are never added again.
// - Work is O(E + N log N + K * N) with K <= limit (18 by default) using
//   single-pass selection and incremental tag-exposure tracking, not a full
//   N^2 all-pairs pass, and no per-item profile copies are made.
// - One relevant positive deep work is promoted into the first six slots when
//   present; exclusions and non-positive works are never promoted.
// - Optionally (when [ComicSimple.listedDate] is present) that single deep
//   promotion modestly prefers a positive deep work whose webpage-listed
//   calendar date is at least 24 months older than the newest dated positive
//   in the same candidate batch, provided it clears a relevance floor against
//   the batch's strongest positive score. The date is treated only as an
//   observed listing label, never as proven upload/publication time, and never
//   as a substitute for new fetches, persistence, or ID/page-age inference.
//   Candidates without a valid date, weak candidates, and non-positive or
//   excluded works are never promoted on this basis.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:wnacg/backend/convert.dart' show ZhConverter;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/discover/creator_watch.dart'
    show PreparedCreatorWatchMatcher, WatchedArtist;
import 'package:wnacg/lab/discover/discover_filter.dart'
    show DiscoverDetailMetadata;
import 'package:wnacg/lab/discover/discover_matcher.dart'
    show discoverMatcherProvider;

import 'discover_exclusion_bridge.dart';
import 'discovery_mixer.dart';
import 'recommend_helpers.dart';
import 'tag_engine.dart';
import 'tag_exposure.dart';
import 'wide_detail_enrichment.dart'
    show computeAgeAdjustedFavoriteQualityFactor;
import 'wide_feed_gate.dart';

/// Hard upper bound on distinct unseen candidates passed to [mixDiscovery].
const int _maxWideCandidates = 360;
const double _labelExposureDecay = 0.5;
const double _redundancyDecay = 0.5;
// Exact normalized title only: do not infer a series or author from title text.
const double _titleExposureDecay = 0.75;
const int _deepVisibilityWindow = 6;
const int _secondDeepVisibilityWindow = 12;
const int _olderDeepMinMonths = 3;
const int _olderDeepMidTierMonths = 12;
const int _olderDeepClassicTierMonths = 24;
const double _sessionTagBoostMultiplier = 1.35;
const double _sessionTagBoostMaxMultiplier = 1.85;

/// Session-scoped era balance preset for wide discovery.
enum WideDiscoveryEraPreset {
  /// Default mixed-era balance (matches legacy hardcoded windows and tiers).
  balanced,

  /// Promotes older and classic works earlier with additional classic slots.
  moreClassics,

  /// Favors newer works with relaxed/deferred deep-stratum promotion.
  recentFirst,
}

/// Session-scoped minimum known page count preset for wide discovery.
enum WideDiscoveryMinPagePreset {
  /// Do not filter by page count (`minPageCount = 0`).
  any,

  /// Default minimum page count (`minPageCount = 4`).
  pages4Plus,

  /// Medium-length works (`minPageCount = 20`).
  pages20Plus,

  /// Long works (`minPageCount = 50`).
  pages50Plus,
}

/// Immutable session-scoped configuration for wide discovery ranking,
/// filtering, and temporary tag steering.
///
/// Never mutates saved [TagPreferenceProfile] data or triggers persistence.
final class WideDiscoverySessionConfig {
  final WideDiscoveryEraPreset eraPreset;
  final WideDiscoveryMinPagePreset minPagePreset;
  final Set<String> boostedTagKeys;
  final Set<String> mutedTagKeys;

  WideDiscoverySessionConfig({
    this.eraPreset = WideDiscoveryEraPreset.balanced,
    this.minPagePreset = WideDiscoveryMinPagePreset.pages4Plus,
    Set<String> boostedTagKeys = const <String>{},
    Set<String> mutedTagKeys = const <String>{},
  }) : boostedTagKeys = Set<String>.unmodifiable(
         boostedTagKeys.where((k) => k.isNotEmpty),
       ),
       mutedTagKeys = Set<String>.unmodifiable(
         mutedTagKeys.where((k) => k.isNotEmpty),
       );

  const WideDiscoverySessionConfig._defaults()
    : eraPreset = WideDiscoveryEraPreset.balanced,
      minPagePreset = WideDiscoveryMinPagePreset.pages4Plus,
      boostedTagKeys = const <String>{},
      mutedTagKeys = const <String>{};

  static const WideDiscoverySessionConfig defaults =
      WideDiscoverySessionConfig._defaults();

  bool get isDefault =>
      eraPreset == WideDiscoveryEraPreset.balanced &&
      minPagePreset == WideDiscoveryMinPagePreset.pages4Plus &&
      boostedTagKeys.isEmpty &&
      mutedTagKeys.isEmpty;

  int get minPageCount {
    switch (minPagePreset) {
      case WideDiscoveryMinPagePreset.any:
        return 0;
      case WideDiscoveryMinPagePreset.pages4Plus:
        return defaultWideMinPageCount;
      case WideDiscoveryMinPagePreset.pages20Plus:
        return 20;
      case WideDiscoveryMinPagePreset.pages50Plus:
        return 50;
    }
  }

  int get deepVisibilityWindow {
    switch (eraPreset) {
      case WideDiscoveryEraPreset.balanced:
        return _deepVisibilityWindow;
      case WideDiscoveryEraPreset.moreClassics:
        return 4;
      case WideDiscoveryEraPreset.recentFirst:
        return 10;
    }
  }

  int get secondDeepVisibilityWindow {
    switch (eraPreset) {
      case WideDiscoveryEraPreset.balanced:
        return _secondDeepVisibilityWindow;
      case WideDiscoveryEraPreset.moreClassics:
        return 8;
      case WideDiscoveryEraPreset.recentFirst:
        return 0;
    }
  }

  int get thirdDeepVisibilityWindow {
    switch (eraPreset) {
      case WideDiscoveryEraPreset.balanced:
        return 0;
      case WideDiscoveryEraPreset.moreClassics:
        return 12;
      case WideDiscoveryEraPreset.recentFirst:
        return 0;
    }
  }

  int get olderDeepMinMonths {
    switch (eraPreset) {
      case WideDiscoveryEraPreset.balanced:
        return _olderDeepMinMonths;
      case WideDiscoveryEraPreset.moreClassics:
        return 2;
      case WideDiscoveryEraPreset.recentFirst:
        return 6;
    }
  }

  int get olderDeepMidTierMonths {
    switch (eraPreset) {
      case WideDiscoveryEraPreset.balanced:
        return _olderDeepMidTierMonths;
      case WideDiscoveryEraPreset.moreClassics:
        return 9;
      case WideDiscoveryEraPreset.recentFirst:
        return 18;
    }
  }

  int get olderDeepClassicTierMonths {
    switch (eraPreset) {
      case WideDiscoveryEraPreset.balanced:
        return _olderDeepClassicTierMonths;
      case WideDiscoveryEraPreset.moreClassics:
        return 18;
      case WideDiscoveryEraPreset.recentFirst:
        return 36;
    }
  }

  int get olderStratumMinAgeDays {
    switch (eraPreset) {
      case WideDiscoveryEraPreset.balanced:
        return 90;
      case WideDiscoveryEraPreset.moreClassics:
        return 60;
      case WideDiscoveryEraPreset.recentFirst:
        return 180;
    }
  }

  /// Periodic Stage-2 older-work reservation cadence (`0` disables periodic
  /// reservation).
  int get olderSlotCadence {
    switch (eraPreset) {
      case WideDiscoveryEraPreset.balanced:
        return 6;
      case WideDiscoveryEraPreset.moreClassics:
        return 4;
      case WideDiscoveryEraPreset.recentFirst:
        return 0;
    }
  }

  /// Maximum slot index eligible for periodic Stage-2 older-work reservation.
  int get maxPeriodicOlderSlot {
    switch (eraPreset) {
      case WideDiscoveryEraPreset.balanced:
        return 150;
      case WideDiscoveryEraPreset.moreClassics:
        return 150;
      case WideDiscoveryEraPreset.recentFirst:
        return 0;
    }
  }

  /// Fraction of Stage-2 detail fetch budget allocated to older-stratum works.
  double get olderEnrichQuotaRatio {
    switch (eraPreset) {
      case WideDiscoveryEraPreset.balanced:
        return 0.35;
      case WideDiscoveryEraPreset.moreClassics:
        return 0.55;
      case WideDiscoveryEraPreset.recentFirst:
        return 0.10;
    }
  }

  /// Computes a session-only score multiplier for [canonicalTags] based on
  /// [boostedTagKeys]. Returns `1.0` when no boosted tags match.
  double sessionBoostFactor(Iterable<String> canonicalTags) {
    if (boostedTagKeys.isEmpty) {
      return 1.0;
    }
    final matchedKeys = <String>{};
    for (final key in canonicalTags) {
      if (key.isNotEmpty && boostedTagKeys.contains(key)) {
        matchedKeys.add(key);
      }
    }
    final matches = matchedKeys.length;
    if (matches <= 0) {
      return 1.0;
    }
    var factor = 1.0;
    for (var i = 0; i < matches; i++) {
      factor *= _sessionTagBoostMultiplier;
    }
    return factor > _sessionTagBoostMaxMultiplier
        ? _sessionTagBoostMaxMultiplier
        : factor;
  }

  /// Returns `true` when any canonical tag in [canonicalTags] is temporarily
  /// muted for this session.
  bool isMutedForTags(Iterable<String> canonicalTags) {
    if (mutedTagKeys.isEmpty) {
      return false;
    }
    for (final key in canonicalTags) {
      if (mutedTagKeys.contains(key)) {
        return true;
      }
    }
    return false;
  }

  WideDiscoverySessionConfig copyWith({
    WideDiscoveryEraPreset? eraPreset,
    WideDiscoveryMinPagePreset? minPagePreset,
    Set<String>? boostedTagKeys,
    Set<String>? mutedTagKeys,
  }) {
    return WideDiscoverySessionConfig(
      eraPreset: eraPreset ?? this.eraPreset,
      minPagePreset: minPagePreset ?? this.minPagePreset,
      boostedTagKeys: boostedTagKeys ?? this.boostedTagKeys,
      mutedTagKeys: mutedTagKeys ?? this.mutedTagKeys,
    );
  }

  /// Cycles [canonicalTagKey] through `normal -> boosted -> muted -> normal`.
  WideDiscoverySessionConfig cycleTagSteering(String canonicalTagKey) {
    if (canonicalTagKey.isEmpty) {
      return this;
    }
    final nextBoosted = Set<String>.of(boostedTagKeys);
    final nextMuted = Set<String>.of(mutedTagKeys);
    if (nextBoosted.remove(canonicalTagKey)) {
      nextMuted.add(canonicalTagKey);
    } else if (nextMuted.remove(canonicalTagKey)) {
      // Returned to normal.
    } else {
      nextBoosted.add(canonicalTagKey);
    }
    return WideDiscoverySessionConfig(
      eraPreset: eraPreset,
      minPagePreset: minPagePreset,
      boostedTagKeys: nextBoosted,
      mutedTagKeys: nextMuted,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    if (other is! WideDiscoverySessionConfig ||
        other.eraPreset != eraPreset ||
        other.minPagePreset != minPagePreset ||
        other.boostedTagKeys.length != boostedTagKeys.length ||
        other.mutedTagKeys.length != mutedTagKeys.length) {
      return false;
    }
    return boostedTagKeys.containsAll(other.boostedTagKeys) &&
        mutedTagKeys.containsAll(other.mutedTagKeys);
  }

  @override
  int get hashCode => Object.hash(
    eraPreset,
    minPagePreset,
    Object.hashAllUnordered(boostedTagKeys),
    Object.hashAllUnordered(mutedTagKeys),
  );
}

/// Minimum relevance ratio against the strongest candidate score required for
/// older-stratum deep promotion and session older-stratum candidate checks.
const double olderDeepRelevanceFloorRatio = 0.5;
const double _unrepresentedRelevanceFloorRatio = 0.5;

/// Computes a single batch-level monotonic relevance floor for older-stratum
/// promotion, session probing, and Stage-2 diversification.
///
/// Anchors the floor to `strongestSingleTagScore * floorRatio` (where each
/// positive candidate's single-tag equivalent is `score / max(1, tagCount)`) so
/// that adding positive tags never raises a candidate's required score above a
/// lower-scoring single-tag work.
double computeOlderStratumRelevanceFloor(
  Iterable<({double score, int tagCount})> candidates, {
  double floorRatio = olderDeepRelevanceFloorRatio,
}) {
  var strongestSingleTagScore = 0.0;
  for (final candidate in candidates) {
    final score = candidate.score;
    if (score <= 0.0) {
      continue;
    }
    final normalizedTagCount = candidate.tagCount > 1 ? candidate.tagCount : 1;
    final singleTagEquiv = score / normalizedTagCount;
    if (singleTagEquiv > strongestSingleTagScore) {
      strongestSingleTagScore = singleTagEquiv;
    }
  }
  return strongestSingleTagScore > 0.0
      ? strongestSingleTagScore * floorRatio
      : 0.0;
}

/// Returns whether an older-stratum candidate's effective [score] meets the
/// monotonic batch [relevanceFloor]. Non-positive scores never qualify.
bool meetsOlderStratumRelevanceFloor({
  required double score,
  required double relevanceFloor,
}) {
  return score > 0.0 && score >= relevanceFloor;
}

/// Computes the default adaptive per-tag exposure ceiling for [limit] picks.
int defaultWideMaxPerTag(int limit) {
  if (limit <= 0) {
    return 0;
  }
  return math.max(2, (limit + 2) ~/ 3);
}

/// Re-ranks wide discovery picks from explicit multi-page tag results.
///
/// Returns at most [limit] deterministic [DiscoveryPick]s. Only works under
/// non-excluded `byTag` keys survive, and [excludedIds], [seenIds],
/// `profile.resolvedWorkSources`, excluded tag pages, and invalid IDs remain
/// hard-filtered by [mixDiscovery]. Positive works always precede neutral
/// works, which precede negative works; deep promotion never overrules those
/// exclusions or promotes a non-positive work.
///
/// [maxPerTag] enforces an adaptive positive-tag exposure ceiling while
/// alternatives remain. Every actual non-ubiquitous positive matched label
/// consumes exposure; ubiquitous metadata labels are ignored by the shared plan.
/// When omitted, [defaultWideMaxPerTag]
/// is used. [priorPicks] carries visible session history into later batches so
/// per-tag balance does not reset at each page/reveal.
List<DiscoveryPick> rankWidePicks({
  required TagPreferenceProfile profile,
  required Map<String, List<ComicSimple>> byTag,
  required Set<int> excludedIds,
  required Set<int> seenIds,
  required Set<int> deeperIds,
  Set<int> priorSeenIds = const <int>{},
  Set<int> explicitlySelectedIds = const <int>{},
  Set<int> hardExcludedIds = const <int>{},
  Map<int, int> resolvedPageCountById = const <int, int>{},
  Map<int, int> resolvedFavoriteCountById = const <int, int>{},
  DateTime? nowUtc,
  int? minPageCount,
  WideDiscoverySessionConfig sessionConfig =
      WideDiscoverySessionConfig.defaults,
  int limit = 18,
  int? maxPerTag,
  bool applyTagRarity = false,
  Map<String, int>? tagMaxPages,
  List<DiscoveryPick> priorPicks = const <DiscoveryPick>[],
  List<WatchedArtist> watchedArtists = const <WatchedArtist>[],
  ZhConverter? zhConverter,
  BridgedDiscoverExclusions? discoverExclusions,
  DiscoverDetailMetadata? Function(int workId)? discoverMetadataLookup,
}) {
  if (limit <= 0 || byTag.isEmpty) {
    return const <DiscoveryPick>[];
  }
  final effectiveMinPageCount = minPageCount ?? sessionConfig.minPageCount;

  final effectiveSelected = hardExcludedIds.isEmpty
      ? explicitlySelectedIds
      : <int>{
          for (final id in explicitlySelectedIds)
            if (!hardExcludedIds.contains(id)) id,
        };
  final effectiveExcluded = <int>{
    for (final id in excludedIds)
      if (!effectiveSelected.contains(id)) id,
    for (final id in hardExcludedIds)
      if (id > 0) id,
  };
  final effectiveSeen = effectiveSelected.isEmpty
      ? seenIds
      : <int>{
          for (final id in seenIds)
            if (!effectiveSelected.contains(id)) id,
        };

  final base = mixDiscovery(
    profile: profile,
    byTag: byTag,
    excludedIds: effectiveExcluded,
    seenIds: effectiveSeen,
    limit: _maxWideCandidates,
    applyTagRarity: applyTagRarity,
    tagMaxPages: tagMaxPages,
  );
  if (base.isEmpty) {
    return const <DiscoveryPick>[];
  }

  final activeZhConverter =
      zhConverter ?? discoverMatcherProvider.currentConverter;
  final activeNowUtc = nowUtc ?? DateTime.now().toUtc();
  final preparedCreatorMatcher = watchedArtists.isEmpty
      ? null
      : PreparedCreatorWatchMatcher(
          watchedArtists,
          zhConverter: activeZhConverter,
        );
  final positives = <_WideCandidate>[];
  final seenPositives = <_WideCandidate>[];
  for (var i = 0; i < base.length; i++) {
    final pick = base[i];
    final canonicalTags = <String>[];
    final seenTags = <String>{};
    for (final label in pick.matchedTags) {
      final key = profile.tagKey(label);
      if (key.isEmpty || !seenTags.add(key)) {
        continue;
      }
      canonicalTags.add(key);
    }
    if (sessionConfig.isMutedForTags(canonicalTags)) {
      continue;
    }
    var adjustedScore = pick.score;
    int? resolvedFavCount;
    double? favQualityFactor;
    if (adjustedScore > 0.0 && resolvedFavoriteCountById.isNotEmpty) {
      final favCount = resolvedFavoriteCountById[pick.comic.id];
      if (favCount != null) {
        final factor = computeAgeAdjustedFavoriteQualityFactor(
          favoriteCount: favCount,
          listedDate: pick.comic.listedDate,
          nowUtc: activeNowUtc,
        );
        resolvedFavCount = favCount;
        favQualityFactor = factor;
        adjustedScore = quantizeRecommendScore(adjustedScore * factor);
      }
    }
    if (adjustedScore > 0.0 && sessionConfig.boostedTagKeys.isNotEmpty) {
      final boostFactor = sessionConfig.sessionBoostFactor(canonicalTags);
      if (boostFactor != 1.0) {
        adjustedScore = quantizeRecommendScore(adjustedScore * boostFactor);
      }
    }
    final resolvedPageCount = resolveCandidatePageCount(
      pick.comic.id,
      resolvedPageCountById: resolvedPageCountById,
      comicPageCount: pick.comic.pageCount,
    );
    if (!passesStrictWideFeedGate(
      workId: pick.comic.id,
      score: adjustedScore,
      tags: pick.matchedTags,
      profile: profile,
      excludedIds: effectiveExcluded,
      hardExcludedIds: hardExcludedIds,
      pageCount: resolvedPageCount,
      minPageCount: effectiveMinPageCount,
      title: pick.comic.title,
      discoverExclusions: discoverExclusions,
      discoverMetadata: discoverMetadataLookup?.call(pick.comic.id),
    )) {
      continue;
    }
    final isPriorSeen =
        priorSeenIds.contains(pick.comic.id) &&
        !effectiveSelected.contains(pick.comic.id);
    final creatorResult = preparedCreatorMatcher == null
        ? (boost: 0.0, matchedCreators: const <String>[])
        : preparedCreatorMatcher.scoreBoost(pick.comic.title);
    final enrichedPick =
        creatorResult.matchedCreators.isEmpty && adjustedScore == pick.score
        ? pick
        : DiscoveryPick(
            comic: pick.comic,
            matchedTags: pick.matchedTags,
            matchedCreators: creatorResult.matchedCreators.isEmpty
                ? pick.matchedCreators
                : creatorResult.matchedCreators,
            score: adjustedScore,
            rankingMetadata: pick.rankingMetadata,
          );
    final baseScore = pick.score;
    final candidate = _WideCandidate(
      pick: enrichedPick,
      baseScore: baseScore,
      baseRankingScore: quantizeRecommendScore(baseScore + creatorResult.boost),
      rankingScore: quantizeRecommendScore(adjustedScore + creatorResult.boost),
      canonicalTags: canonicalTags,
      tagSetKey: canonicalTags.join('\x00'),
      baseOrder: i,
      isPositiveDeep: adjustedScore > 0.0 && deeperIds.contains(pick.comic.id),
      listedDate: _utcCalendarDate(pick.comic.listedDate),
      titleKey: _discoveryTitleKey(pick.comic.title),
      resolvedFavoriteCount: resolvedFavCount,
      favoriteQualityFactor: favQualityFactor,
    );
    if (isPriorSeen) {
      seenPositives.add(candidate);
    } else {
      positives.add(candidate);
    }
  }

  final allCandidates = <_WideCandidate>[...positives, ...seenPositives];
  final exposurePlan = TagExposurePlan(
    profile,
    allCandidates.map((candidate) => candidate.canonicalTags),
  );
  for (final candidate in allCandidates) {
    candidate.diversityTags = exposurePlan.tags(candidate.canonicalTags);
  }

  if (positives.isEmpty && seenPositives.isEmpty) {
    return const <DiscoveryPick>[];
  }

  positives.sort(_compareWideCandidates);
  seenPositives.sort(_compareWideCandidates);

  final effectiveCap = (maxPerTag != null && maxPerTag > 0)
      ? maxPerTag
      : defaultWideMaxPerTag(limit);
  final selected = <_WideCandidate>[];
  final diversityState = _DiversityState(
    initialTagExposure: _buildWidePriorTagExposure(
      priorPicks,
      exposurePlan: exposurePlan,
    ),
  );
  if (positives.isNotEmpty) {
    _selectDiversifiedPositives(
      pool: positives,
      maxTake: math.min(limit, positives.length),
      selected: selected,
      maxPerTag: effectiveCap,
      state: diversityState,
    );
  }
  if (selected.length < limit && seenPositives.isNotEmpty) {
    _selectDiversifiedPositives(
      pool: seenPositives,
      maxTake: math.min(limit - selected.length, seenPositives.length),
      selected: selected,
      maxPerTag: effectiveCap,
      state: diversityState,
    );
  }

  final promotionPool = positives.isNotEmpty ? positives : seenPositives;
  final newestPositiveDate = _newestPositiveDate(promotionPool);
  if (promotionPool.any((candidate) => candidate.isPositiveDeep)) {
    _promoteDeepWork(
      positives: promotionPool,
      selected: selected,
      limit: limit,
      sessionConfig: sessionConfig,
    );
  }

  return List<DiscoveryPick>.unmodifiable(<DiscoveryPick>[
    for (final candidate in selected)
      _attachRankingMetadata(
        candidate,
        newestPositiveDate: newestPositiveDate,
        sessionConfig: sessionConfig,
      ),
  ]);
}

DiscoveryPick _attachRankingMetadata(
  _WideCandidate candidate, {
  required DateTime? newestPositiveDate,
  required WideDiscoverySessionConfig sessionConfig,
}) {
  final classicAgeTier = _olderDeepAgeTier(
    candidate.listedDate,
    newestPositiveDate,
    sessionConfig: sessionConfig,
  );
  final existing = candidate.pick.rankingMetadata;
  final metadata = DiscoveryRankingMetadata(
    isDeepStratum:
        candidate.isPositiveDeep || (existing?.isDeepStratum ?? false),
    promotedAsDeep:
        candidate.promotedAsDeep || (existing?.promotedAsDeep ?? false),
    classicAgeTier: classicAgeTier > (existing?.classicAgeTier ?? 0)
        ? classicAgeTier
        : (existing?.classicAgeTier ?? 0),
    resolvedFavoriteCount:
        candidate.resolvedFavoriteCount ?? existing?.resolvedFavoriteCount,
    favoriteQualityFactor:
        candidate.favoriteQualityFactor ?? existing?.favoriteQualityFactor,
  );
  if (!metadata.hasAnySignal) {
    return candidate.pick;
  }
  return DiscoveryPick(
    comic: candidate.pick.comic,
    matchedTags: candidate.pick.matchedTags,
    matchedCreators: candidate.pick.matchedCreators,
    score: candidate.pick.score,
    rankingMetadata: metadata,
  );
}

void _selectDiversifiedPositives({
  required List<_WideCandidate> pool,
  required int maxTake,
  required List<_WideCandidate> selected,
  required int maxPerTag,
  required _DiversityState state,
}) {
  final n = pool.length;
  if (n == 0 || maxTake <= 0) {
    return;
  }
  final reserveUnrepresented = maxTake >= 6;
  final deepCountByTag = <String, int>{};
  final maxExp = Int32List(n);
  final unrepCount = Int32List(n);
  final tagToCandidates = <String, List<int>>{};
  for (var i = 0; i < n; i++) {
    final candidate = pool[i];
    if (candidate.isPositiveDeep && candidate.primaryTag.isNotEmpty) {
      deepCountByTag[candidate.primaryTag] =
          (deepCountByTag[candidate.primaryTag] ?? 0) + 1;
    }
    final routes = candidate.diversityTags;
    var maxE = 0;
    var unrep = 0;
    for (var j = 0; j < routes.length; j++) {
      final tag = routes[j];
      final exp = state.tagExposure[tag] ?? 0;
      if (exp > maxE) {
        maxE = exp;
      }
      if (exp == 0) {
        unrep++;
      }
      (tagToCandidates[tag] ??= <int>[]).add(i);
    }
    maxExp[i] = maxE;
    unrepCount[i] = unrep;
  }

  for (var step = 0; step < maxTake; step++) {
    var bestExposureRound = 0x3fffffff;
    var bestAvailableBaseScore = double.negativeInfinity;
    var bestUnrepBaseScore = double.negativeInfinity;
    _WideCandidate? bestAny;
    var bestAnyEffective = double.negativeInfinity;
    _WideCandidate? bestUnrep;
    var bestUnrepEffective = double.negativeInfinity;

    for (var i = 0; i < n; i++) {
      final candidate = pool[i];
      if (candidate.picked) {
        continue;
      }
      final routes = candidate.diversityTags;
      final int exposureRound;
      if (maxPerTag <= 0) {
        exposureRound = 0;
      } else if (routes.isEmpty) {
        exposureRound = 0x3fffffff;
      } else {
        final overflow = maxExp[i] - maxPerTag + 1;
        exposureRound = overflow > 0 ? overflow : 0;
      }

      if (exposureRound > bestExposureRound) {
        continue;
      }
      if (exposureRound < bestExposureRound) {
        bestExposureRound = exposureRound;
        bestAvailableBaseScore = double.negativeInfinity;
        bestUnrepBaseScore = double.negativeInfinity;
        bestAny = null;
        bestAnyEffective = double.negativeInfinity;
        bestUnrep = null;
        bestUnrepEffective = double.negativeInfinity;
      }

      final baseScore = candidate.pick.score;
      if (baseScore > bestAvailableBaseScore) {
        bestAvailableBaseScore = baseScore;
      }

      final double factor;
      if (routes.isEmpty) {
        factor = 1.0;
      } else {
        final repeatedLabelExposure = maxExp[i];
        final redundantSetExposure = candidate.tagSetKey.isEmpty
            ? 0
            : (state.setExposure[candidate.tagSetKey] ?? 0);
        final repeatedTitleExposure = candidate.titleKey.isEmpty
            ? 0
            : (state.titleExposure[candidate.titleKey] ?? 0);
        factor =
            1.0 /
            (1.0 +
                _labelExposureDecay * repeatedLabelExposure +
                _redundancyDecay * redundantSetExposure +
                _titleExposureDecay * repeatedTitleExposure);
      }
      final effective = quantizeRecommendScore(candidate.rankingScore * factor);

      if (bestAny == null ||
          effective > bestAnyEffective ||
          (effective == bestAnyEffective &&
              _isPreferredSameScoreCandidate(
                candidate,
                bestAny,
                state,
                deepCountByTag,
              ))) {
        bestAny = candidate;
        bestAnyEffective = effective;
      }

      if (reserveUnrepresented && unrepCount[i] > 0) {
        if (baseScore > bestUnrepBaseScore) {
          bestUnrepBaseScore = baseScore;
        }
        if (bestUnrep == null ||
            effective > bestUnrepEffective ||
            (effective == bestUnrepEffective &&
                _isPreferredSameScoreCandidate(
                  candidate,
                  bestUnrep,
                  state,
                  deepCountByTag,
                ))) {
          bestUnrep = candidate;
          bestUnrepEffective = effective;
        }
      }
    }

    if (bestAny == null) {
      break;
    }

    // Prefer an uncovered positive interest only when its base relevance clears
    // a minimum fraction of the best available candidate in the active round,
    // so weak single-tag matches never displace strong multi-tag works.
    final unrepresentedFloor = bestAvailableBaseScore > 0.0
        ? bestAvailableBaseScore * _unrepresentedRelevanceFloorRatio
        : 0.0;
    final best =
        (reserveUnrepresented &&
            bestUnrep != null &&
            bestUnrepBaseScore >= unrepresentedFloor)
        ? bestUnrep
        : bestAny;

    best.picked = true;
    selected.add(best);
    state.record(best);

    final pickedRoutes = best.diversityTags;
    for (var j = 0; j < pickedRoutes.length; j++) {
      final tag = pickedRoutes[j];
      final newExp = state.tagExposure[tag]!;
      final affected = tagToCandidates[tag];
      if (affected == null) {
        continue;
      }
      for (var k = 0; k < affected.length; k++) {
        final idx = affected[k];
        if (pool[idx].picked) {
          continue;
        }
        if (newExp == 1) {
          unrepCount[idx]--;
        }
        if (newExp > maxExp[idx]) {
          maxExp[idx] = newExp;
        }
      }
    }
  }
}

void _promoteDeepWork({
  required List<_WideCandidate> positives,
  required List<_WideCandidate> selected,
  required int limit,
  required WideDiscoverySessionConfig sessionConfig,
}) {
  if (selected.isEmpty) {
    return;
  }
  final firstWindow = sessionConfig.deepVisibilityWindow;
  final secondWindow = sessionConfig.secondDeepVisibilityWindow;
  final thirdWindow = sessionConfig.thirdDeepVisibilityWindow;
  if (firstWindow <= 0) {
    return;
  }
  final windowEnd = math.min(firstWindow, selected.length) - 1;
  _WideCandidate? firstDeepInWindow;
  for (var i = 0; i <= windowEnd; i++) {
    if (selected[i].isPositiveDeep) {
      firstDeepInWindow = selected[i];
      break;
    }
  }

  if (firstDeepInWindow == null) {
    final bestDeep = _selectDeepToPromote(
      positives,
      sessionConfig: sessionConfig,
    );
    if (bestDeep != null) {
      final targetIndex = math.min(firstWindow - 1, selected.length - 1);
      final existingIndex = selected.indexOf(bestDeep);
      if (existingIndex >= 0) {
        selected.removeAt(existingIndex);
        selected.insert(targetIndex, bestDeep);
      } else {
        selected.insert(targetIndex, bestDeep);
        if (selected.length > limit) {
          selected.removeLast();
        }
      }
      bestDeep.promotedAsDeep = true;
      firstDeepInWindow = bestDeep;
    }
  }

  // When the batch is large enough, ensure a qualified older-tier classic
  // (age tier >= 1) is not blocked by recent page-2 items (age tier 0), and
  // otherwise ensure a second distinct positive deep work is visible without
  // disturbing slots 0..firstWindow-1.
  _WideCandidate? secondDeepInWindow;
  if (secondWindow > 0 &&
      limit >= secondWindow &&
      selected.length >= secondWindow &&
      firstDeepInWindow != null) {
    final newestPositiveDate = _newestPositiveDate(positives);
    var olderInWindowCount = 0;
    for (var i = 0; i < secondWindow; i++) {
      final candidate = selected[i];
      if (candidate.isPositiveDeep &&
          _olderDeepAgeTier(
                candidate.listedDate,
                newestPositiveDate,
                sessionConfig: sessionConfig,
              ) >=
              1) {
        olderInWindowCount++;
      }
    }
    var deepCount = 0;
    for (final candidate in selected) {
      if (candidate.isPositiveDeep) {
        deepCount++;
      }
    }
    _WideCandidate? secondDeep;
    if (olderInWindowCount == 0) {
      secondDeep = _selectDeepToPromote(
        positives,
        exclude: <_WideCandidate>{firstDeepInWindow},
        requireOlderTier: true,
        sessionConfig: sessionConfig,
      );
    }
    if (secondDeep == null && deepCount < 2) {
      secondDeep = _selectDeepToPromote(
        positives,
        exclude: <_WideCandidate>{firstDeepInWindow},
        sessionConfig: sessionConfig,
      );
    }
    if (secondDeep != null) {
      final targetIndex = math.min(secondWindow - 1, selected.length - 1);
      final existingIndex = selected.indexOf(secondDeep);
      if (existingIndex >= 0) {
        if (existingIndex > targetIndex) {
          selected.removeAt(existingIndex);
          selected.insert(targetIndex, secondDeep);
        }
      } else {
        selected.insert(targetIndex, secondDeep);
        if (selected.length > limit) {
          selected.removeLast();
        }
      }
      secondDeep.promotedAsDeep = true;
      secondDeepInWindow = secondDeep;
    }
  }

  // In classics-first mode, promote an additional older-tier classic into the
  // third visibility window when available.
  if (thirdWindow > 0 &&
      limit >= thirdWindow &&
      selected.length >= thirdWindow &&
      firstDeepInWindow != null) {
    final newestPositiveDate = _newestPositiveDate(positives);
    final excluded = <_WideCandidate>{
      firstDeepInWindow,
      if (secondDeepInWindow != null) secondDeepInWindow,
    };
    for (var i = 0; i < thirdWindow; i++) {
      final candidate = selected[i];
      if (_olderDeepAgeTier(
            candidate.listedDate,
            newestPositiveDate,
            sessionConfig: sessionConfig,
          ) >=
          1) {
        excluded.add(candidate);
      }
    }
    final thirdDeep = _selectDeepToPromote(
      positives,
      exclude: excluded,
      requireOlderTier: true,
      sessionConfig: sessionConfig,
    );
    if (thirdDeep != null) {
      final targetIndex = math.min(thirdWindow - 1, selected.length - 1);
      final existingIndex = selected.indexOf(thirdDeep);
      if (existingIndex >= 0) {
        if (existingIndex > targetIndex) {
          selected.removeAt(existingIndex);
          selected.insert(targetIndex, thirdDeep);
        }
      } else {
        selected.insert(targetIndex, thirdDeep);
        if (selected.length > limit) {
          selected.removeLast();
        }
      }
      thirdDeep.promotedAsDeep = true;
    }
  }
}

DateTime? _newestPositiveDate(List<_WideCandidate> positives) {
  DateTime? newest;
  for (final candidate in positives) {
    final date = candidate.listedDate;
    if (date != null && (newest == null || date.isAfter(newest))) {
      newest = date;
    }
  }
  return newest;
}

_WideCandidate? _selectDeepToPromote(
  List<_WideCandidate> positives, {
  Set<_WideCandidate> exclude = const <_WideCandidate>{},
  bool requireOlderTier = false,
  WideDiscoverySessionConfig sessionConfig =
      WideDiscoverySessionConfig.defaults,
}) {
  DateTime? newestPositiveDate;
  for (final candidate in positives) {
    final date = candidate.listedDate;
    if (date != null &&
        (newestPositiveDate == null || date.isAfter(newestPositiveDate))) {
      newestPositiveDate = date;
    }
  }
  final olderRelevanceFloor = computeOlderStratumRelevanceFloor(
    positives.map(
      (candidate) => (
        score: candidate.baseScore,
        tagCount: candidate.canonicalTags.length,
      ),
    ),
  );

  _WideCandidate? bestDeep;
  _WideCandidate? bestOlderDeep;
  for (final candidate in positives) {
    if (!candidate.isPositiveDeep || exclude.contains(candidate)) {
      continue;
    }
    if (!meetsOlderStratumRelevanceFloor(
      score: candidate.baseRankingScore,
      relevanceFloor: olderRelevanceFloor,
    )) {
      continue;
    }
    if (!requireOlderTier &&
        (bestDeep == null || _compareWideCandidates(candidate, bestDeep) < 0)) {
      bestDeep = candidate;
    }
    final tier = _olderDeepAgeTier(
      candidate.listedDate,
      newestPositiveDate,
      sessionConfig: sessionConfig,
    );
    if (tier <= 0) {
      continue;
    }
    if (bestOlderDeep == null ||
        _compareOlderDeepCandidates(candidate, bestOlderDeep) < 0) {
      bestOlderDeep = candidate;
    }
  }
  return requireOlderTier ? bestOlderDeep : (bestOlderDeep ?? bestDeep);
}

int _olderDeepAgeTier(
  DateTime? date,
  DateTime? newestPositiveDate, {
  WideDiscoverySessionConfig sessionConfig =
      WideDiscoverySessionConfig.defaults,
}) {
  if (date == null || newestPositiveDate == null) {
    return 0;
  }
  final monthDelta =
      _calendarMonthIndex(newestPositiveDate) - _calendarMonthIndex(date);
  if (monthDelta >= sessionConfig.olderDeepClassicTierMonths) {
    return 3;
  }
  if (monthDelta >= sessionConfig.olderDeepMidTierMonths) {
    return 2;
  }
  if (monthDelta >= sessionConfig.olderDeepMinMonths) {
    return 1;
  }
  return 0;
}

int _calendarMonthIndex(DateTime date) => date.year * 12 + (date.month - 1);

int _compareOlderDeepCandidates(_WideCandidate a, _WideCandidate b) {
  final byScore = b.rankingScore.compareTo(a.rankingScore);
  if (byScore != 0) {
    return byScore;
  }
  final byTagCount = b.canonicalTags.length.compareTo(a.canonicalTags.length);
  if (byTagCount != 0) {
    return byTagCount;
  }
  final byBaseOrder = a.baseOrder.compareTo(b.baseOrder);
  if (byBaseOrder != 0) {
    return byBaseOrder;
  }
  final dateA = a.listedDate;
  final dateB = b.listedDate;
  if (dateA != null && dateB != null) {
    final byDate = dateA.compareTo(dateB);
    if (byDate != 0) {
      return byDate;
    }
  }
  return a.pick.comic.id.compareTo(b.pick.comic.id);
}

String _discoveryTitleKey(String raw) => defaultCanonicalizeTag(raw);

/// Reduces a listed webpage date to its UTC calendar day; `null` stays `null`.
DateTime? _utcCalendarDate(DateTime? value) {
  if (value == null) {
    return null;
  }
  final utc = value.toUtc();
  return DateTime.utc(utc.year, utc.month, utc.day);
}

int _compareWideCandidates(_WideCandidate a, _WideCandidate b) {
  final byScore = b.rankingScore.compareTo(a.rankingScore);
  if (byScore != 0) {
    return byScore;
  }
  final byTagCount = b.canonicalTags.length.compareTo(a.canonicalTags.length);
  if (byTagCount != 0) {
    return byTagCount;
  }
  final byBaseOrder = a.baseOrder.compareTo(b.baseOrder);
  if (byBaseOrder != 0) {
    return byBaseOrder;
  }
  return a.pick.comic.id.compareTo(b.pick.comic.id);
}

Map<String, int> _buildWidePriorTagExposure(
  List<DiscoveryPick> priorPicks, {
  required TagExposurePlan exposurePlan,
}) {
  final exposure = <String, int>{};
  for (final pick in priorPicks) {
    if (pick.score > 0.0) {
      recordTagExposure(exposurePlan.tags(pick.matchedTags), exposure);
    }
  }
  return exposure;
}

class _WideCandidate {
  final DiscoveryPick pick;
  final double baseScore;
  final double baseRankingScore;
  final double rankingScore;
  final List<String> canonicalTags;
  final String tagSetKey;
  final int baseOrder;
  final bool isPositiveDeep;
  final DateTime? listedDate;
  // Exact normalized title only; this is a conservative duplicate-work signal,
  // not a guessed series or author key.
  final String titleKey;
  final int? resolvedFavoriteCount;
  final double? favoriteQualityFactor;
  List<String> diversityTags = const <String>[];
  bool picked = false;
  bool promotedAsDeep = false;

  _WideCandidate({
    required this.pick,
    required this.baseScore,
    required this.baseRankingScore,
    required this.rankingScore,
    required this.canonicalTags,
    required this.tagSetKey,
    required this.baseOrder,
    required this.isPositiveDeep,
    required this.listedDate,
    required this.titleKey,
    this.resolvedFavoriteCount,
    this.favoriteQualityFactor,
  });

  String get primaryTag => canonicalTags.isEmpty ? '' : canonicalTags.first;
}

bool _isPreferredSameScoreCandidate(
  _WideCandidate candidate,
  _WideCandidate best,
  _DiversityState state,
  Map<String, int> deepCountByTag,
) {
  if (candidate.primaryTag.isNotEmpty &&
      candidate.primaryTag == best.primaryTag &&
      candidate.isPositiveDeep != best.isPositiveDeep &&
      (deepCountByTag[candidate.primaryTag] ?? 0) >= 2) {
    final lastWasDeep = state.lastWasDeepByTag[candidate.primaryTag];
    if (lastWasDeep != null) {
      final wantDeep = !lastWasDeep;
      if (candidate.isPositiveDeep == wantDeep) {
        return true;
      }
      if (best.isPositiveDeep == wantDeep) {
        return false;
      }
    }
  }
  return _compareWideCandidates(candidate, best) < 0;
}

class _DiversityState {
  final Map<String, int> tagExposure = <String, int>{};
  final Map<String, int> setExposure = <String, int>{};
  final Map<String, int> titleExposure = <String, int>{};
  final Map<String, bool> lastWasDeepByTag = <String, bool>{};

  _DiversityState({
    Map<String, int> initialTagExposure = const <String, int>{},
  }) {
    tagExposure.addAll(initialTagExposure);
  }

  void record(_WideCandidate candidate) {
    recordTagExposure(candidate.diversityTags, tagExposure);
    if (candidate.primaryTag.isNotEmpty) {
      lastWasDeepByTag[candidate.primaryTag] = candidate.isPositiveDeep;
    }
    if (candidate.tagSetKey.isNotEmpty) {
      setExposure[candidate.tagSetKey] =
          (setExposure[candidate.tagSetKey] ?? 0) + 1;
    }
    if (candidate.titleKey.isNotEmpty) {
      titleExposure[candidate.titleKey] =
          (titleExposure[candidate.titleKey] ?? 0) + 1;
    }
  }
}
