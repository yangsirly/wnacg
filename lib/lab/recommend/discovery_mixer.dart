// Experimental pure-Dart local discovery tag selector and multi-tag mixer for
// wnacg Lab.
//
// Attribution & boundaries:
// - Original independent Dart implementation with zero IO, zero network access,
//   and zero changes to TagRecommendationEngine / TagPreferenceProfile APIs.
// - Conceptual inspiration (multi-tag merging, priority-ordered tag selection,
//   and diverse cross-source interleaving) acknowledges
//   HongShi2333/jmcomic-next @ 50428f13efd23e359897972442afb0ebdd0c7dfd
//   (GPL-3.0) as read-only reference; no upstream source code was copied.
// - Explicit tag pages only: only normalized keys of `byTag` under which a
//   comic appeared are treated as known tag matches. Never infers tags from
//   titles or covers, never invents categories, and never assigns negative
//   signals for absent tags.
//
// Algorithm & tradeoffs:
// - Bounded-bucket dampened mixing avoids O(N^2) all-pairs similarity matrices:
//   total worst-case cost is O(E + N log N) time and O(N) memory, where E is
//   the total `(tag, comic)` input count and N is surviving unique comics.
// - Active mixing buckets are capped at 18 (up to 8 multi-tag pair buckets +
//   1 multi overflow + up to 8 single-tag buckets + 1 single overflow), so each
//   output slot examines at most 18 bucket heads (O(1) per pick).
// - Tradeoff: capping buckets and dampening by primary/pair tag rather than
//   pairwise Jaccard similarity may slightly under-diversify exotic 4+-tag
//   overlap shapes, in exchange for predictable low-latency Android execution
//   and strict determinism independent of `byTag` key insertion order.

import 'dart:math' as math;

import 'package:wnacg/basic/entities.dart';

import 'recommend_helpers.dart';
import 'scoring_kernel.dart';
import 'tag_engine.dart';
import 'tag_exposure.dart';

export 'scoring_kernel.dart'
    show
        computeLocalTagRarityFactors,
        computeTagGeneralityFactor,
        computeTagGeneralityFactors;

const double _multiExposureDecay = 0.12;
const double _multiExposureFloor = 0.80;
const double _singleExposureDecay = 0.50;
const int _maxConsecutiveSingleTag = 3;
const int _maxPrimaryMultiBuckets = 8;
const int _maxPrimarySingleBuckets = 8;

final RegExp _controlCharsPattern = RegExp(r'[\x00-\x1F\x7F]+');
final RegExp _collapseWhitespacePattern = RegExp(r'\s+');

/// Optional ranking and promotion metadata attached to a [DiscoveryPick]
/// during wide discovery ranking or Stage-2 detail enrichment.
///
/// Carries only observed/derived local ranking signals (deep-stratum status,
/// classic age tier, resolved favorite count, and age-adjusted favorite quality
/// factor) so cards and expanded reason panels can explain why older or
/// high-favorite works rank near the top.
final class DiscoveryRankingMetadata {
  /// Whether the work was observed on a deeper tag page (page > 1).
  final bool isDeepStratum;

  /// Whether the work was explicitly promoted into an earlier visibility slot
  /// by deep/classic promotion logic.
  final bool promotedAsDeep;

  /// Classic age tier relative to the batch's newest positive listing date:
  /// - `0`: recent or undated
  /// - `1`: older tier (e.g. >= 3 months)
  /// - `2`: mid-classic tier (e.g. >= 12 months)
  /// - `3`: classic tier (e.g. >= 24 months)
  final int classicAgeTier;

  /// Resolved favorite count from detail metadata when available.
  final int? resolvedFavoriteCount;

  /// Age-adjusted favorite quality multiplier (`[0.75, 1.45]`) when computed.
  final double? favoriteQualityFactor;

  const DiscoveryRankingMetadata({
    this.isDeepStratum = false,
    this.promotedAsDeep = false,
    this.classicAgeTier = 0,
    this.resolvedFavoriteCount,
    this.favoriteQualityFactor,
  });

  bool get hasFavoriteBoost =>
      favoriteQualityFactor != null && favoriteQualityFactor! >= 1.08;

  bool get hasAnySignal =>
      isDeepStratum ||
      promotedAsDeep ||
      classicAgeTier > 0 ||
      resolvedFavoriteCount != null ||
      (favoriteQualityFactor != null && favoriteQualityFactor != 1.0);

