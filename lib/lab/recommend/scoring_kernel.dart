// Shared pure-Dart candidate scoring kernel for wnacg Lab recommendation stages.
//
// Used uniformly by:
// - TagRecommendationEngine.rankCandidates
// - Stage-1 mixDiscovery
// - Stage-2 _rerankWithEngine (via TagRecommendationEngine.rankCandidates)
//
// Strictly local computation: zero IO, zero network access, deterministic
// quantization via quantizeRecommendScore.

import 'dart:math' as math;

import 'recommend_helpers.dart';

/// Multi-match bonus rate applied when a candidate matches >= 2 positive tags
/// and has a positive effective score sum.
const double recommendMultiMatchBonusRate = 0.15;

/// Lower bound for local candidate-pool tag rarity (IDF-like) multipliers.
/// Aligned with [recommendGeneralityFactorFloor] so positive effective tag
/// weights never drop below the single configured generality floor.
const double recommendRarityFactorFloor = recommendGeneralityFactorFloor;

/// Minimum surviving candidate count before local pool rarity dampening applies.
const int recommendRarityMinPoolDocs = 4;

/// Log-compression slope for observed tag `maxPage` generality dampening.
const double recommendGeneralityLogAlpha = 0.10;

/// Lower bound for observed tag `maxPage` generality multipliers.
const double recommendGeneralityFactorFloor = 0.55;

/// Base fallback weight for non-disliked, non-excluded `profile.orderedTags`
/// entries when no non-zero affinity score exists. Strictly below 1 opened read
/// (`0.003`).
const double recommendOrderedTagFallbackBase = 0.002;

/// Rank decay factor for ordered-tag fallback weights.
const double recommendOrderedTagFallbackDecay = 0.25;

/// Computes the deterministic quantized fallback weight for an entry in
/// `profile.orderedTags` at 0-based [orderedRank].
///
/// Returns `0.0` when [orderedRank] is null or negative, when [isExcluded] is
/// `true`, or when [explicitContribution] `< 0.0`.
double computeOrderedTagFallbackWeight(
  int? orderedRank, {
  bool isExcluded = false,
  double explicitContribution = 0.0,
}) {
  if (orderedRank == null ||
      orderedRank < 0 ||
      isExcluded ||
      explicitContribution < 0.0) {
    return 0.0;
  }
  return quantizeRecommendScore(
    recommendOrderedTagFallbackBase /
        (1.0 + recommendOrderedTagFallbackDecay * orderedRank),
  );
}

/// Computes deterministic local rarity (IDF-like) multipliers in `[0.55, 1.0]`
/// from surviving candidate-pool document frequencies.
///
/// This measures local pool concentration rather than global site popularity.
/// Returns uniform `1.0` factors when [totalDocs] `< 4` or fewer than 2 tags
/// are present. Balanced tags receive equal factors (`1.0`).
Map<String, double> computeLocalTagRarityFactors(
  Map<String, int> tagDocCounts,
  int totalDocs,
) {
  if (tagDocCounts.isEmpty) {
    return const <String, double>{};
  }
  if (totalDocs < recommendRarityMinPoolDocs || tagDocCounts.length < 2) {
    return <String, double>{for (final key in tagDocCounts.keys) key: 1.0};
  }
  final rawIdf = <String, double>{};
  var maxIdf = 0.0;
  for (final entry in tagDocCounts.entries) {
    final df = entry.value < 0 ? 0 : entry.value;
    final idf = math.log((totalDocs + 1.0) / (df + 1.0)) + 1.0;
    rawIdf[entry.key] = idf;
    if (idf > maxIdf) {
      maxIdf = idf;
    }
  }
  if (!maxIdf.isFinite || maxIdf <= 0.0) {
    return <String, double>{for (final key in tagDocCounts.keys) key: 1.0};
  }
  return <String, double>{
    for (final entry in rawIdf.entries)
      entry.key: quantizeRecommendScore(
        (entry.value / maxIdf)
            .clamp(recommendRarityFactorFloor, 1.0)
            .toDouble(),
      ),
  };
}

/// Computes a bounded, log-compressed generality dampener in `[0.55, 1.0]`
/// from an observed tag [maxPage].
///
/// Treats [maxPage] strictly as a noisy soft signal (never an exact count or
/// hard filter): missing or `<= 1` values return neutral `1.0`, and very large
/// page counts saturate at `0.55`.
double computeTagGeneralityFactor(int? maxPage) {
  if (maxPage == null || maxPage <= 1) {
    return 1.0;
  }
  final factor = 1.0 / (1.0 + recommendGeneralityLogAlpha * math.log(maxPage));
  return quantizeRecommendScore(
    factor.clamp(recommendGeneralityFactorFloor, 1.0).toDouble(),
  );
}

/// Computes bounded generality dampeners in `[0.55, 1.0]` for observed tag
/// `maxPage` counts. Positive tags only; neutral/negative tags are unaffected.
Map<String, double> computeTagGeneralityFactors(Map<String, int> tagMaxPages) {
  if (tagMaxPages.isEmpty) {
    return const <String, double>{};
  }
  return <String, double>{
    for (final entry in tagMaxPages.entries)
      entry.key: computeTagGeneralityFactor(entry.value),
  };
}