  DiscoveryRankingMetadata copyWith({
    bool? isDeepStratum,
    bool? promotedAsDeep,
    int? classicAgeTier,
    int? resolvedFavoriteCount,
    double? favoriteQualityFactor,
  }) {
    return DiscoveryRankingMetadata(
      isDeepStratum: isDeepStratum ?? this.isDeepStratum,
      promotedAsDeep: promotedAsDeep ?? this.promotedAsDeep,
      classicAgeTier: classicAgeTier ?? this.classicAgeTier,
      resolvedFavoriteCount:
          resolvedFavoriteCount ?? this.resolvedFavoriteCount,
      favoriteQualityFactor:
          favoriteQualityFactor ?? this.favoriteQualityFactor,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    return other is DiscoveryRankingMetadata &&
        other.isDeepStratum == isDeepStratum &&
        other.promotedAsDeep == promotedAsDeep &&
        other.classicAgeTier == classicAgeTier &&
        other.resolvedFavoriteCount == resolvedFavoriteCount &&
        other.favoriteQualityFactor == favoriteQualityFactor;
  }

  @override
  int get hashCode => Object.hash(
    isDeepStratum,
    promotedAsDeep,
    classicAgeTier,
    resolvedFavoriteCount,
    favoriteQualityFactor,
  );

  @override
  String toString() =>
      'DiscoveryRankingMetadata(deep: $isDeepStratum, promoted: $promotedAsDeep, classicTier: $classicAgeTier, favCount: $resolvedFavoriteCount, favFactor: $favoriteQualityFactor)';
}

/// Immutable ranked discovery item merged from explicit WNACG tag pages.
///
/// [matchedTags] contains only normalized real tags from `byTag` under which
/// [comic] appeared, ordered from strongest to weakest preference signal.
/// [score] is the comic's quantized deterministic preference score derived from
/// the profile and [matchedTags] (not mutated by diversification dampening).
final class DiscoveryPick {
  final ComicSimple comic;
  final List<String> matchedTags;
  final List<String> matchedCreators;
  final double score;
  final DiscoveryRankingMetadata? rankingMetadata;

  DiscoveryPick({
    required this.comic,
    required List<String> matchedTags,
    List<String> matchedCreators = const <String>[],
    required this.score,
    this.rankingMetadata,
  }) : matchedTags = List<String>.unmodifiable(matchedTags),
       matchedCreators = List<String>.unmodifiable(matchedCreators);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    if (other is! DiscoveryPick ||
        other.comic != comic ||
        other.score != score ||
        other.rankingMetadata != rankingMetadata ||
        other.matchedTags.length != matchedTags.length ||
        other.matchedCreators.length != matchedCreators.length) {
      return false;
    }
    for (var i = 0; i < matchedTags.length; i++) {
      if (other.matchedTags[i] != matchedTags[i]) {
        return false;
      }
    }
    for (var i = 0; i < matchedCreators.length; i++) {
      if (other.matchedCreators[i] != matchedCreators[i]) {
        return false;
      }
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
    comic,
    score,
    rankingMetadata,
    Object.hashAll(matchedTags),
    Object.hashAll(matchedCreators),
  );

  @override
  String toString() =>
      'DiscoveryPick(id: ${comic.id}, score: $score, matchedTags: $matchedTags, matchedCreators: $matchedCreators, rankingMetadata: $rankingMetadata)';
}

/// Selects up to [limit] positive, non-excluded tags from [profile] for
/// querying explicit WNACG tag pages (default 3).
///
/// Preserves [TagRecommendationEngine]'s signal priority (`explicit > folder >
/// imported > reading`, including depth and time decay) via
/// `profile.tagAffinities`, breaking score ties by `profile.orderedTags` rank
/// and canonical key. When fewer than [limit] positive-affinity tags exist,
/// backfills remaining slots from non-excluded, non-negative
/// `profile.orderedTags`. Never invents tags or categories.
List<String> suggestedDiscoveryTags(
  TagPreferenceProfile profile, {
  int limit = 3,
  Map<String, int>? tagMaxPages,
}) {
  if (limit <= 0) {
    return const <String>[];
  }

  final orderedRankMap = _buildOrderedRankMap(profile);
  var maxTagDocCount = 0;
  for (final count in profile.tagWorkCounts.values) {
    if (count > maxTagDocCount) {
      maxTagDocCount = count;
    }
  }
  final hasConcentratedCoverage =
      profile.taggedWorkCount >= recommendRarityMinPoolDocs &&
      maxTagDocCount * 2 >= profile.taggedWorkCount;
  final rarityFactors = hasConcentratedCoverage
      ? computeLocalTagRarityFactors(
          profile.tagWorkCounts,
          profile.taggedWorkCount,
        )
      : const <String, double>{};
  final generalityFactors = buildCanonicalTagGeneralityFactors(
    tagMaxPages: tagMaxPages,
    canonicalizeTag: profile.tagKey,
  );
  final hasUbiquitySignal =
      profile.taggedWorkCount >= recommendRarityMinPoolDocs;
  final positive = <_SuggestedTagEntry>[];
  final affinityByCanonical = <String, TagAffinity>{};

  for (final entry in profile.tagAffinities.values) {
    final cleanedCanonical = _cleanTagText(entry.canonicalTag);
    final key = cleanedCanonical.isNotEmpty
        ? profile.tagKey(cleanedCanonical)
        : profile.tagKey(_cleanTagText(entry.displayTag));
    if (key.isEmpty) {
      continue;
    }
    affinityByCanonical.putIfAbsent(key, () => entry);
    if (_isTagExcluded(profile, entry.canonicalTag, key) ||
        _isTagExcluded(profile, entry.displayTag, key)) {
      continue;
    }
    if (!entry.score.isFinite || entry.score <= 0.0) {
      continue;
    }
    if (_isWeakImportedPriorMaskingNetDislike(entry)) {
      continue;
    }
    final display = _cleanTagText(entry.displayTag);
    final label = display.isNotEmpty ? display : cleanedCanonical;
    if (label.isEmpty) {
      continue;
    }
    final rarityFactor = rarityFactors[key] ?? 1.0;
    final generalityFactor = generalityFactors[key] ?? 1.0;
    final seedScore = computeEffectiveTagWeight(
      entry.score,
      generalityFactor: math.min(generalityFactor, rarityFactor),
      rarityFactor: rarityFactor,
    );
    final docCount = profile.tagWorkCounts[key] ?? 0;
    final isUbiquitous =
        hasUbiquitySignal && docCount * 5 >= profile.taggedWorkCount * 4;
    positive.add(
      _SuggestedTagEntry(
        canonicalKey: key,
        displayTag: label,
        score: seedScore,
        orderedRank: orderedRankMap[key],
        isUbiquitous: isUbiquitous,
      ),
    );
  }

  positive.sort((a, b) {
    final byScore = b.score.compareTo(a.score);
    if (byScore != 0) {
      return byScore;
    }
    final byOrdered = _compareNullableRank(a.orderedRank, b.orderedRank);
    if (byOrdered != 0) {
      return byOrdered;
    }
    return a.canonicalKey.compareTo(b.canonicalKey);
  });

  final dedupedPositive = <_SuggestedTagEntry>[];
  final dedupeKeys = <String>{};
  for (final item in positive) {
    if (dedupeKeys.add(item.canonicalKey)) {
      dedupedPositive.add(item);
    }
  }

  final result = <String>[];
  final seenKeys = <String>{};
  final applyColdSeedCap = limit >= 3;
  final coldWindow = applyColdSeedCap ? 3 : 0;
  final deferredUbiquitous = <_SuggestedTagEntry>[];
  var ubiquitousInColdWindow = 0;
  var cursor = 0;

  // Fill the initial 3-slot cold-seed window while capping ubiquitous tags
  // (>=80% library coverage) to at most 1 slot when enough specific positive
  // tags exist.
  while (cursor < dedupedPositive.length && result.length < coldWindow) {
    final item = dedupedPositive[cursor++];
    if (item.isUbiquitous && ubiquitousInColdWindow >= 1) {
      deferredUbiquitous.add(item);
      continue;
    }
    if (seenKeys.add(item.canonicalKey)) {
      result.add(item.displayTag);
      if (item.isUbiquitous) {
        ubiquitousInColdWindow++;
      }
    }
  }

  // Merge any deferred ubiquitous positive tags back in score order for
  // remaining slots (or to backfill the cold window when fewer than 3 specific
  // positive tags exist), before falling back to profile.orderedTags.
  if (result.length < limit) {
    var defIdx = 0;
    while (result.length < limit &&
        (defIdx < deferredUbiquitous.length ||
            cursor < dedupedPositive.length)) {
      final _SuggestedTagEntry next;
      if (defIdx >= deferredUbiquitous.length) {
        next = dedupedPositive[cursor++];
      } else if (cursor >= dedupedPositive.length) {
        next = deferredUbiquitous[defIdx++];
      } else {
        final a = deferredUbiquitous[defIdx];
        final b = dedupedPositive[cursor];
        final cmp = _compareSuggestedTagEntries(a, b);
        if (cmp <= 0) {
          next = a;
          defIdx++;
        } else {
          next = b;
          cursor++;
        }
      }
      if (seenKeys.add(next.canonicalKey)) {
        result.add(next.displayTag);
      }
    }
  }

  if (result.length < limit) {
    for (final raw in profile.orderedTags) {
      if (result.length >= limit) {
        break;
      }
      final cleaned = _cleanTagText(raw);
      if (cleaned.isEmpty) {
        continue;
      }
      final key = profile.tagKey(cleaned);
      if (key.isEmpty ||
          seenKeys.contains(key) ||
          _isTagExcluded(profile, cleaned, key)) {
        continue;
      }
      final affinity = profile.tagAffinities[key] ?? affinityByCanonical[key];
      if (affinity != null &&
          (!affinity.score.isFinite ||
              affinity.score < 0.0 ||
              affinity.explicitContribution < 0.0)) {
        continue;
      }
      final effectiveAffinity = profile.affinityOf(cleaned);
      if (!effectiveAffinity.isFinite || effectiveAffinity < 0.0) {
        continue;
      }
      seenKeys.add(key);
      final display = _cleanTagText(affinity?.displayTag ?? '');
      result.add(display.isNotEmpty ? display : profile.tagLabel(cleaned));
    }
  }

  return List<String>.unmodifiable(result);
}

/// Merges, filters, scores, and gently diversifies new-work discovery results
/// fetched from explicit WNACG tag pages.
///
/// Guarantees:
/// - Pure local computation with no IO or network calls.
/// - Only normalized real keys in [byTag] count as known tags for a comic;
///   never infers tags from titles/covers or assigns negative scores for
///   unobserved tags.
/// - Hard-excludes invalid IDs (`<= 0`), [excludedIds], [seenIds], works
///   already recorded in `profile.resolvedWorkSources`, active directly disliked
///   IDs (even without tags), and any comic under an excluded tag key in [byTag].
/// - Deduplicates repeated IDs and repeated tag variants deterministically,
///   independent of [byTag] key iteration order.
/// - Preserves sign tiers (`positive > neutral > negative`) and strong
///   multi-tag matches while applying bounded-cost gentle cross-tag mixing.
/// - [priorPicks] seeds bounded route exposure from a previous page/reveal
///   without changing scores; each non-ubiquitous positive matched tag consumes
///   exposure, while ubiquitous metadata labels do not create quotas.
List<DiscoveryPick> mixDiscovery({
  required TagPreferenceProfile profile,
  required Map<String, List<ComicSimple>> byTag,
  required Set<int> excludedIds,
  Set<int> seenIds = const <int>{},
  int limit = 30,
  int? maxPerTag,
  bool applyTagRarity = false,
  Map<String, int>? tagMaxPages,
  List<DiscoveryPick> priorPicks = const <DiscoveryPick>[],
}) {
  if (limit <= 0 || byTag.isEmpty) {
    return const <DiscoveryPick>[];
  }

  final orderedRankMap = _buildOrderedRankMap(profile);
  final tagMetas = <String, _TagMeta>{};
  final excludedByTagIds = <int>{};
  final accumulators = <int, _ComicAccumulator>{};

  for (final entry in byTag.entries) {
    final cleanedTag = _cleanTagText(entry.key);
    if (cleanedTag.isEmpty) {
      continue;
    }
    final canonical = profile.tagKey(cleanedTag);
    if (canonical.isEmpty) {
      continue;
    }

    final comics = entry.value;
    if (_isTagExcluded(profile, cleanedTag, canonical)) {
      for (final comic in comics) {
        if (comic.id > 0) {
          excludedByTagIds.add(comic.id);
        }
      }
      continue;
    }

    final orderedRank = orderedRankMap[canonical];
    final profileAffinity = profile.tagAffinities[canonical];
    final profileDisplay = _cleanTagText(profileAffinity?.displayTag ?? '');

    var meta = tagMetas[canonical];
    if (meta == null) {
      final weight = _resolveTagWeight(
        profile: profile,
        cleanedRaw: cleanedTag,
        canonicalKey: canonical,
        orderedRank: orderedRank,
      );
      meta = _TagMeta(
        canonicalKey: canonical,
        displayTag: profileDisplay.isNotEmpty ? profileDisplay : cleanedTag,
        hasProfileDisplay: profileDisplay.isNotEmpty,
        weight: weight,
        orderedRank: orderedRank,
      );
      tagMetas[canonical] = meta;
    } else if (!meta.hasProfileDisplay &&
        cleanedTag.compareTo(meta.displayTag) < 0) {
      meta.displayTag = cleanedTag;
    }

    for (var pos = 0; pos < comics.length; pos++) {
      final comic = comics[pos];
      final id = comic.id;
      if (id <= 0 ||
          excludedIds.contains(id) ||
          seenIds.contains(id) ||
          profile.dislikedWorkIds.contains(id) ||
          profile.resolvedWorkSources.containsKey(id)) {
        continue;
      }

      final acc = accumulators[id];
      if (acc == null) {
        accumulators[id] = _ComicAccumulator(
          id: id,
          comic: comic,
          bestComicMeta: meta,
          bestComicPos: pos,
          bestWithinTagIndex: pos,
          firstCanonicalTag: canonical,
        );
      } else {
        acc.matchedCanonicalTags.add(canonical);
        if (pos < acc.bestWithinTagIndex) {
          acc.bestWithinTagIndex = pos;
        }
        if (_shouldReplaceComic(
          current: acc.comic,
          currentMeta: acc.bestComicMeta,
          currentPos: acc.bestComicPos,
          candidate: comic,
          candidateMeta: meta,
          candidatePos: pos,
        )) {
          acc.comic = comic;
          acc.bestComicMeta = meta;
          acc.bestComicPos = pos;
        }
      }
    }
  }

  if (accumulators.isEmpty) {
    return const <DiscoveryPick>[];
  }

  final sortedTags = tagMetas.values.toList(growable: false)
    ..sort(_compareTagMeta);
  for (var i = 0; i < sortedTags.length; i++) {
    sortedTags[i].tagRank = i;
  }

  final positiveItems = <_ScoredCandidate>[];
  final neutralItems = <_ScoredCandidate>[];
  final negativeItems = <_ScoredCandidate>[];

  final survivingAccumulators = <_ComicAccumulator>[
    for (final acc in accumulators.values)
      if (!excludedByTagIds.contains(acc.id) &&
          acc.matchedCanonicalTags.isNotEmpty)
        acc,
  ];
  if (survivingAccumulators.isEmpty) {
    return const <DiscoveryPick>[];
  }

  Map<String, double> rarityFactors = const <String, double>{};
  final generalityFactors = buildCanonicalTagGeneralityFactors(
    tagMaxPages: tagMaxPages,
    canonicalizeTag: (raw) {
      final cleaned = _cleanTagText(raw);
      return cleaned.isEmpty ? '' : profile.tagKey(cleaned);
    },
  );

  Map<String, double>? effectiveWeights;
  if (applyTagRarity || generalityFactors.isNotEmpty) {
    if (applyTagRarity) {
      final docCounts = <String, int>{};
      for (final acc in survivingAccumulators) {
        for (final key in acc.matchedCanonicalTags) {
          docCounts[key] = (docCounts[key] ?? 0) + 1;
        }
      }
      rarityFactors = computeLocalTagRarityFactors(
        docCounts,
        survivingAccumulators.length,
      );
    }
    effectiveWeights = <String, double>{
      for (final meta in sortedTags)
        meta.canonicalKey: computeEffectiveTagWeight(
          meta.weight,
          generalityFactor: generalityFactors[meta.canonicalKey] ?? 1.0,
          rarityFactor: rarityFactors[meta.canonicalKey] ?? 1.0,
        ),
    };
    int compareEffective(_TagMeta a, _TagMeta b) {
      final byWeight = effectiveWeights![b.canonicalKey]!.compareTo(
        effectiveWeights[a.canonicalKey]!,
      );
      if (byWeight != 0) {
        return byWeight;
      }
      final byOrdered = _compareNullableRank(a.orderedRank, b.orderedRank);
      if (byOrdered != 0) {
        return byOrdered;
      }
      return a.canonicalKey.compareTo(b.canonicalKey);
    }

    sortedTags.sort(compareEffective);
    for (var i = 0; i < sortedTags.length; i++) {
      sortedTags[i].tagRank = i;
    }
  }

  int compareCandidateMeta(_TagMeta a, _TagMeta b) {
    if (effectiveWeights != null) {
      final byWeight = effectiveWeights[b.canonicalKey]!.compareTo(
        effectiveWeights[a.canonicalKey]!,
      );
      if (byWeight != 0) {
        return byWeight;
      }
      final byOrdered = _compareNullableRank(a.orderedRank, b.orderedRank);
      if (byOrdered != 0) {
        return byOrdered;
      }
      return a.canonicalKey.compareTo(b.canonicalKey);
    }
    return _compareTagMeta(a, b);
  }

  for (final acc in survivingAccumulators) {
    final matchedMetas = <_TagMeta>[
      for (final key in acc.matchedCanonicalTags) tagMetas[key]!,
    ]..sort(compareCandidateMeta);

    int? bestOrderedRank;
    final tagWeights = <({String canonicalTag, double rawWeight})>[];

    for (final meta in matchedMetas) {
      tagWeights.add((canonicalTag: meta.canonicalKey, rawWeight: meta.weight));
      final ord = meta.orderedRank;
      if (ord != null && (bestOrderedRank == null || ord < bestOrderedRank)) {
        bestOrderedRank = ord;
      }
    }

    final scored = scoreCandidateTagWeights(
      tagWeights,
      generalityFactors: generalityFactors,
      rarityFactors: rarityFactors,
    );
    final positiveCount = scored.positiveMatchCount;
    final negativeCount = scored.negativeMatchCount;
    final finalScore = scored.score;

    final isMultiMatch = finalScore > 0.0
        ? positiveCount >= 2
        : (finalScore == 0.0 && matchedMetas.length >= 2 && negativeCount == 0);

    final candidate = _ScoredCandidate(
      pick: DiscoveryPick(
        comic: acc.comic,
        matchedTags: <String>[for (final meta in matchedMetas) meta.displayTag],
        score: finalScore,
      ),
      primaryTag: matchedMetas.first.canonicalKey,
      secondaryTag: matchedMetas.length >= 2
          ? matchedMetas[1].canonicalKey
          : null,
      isMultiMatch: isMultiMatch,
      positiveSupportCount: positiveCount,
      negativeSupportCount: negativeCount,
      bestOrderedRank: bestOrderedRank,
      bestTagRank: matchedMetas.first.tagRank,
      bestWithinTagIndex: acc.bestWithinTagIndex,
    );

    if (finalScore > 0.0) {
      positiveItems.add(candidate);
    } else if (finalScore == 0.0) {
      neutralItems.add(candidate);
    } else {
      negativeItems.add(candidate);
    }
  }

  final allCandidates = <_ScoredCandidate>[
    ...positiveItems,
    ...neutralItems,
    ...negativeItems,
  ];
  final exposurePlan = TagExposurePlan(
    profile,
    allCandidates.map((candidate) => candidate.pick.matchedTags),
  );
  for (final candidate in allCandidates) {
    candidate.diversityTags = exposurePlan.tags(candidate.pick.matchedTags);
  }
  final priorTagExposure = <String, int>{};
  for (final pick in priorPicks) {
    if (pick.score > 0) {
      recordTagExposure(exposurePlan.tags(pick.matchedTags), priorTagExposure);
    }
  }

  final output = <DiscoveryPick>[];

  if (positiveItems.isNotEmpty && output.length < limit) {
    output.addAll(
      _mixTier(
        positiveItems,
        limit - output.length,
        isPositiveTier: true,
        maxPerTag: maxPerTag,
        priorTagExposure: priorTagExposure,
      ),
    );
  }
  if (neutralItems.isNotEmpty && output.length < limit) {
    output.addAll(
      _mixTier(
        neutralItems,
        limit - output.length,
        isPositiveTier: false,
        maxPerTag: maxPerTag,
        priorTagExposure: priorTagExposure,
      ),
    );
  }
  if (negativeItems.isNotEmpty && output.length < limit) {
    negativeItems.sort(_compareBaseCandidate);
    final remaining = limit - output.length;
    final take = math.min(remaining, negativeItems.length);
    for (var i = 0; i < take; i++) {
      output.add(negativeItems[i].pick);
    }
  }

  return List<DiscoveryPick>.unmodifiable(output);
}

List<DiscoveryPick> _mixTier(
  List<_ScoredCandidate> items,
  int maxTake, {
  required bool isPositiveTier,
  int? maxPerTag,
  Map<String, int> priorTagExposure = const <String, int>{},
}) {
  if (items.isEmpty || maxTake <= 0) {
    return const <DiscoveryPick>[];
  }

  items.sort(_compareBaseCandidate);

  final multiBuckets = <String, _MixBucket>{};
  _MixBucket? multiOverflow;
  final singleBuckets = <String, _MixBucket>{};
  _MixBucket? singleOverflow;

  for (final candidate in items) {
    if (candidate.isMultiMatch) {
      final pairKey = candidate.secondaryTag == null
          ? 'm:${candidate.primaryTag}'
          : 'm:${candidate.primaryTag}\x00${candidate.secondaryTag}';
      final existing = multiBuckets[pairKey];
      if (existing != null) {
        existing.items.add(candidate);
      } else if (multiBuckets.length < _maxPrimaryMultiBuckets) {
        multiBuckets[pairKey] = _MixBucket(
          key: pairKey,
          isMulti: true,
          items: <_ScoredCandidate>[candidate],
        );
      } else {
        multiOverflow ??= _MixBucket(
          key: '\x00multi_overflow',
          isMulti: true,
          items: <_ScoredCandidate>[],
        );
        multiOverflow.items.add(candidate);
      }
    } else {
      final singleKey = 's:${candidate.primaryTag}';
      final existing = singleBuckets[singleKey];
      if (existing != null) {
        existing.items.add(candidate);
      } else if (singleBuckets.length < _maxPrimarySingleBuckets) {
        singleBuckets[singleKey] = _MixBucket(
          key: singleKey,
          isMulti: false,
          items: <_ScoredCandidate>[candidate],
        );
      } else {
        singleOverflow ??= _MixBucket(
          key: '\x00single_overflow',
          isMulti: false,
          items: <_ScoredCandidate>[],
        );
        singleOverflow.items.add(candidate);
      }
    }
  }

  final buckets = <_MixBucket>[
    ...multiBuckets.values,
    ?multiOverflow,
    ...singleBuckets.values,
    ?singleOverflow,
  ];

  final picked = <DiscoveryPick>[];
  final tagExposure = <String, int>{...priorTagExposure};
  final effectiveCap = (maxPerTag != null && maxPerTag > 0) ? maxPerTag : null;
  String? lastSingleBucketKey;
  var consecutiveSingleStreak = 0;

  for (var step = 0; step < maxTake; step++) {
    var bestExposureRound = 0x3fffffff;
    for (final bucket in buckets) {
      if (!bucket.hasNext) continue;
      final round = tagExposureRound(
        bucket.head.diversityTags,
        tagExposure,
        effectiveCap,
      );
      if (round < bestExposureRound) bestExposureRound = round;
    }

    var hasAlternativeBucket = false;
    if (lastSingleBucketKey != null &&
        consecutiveSingleStreak >= _maxConsecutiveSingleTag) {
      for (final bucket in buckets) {
        if (bucket.hasNext && bucket.key != lastSingleBucketKey) {
          final round = tagExposureRound(
            bucket.head.diversityTags,
            tagExposure,
            effectiveCap,
          );
          if (round != bestExposureRound) continue;
          hasAlternativeBucket = true;
          break;
        }
      }
    }

    _MixBucket? bestBucket;
    var bestEffective = double.negativeInfinity;
    var bestStreak = 0;

    for (final bucket in buckets) {
      if (!bucket.hasNext) {
        continue;
      }
      final head = bucket.head;
      final round = tagExposureRound(
        head.diversityTags,
        tagExposure,
        effectiveCap,
      );
      if (round != bestExposureRound) continue;
      if (hasAlternativeBucket &&
          !bucket.isMulti &&
          bucket.key == lastSingleBucketKey) {
        continue;
      }

      final streak = bucket.isMulti
          ? 0
          : (bucket.key == lastSingleBucketKey ? consecutiveSingleStreak : 0);

      final double effective;
      if (isPositiveTier) {
        if (bucket.isMulti) {
          final factor = math.max(
            _multiExposureFloor,
            1.0 / (1.0 + _multiExposureDecay * bucket.pickedCount),
          );
          effective = quantizeRecommendScore(head.pick.score * factor);
        } else {
          final exposureFactor =
              1.0 / (1.0 + _singleExposureDecay * bucket.pickedCount);
          final streakFactor = streak >= 2 ? 0.5 : (streak == 1 ? 0.8 : 1.0);
          effective = quantizeRecommendScore(
            head.pick.score * exposureFactor * streakFactor,
          );
        }
      } else {
        effective = 0.0;
      }

      if (bestBucket == null ||
          _isBetterBucketChoice(
            candidateBucket: bucket,
            candidateEffective: effective,
            candidateStreak: streak,
            bestBucket: bestBucket,
            bestEffective: bestEffective,
            bestStreak: bestStreak,
            isPositiveTier: isPositiveTier,
          )) {
        bestBucket = bucket;
        bestEffective = effective;
        bestStreak = streak;
      }
    }

    if (bestBucket == null) {
      break;
    }

    final chosen = bestBucket.head;
    picked.add(chosen.pick);
    recordTagExposure(chosen.diversityTags, tagExposure);
    bestBucket.cursor++;
    bestBucket.pickedCount++;

    if (bestBucket.isMulti) {
      lastSingleBucketKey = null;
      consecutiveSingleStreak = 0;
    } else if (lastSingleBucketKey == bestBucket.key) {
      consecutiveSingleStreak++;
    } else {
      lastSingleBucketKey = bestBucket.key;
      consecutiveSingleStreak = 1;
    }
  }

  return picked;
}

bool _isBetterBucketChoice({
  required _MixBucket candidateBucket,
  required double candidateEffective,
  required int candidateStreak,
  required _MixBucket bestBucket,
  required double bestEffective,
  required int bestStreak,
  required bool isPositiveTier,
}) {
  if (isPositiveTier) {
    final byEffective = candidateEffective.compareTo(bestEffective);
    if (byEffective != 0) {
      return byEffective > 0;
    }
  } else {
    if (candidateBucket.isMulti != bestBucket.isMulti) {
      return candidateBucket.isMulti;
    }
  }
  final byPicked = candidateBucket.pickedCount.compareTo(
    bestBucket.pickedCount,
  );
  if (byPicked != 0) {
    return byPicked < 0;
  }
  final byStreak = candidateStreak.compareTo(bestStreak);
  if (byStreak != 0) {
    return byStreak < 0;
  }
  return _compareBaseCandidate(candidateBucket.head, bestBucket.head) < 0;
}

String _cleanTagText(String raw) {
  final stripped = raw.replaceAll(_controlCharsPattern, ' ').trim();
  if (stripped.isEmpty) {
    return '';
  }
  return stripped.replaceAll(_collapseWhitespacePattern, ' ');
}

/// True when a tag is net-downvoted by explicit feedback and its positive score
/// relies on imported priority support while stronger genuine channels
/// (explicit, folder, implicit reading) do not outweigh the dislike.
bool _isWeakImportedPriorMaskingNetDislike(TagAffinity entry) {
  if (entry.explicitContribution >= 0.0 || entry.importedContribution <= 0.0) {
    return false;
  }
  final genuineContribution =
      entry.explicitContribution +
      entry.folderContribution +
      entry.implicitContribution;
  return genuineContribution <= 0.0;
}

bool _isTagExcluded(
  TagPreferenceProfile profile,
  String rawOrCleaned,
  String canonicalKey,
) {
  return profile.isExcluded(rawOrCleaned) ||
      profile.isExcluded(canonicalKey) ||
      profile.excludedTags.contains(canonicalKey);
}

Map<String, int> _buildOrderedRankMap(TagPreferenceProfile profile) {
  final ranks = <String, int>{};
  for (var i = 0; i < profile.orderedTags.length; i++) {
    final cleaned = _cleanTagText(profile.orderedTags[i]);
    if (cleaned.isEmpty) {
      continue;
    }
    final canonical = profile.tagKey(cleaned);
    if (canonical.isEmpty || _isTagExcluded(profile, cleaned, canonical)) {
      continue;
    }
    ranks.putIfAbsent(canonical, () => i);
  }
  return ranks;
}

double _tagAffinity(
  TagPreferenceProfile profile,
  String cleanedRaw,
  String canonicalKey,
) {
  final direct = profile.tagAffinities[canonicalKey];
  if (direct != null) {
    return direct.score.isFinite ? direct.score : 0.0;
  }
  final byRaw = profile.affinityOf(cleanedRaw);
  if (byRaw.isFinite && byRaw != 0.0) {
    return byRaw;
  }
  final byCanonical = profile.affinityOf(canonicalKey);
  return byCanonical.isFinite ? byCanonical : 0.0;
}

double _resolveTagWeight({
  required TagPreferenceProfile profile,
  required String cleanedRaw,
  required String canonicalKey,
  required int? orderedRank,
}) {
  final affinity = _tagAffinity(profile, cleanedRaw, canonicalKey);
  if (affinity != 0.0) {
    return quantizeRecommendScore(affinity);
  }
  final direct = profile.tagAffinities[canonicalKey];
  return computeOrderedTagFallbackWeight(
    orderedRank,
    isExcluded: _isTagExcluded(profile, cleanedRaw, canonicalKey),
    explicitContribution: direct?.explicitContribution ?? 0.0,
  );
}

int _compareNullableRank(int? a, int? b) {
  if (a != null && b != null) {
    return a.compareTo(b);
  }
  if (a != null) {
    return -1;
  }
  if (b != null) {
    return 1;
  }
  return 0;
}

int _compareTagMeta(_TagMeta a, _TagMeta b) {
  final byWeight = b.weight.compareTo(a.weight);
  if (byWeight != 0) {
    return byWeight;
  }
  final byOrdered = _compareNullableRank(a.orderedRank, b.orderedRank);
  if (byOrdered != 0) {
    return byOrdered;
  }
  return a.canonicalKey.compareTo(b.canonicalKey);
}

bool _shouldReplaceComic({
  required ComicSimple current,
  required _TagMeta currentMeta,
  required int currentPos,
  required ComicSimple candidate,
  required _TagMeta candidateMeta,
  required int candidatePos,
}) {
  final curHasTitle = current.title.trim().isNotEmpty;
  final candHasTitle = candidate.title.trim().isNotEmpty;
  if (curHasTitle != candHasTitle) {
    return candHasTitle;
  }
  final curHasCover = current.cover.trim().isNotEmpty;
  final candHasCover = candidate.cover.trim().isNotEmpty;
  if (curHasCover != candHasCover) {
    return candHasCover;
  }
  final byMeta = _compareTagMeta(candidateMeta, currentMeta);
  if (byMeta != 0) {
    return byMeta < 0;
  }
  if (candidatePos != currentPos) {
    return candidatePos < currentPos;
  }
  final byTitle = candidate.title.compareTo(current.title);
  if (byTitle != 0) {
    return byTitle < 0;
  }
  final byCover = candidate.cover.compareTo(current.cover);
  if (byCover != 0) {
    return byCover < 0;
  }
  return candidate.favouriteId < current.favouriteId;
}

int _compareBaseCandidate(_ScoredCandidate a, _ScoredCandidate b) {
  final byScore = b.pick.score.compareTo(a.pick.score);
  if (byScore != 0) {
    return byScore;
  }
  final byPositive = b.positiveSupportCount.compareTo(a.positiveSupportCount);
  if (byPositive != 0) {
    return byPositive;
  }
  final byNegative = a.negativeSupportCount.compareTo(b.negativeSupportCount);
  if (byNegative != 0) {
    return byNegative;
  }
  final byMatchCount = b.pick.matchedTags.length.compareTo(
    a.pick.matchedTags.length,
  );
  if (byMatchCount != 0) {
    return byMatchCount;
  }
  final byOrdered = _compareNullableRank(a.bestOrderedRank, b.bestOrderedRank);
  if (byOrdered != 0) {
    return byOrdered;
  }
  final byTagRank = a.bestTagRank.compareTo(b.bestTagRank);
  if (byTagRank != 0) {
    return byTagRank;
  }
  final byPos = a.bestWithinTagIndex.compareTo(b.bestWithinTagIndex);
  if (byPos != 0) {
    return byPos;
  }
  return a.pick.comic.id.compareTo(b.pick.comic.id);
}

int _compareSuggestedTagEntries(_SuggestedTagEntry a, _SuggestedTagEntry b) {
  final byScore = b.score.compareTo(a.score);
  if (byScore != 0) {
    return byScore;
  }
  final byOrdered = _compareNullableRank(a.orderedRank, b.orderedRank);
  if (byOrdered != 0) {
    return byOrdered;
  }
  return a.canonicalKey.compareTo(b.canonicalKey);
}

class _SuggestedTagEntry {
  final String canonicalKey;
  final String displayTag;
  final double score;
  final int? orderedRank;
  final bool isUbiquitous;