/// Canonicalizes [tagMaxPages] keys via [canonicalizeTag], taking the maximum
/// observed `maxPage > 1` per canonical key, and returns generality dampeners
/// in `[0.55, 1.0]`.
Map<String, double> buildCanonicalTagGeneralityFactors({
  required Map<String, int>? tagMaxPages,
  required String Function(String rawTag) canonicalizeTag,
}) {
  if (tagMaxPages == null || tagMaxPages.isEmpty) {
    return const <String, double>{};
  }
  final canonicalMaxPages = <String, int>{};
  for (final entry in tagMaxPages.entries) {
    if (entry.value <= 1) {
      continue;
    }
    final canonical = canonicalizeTag(entry.key);
    if (canonical.isEmpty) {
      continue;
    }
    final prev = canonicalMaxPages[canonical] ?? 0;
    if (entry.value > prev) {
      canonicalMaxPages[canonical] = entry.value;
    }
  }
  if (canonicalMaxPages.isEmpty) {
    return const <String, double>{};
  }
  return computeTagGeneralityFactors(canonicalMaxPages);
}

/// Computes the effective quantized weight for a single tag.
///
/// Positive weights use a single bounded dampener in
/// `[recommendGeneralityFactorFloor, 1.0]`: when passive `tagMaxPages`
/// generality dampening is present (`generalityFactor < 1.0`), it applies
/// cleanly without stacking multiplicative local pool rarity on top; otherwise
/// [rarityFactor] applies alone. Neutral and negative weights are returned
/// untouched so negative tag penalties are never weakened.
double computeEffectiveTagWeight(
  double rawWeight, {
  double generalityFactor = 1.0,
  double rarityFactor = 1.0,
}) {
  if (!rawWeight.isFinite || rawWeight == 0.0) {
    return 0.0;
  }
  if (rawWeight < 0.0) {
    return quantizeRecommendScore(rawWeight);
  }
  final effectiveGenerality = generalityFactor.isFinite
      ? generalityFactor.clamp(recommendGeneralityFactorFloor, 1.0).toDouble()
      : 1.0;
  final effectiveRarity = rarityFactor.isFinite
      ? rarityFactor.clamp(recommendGeneralityFactorFloor, 1.0).toDouble()
      : 1.0;
  final dampener = effectiveGenerality < 1.0
      ? effectiveGenerality
      : effectiveRarity;
  if (dampener == 1.0) {
    return quantizeRecommendScore(rawWeight);
  }
  return quantizeRecommendScore(rawWeight * dampener);
}

/// Deterministic output of [scoreCandidateTagWeights].
class CandidateScoreResult {
  final double score;
  final double effectiveSum;
  final int positiveMatchCount;
  final int negativeMatchCount;
  final bool multiMatchBonusApplied;

  const CandidateScoreResult({
    required this.score,
    required this.effectiveSum,
    required this.positiveMatchCount,
    required this.negativeMatchCount,
    required this.multiMatchBonusApplied,
  });
}

/// Shared pure-Dart candidate scoring kernel.
///
/// Applies [generalityFactors] and [rarityFactors] to positive tag weights
/// only, sums effective weights across the candidate's unique canonical tags,
/// adds the bounded 15% multi-match bonus when [positiveMatchCount] >= 2 and
/// the effective sum is positive, and quantizes via [quantizeRecommendScore].
CandidateScoreResult scoreCandidateTagWeights(
  Iterable<({String canonicalTag, double rawWeight})> tagWeights, {
  Map<String, double> generalityFactors = const <String, double>{},
  Map<String, double> rarityFactors = const <String, double>{},
}) {
  var scoreSum = 0.0;
  var positiveCount = 0;
  var negativeCount = 0;

  for (final item in tagWeights) {
    final raw = item.rawWeight;
    if (!raw.isFinite || raw == 0.0) {
      continue;
    }
    final effective = computeEffectiveTagWeight(
      raw,
      generalityFactor: generalityFactors[item.canonicalTag] ?? 1.0,
      rarityFactor: rarityFactors[item.canonicalTag] ?? 1.0,
    );
    scoreSum += effective;
    if (raw > 0.0) {
      positiveCount++;
    } else if (raw < 0.0) {
      negativeCount++;
    }
  }

  var totalScore = scoreSum;
  var bonusApplied = false;
  if (positiveCount >= 2 && scoreSum > 0.0) {
    final bonusMultiplier =
        recommendMultiMatchBonusRate * (1.0 - (1.0 / positiveCount));
    totalScore = scoreSum * (1.0 + bonusMultiplier);
    bonusApplied = true;
  }

  return CandidateScoreResult(
    score: quantizeRecommendScore(totalScore),
    effectiveSum: quantizeRecommendScore(scoreSum),
    positiveMatchCount: positiveCount,
    negativeMatchCount: negativeCount,
    multiMatchBonusApplied: bonusApplied,
  );
}