  const _SuggestedTagEntry({
    required this.canonicalKey,
    required this.displayTag,
    required this.score,
    required this.orderedRank,
    this.isUbiquitous = false,
  });
}

class _TagMeta {
  final String canonicalKey;
  String displayTag;
  final bool hasProfileDisplay;
  final double weight;
  final int? orderedRank;
  int tagRank = 0;

  _TagMeta({
    required this.canonicalKey,
    required this.displayTag,
    required this.hasProfileDisplay,
    required this.weight,
    required this.orderedRank,
  });
}

class _ComicAccumulator {
  final int id;
  ComicSimple comic;
  _TagMeta bestComicMeta;
  int bestComicPos;
  int bestWithinTagIndex;
  final Set<String> matchedCanonicalTags;

  _ComicAccumulator({
    required this.id,
    required this.comic,
    required this.bestComicMeta,
    required this.bestComicPos,
    required this.bestWithinTagIndex,
    required String firstCanonicalTag,
  }) : matchedCanonicalTags = <String>{firstCanonicalTag};
}

class _ScoredCandidate {
  final DiscoveryPick pick;
  final String primaryTag;
  final String? secondaryTag;
  final bool isMultiMatch;
  final int positiveSupportCount;
  final int negativeSupportCount;
  final int? bestOrderedRank;
  final int bestTagRank;
  final int bestWithinTagIndex;
  List<String> diversityTags = const <String>[];

  _ScoredCandidate({
    required this.pick,
    required this.primaryTag,
    required this.secondaryTag,
    required this.isMultiMatch,
    required this.positiveSupportCount,
    required this.negativeSupportCount,
    required this.bestOrderedRank,
    required this.bestTagRank,
    required this.bestWithinTagIndex,
  });
}

class _MixBucket {
  final String key;
  final bool isMulti;
  final List<_ScoredCandidate> items;
  int cursor = 0;
  int pickedCount = 0;

  _MixBucket({required this.key, required this.isMulti, required this.items});

  bool get hasNext => cursor < items.length;

  _ScoredCandidate get head => items[cursor];
}
