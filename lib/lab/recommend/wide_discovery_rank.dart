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
// - Stage 2 greedily re-orders the positive tier using label/tag-set exposure
//   dampening derived from already selected picks. Only the base score is
//   multiplied by a factor in (0, 1]; affinities are never added a second time.
// - Work is O(E + N log N + K * N * tags) with K <= limit (18 by default), not
//   a full N^2 all-pairs pass, and no per-item profile copies are made.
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

import 'package:wnacg/basic/entities.dart';

import 'discovery_mixer.dart';
import 'tag_engine.dart';

/// Hard upper bound on distinct unseen candidates passed to [mixDiscovery].
const int _maxWideCandidates = 360;
const double _scoreScale = 1000000000.0;
const double _labelExposureDecay = 0.5;
const double _redundancyDecay = 0.5;
// Exact normalized title only: do not infer a series or author from title text.
const double _titleExposureDecay = 0.75;
const int _deepVisibilityWindow = 6;
const int _secondDeepVisibilityWindow = 12;
const int _olderDeepMinMonths = 24;
const double _olderDeepRelevanceFloorRatio = 0.5;
const int _explorationStride = 5;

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
/// [maxPerTag] enforces an explicit per-primary-tag exposure ceiling in the
/// positive tier while alternative non-capped positive candidates remain. When
/// omitted, [defaultWideMaxPerTag] is used.
List<DiscoveryPick> rankWidePicks({
  required TagPreferenceProfile profile,
  required Map<String, List<ComicSimple>> byTag,
  required Set<int> excludedIds,
  required Set<int> seenIds,
  required Set<int> deeperIds,
  Set<int> priorSeenIds = const <int>{},
  Set<int> explicitlySelectedIds = const <int>{},
  int limit = 18,
  int? maxPerTag,
  bool applyTagRarity = true,
  Map<String, int>? tagMaxPages,
}) {
  if (limit <= 0 || byTag.isEmpty) {
    return const <DiscoveryPick>[];
  }

  final effectiveExcluded = explicitlySelectedIds.isEmpty
      ? excludedIds
      : <int>{
          for (final id in excludedIds)
            if (!explicitlySelectedIds.contains(id)) id,
        };
  final effectiveSeen = explicitlySelectedIds.isEmpty
      ? seenIds
      : <int>{
          for (final id in seenIds)
            if (!explicitlySelectedIds.contains(id)) id,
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

  final positives = <_WideCandidate>[];
  final seenPositives = <_WideCandidate>[];
  final neutrals = <_WideCandidate>[];
  final negatives = <_WideCandidate>[];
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
    final isPriorSeen =
        priorSeenIds.contains(pick.comic.id) &&
        !explicitlySelectedIds.contains(pick.comic.id);
    final candidate = _WideCandidate(
      pick: pick,
      canonicalTags: canonicalTags,
      tagSetKey: canonicalTags.join('\x00'),
      baseOrder: i,
      isPositiveDeep:
          pick.score > 0.0 && deeperIds.contains(pick.comic.id),
      listedDate: _utcCalendarDate(pick.comic.listedDate),
      titleKey: _discoveryTitleKey(pick.comic.title),
    );
    if (pick.score > 0.0) {
      if (isPriorSeen) {
        seenPositives.add(candidate);
      } else {
        positives.add(candidate);
      }
    } else if (pick.score == 0.0) {
      neutrals.add(candidate);
    } else {
      negatives.add(candidate);
    }
  }

  if (positives.isEmpty &&
      seenPositives.isEmpty &&
      neutrals.isEmpty &&
      negatives.isEmpty) {
    return const <DiscoveryPick>[];
  }

  positives.sort(_compareWideCandidates);
  seenPositives.sort(_compareWideCandidates);
  neutrals.sort(_compareWideCandidates);
  negatives.sort(_compareWideCandidates);

  final effectiveCap = (maxPerTag != null && maxPerTag > 0)
      ? maxPerTag
      : defaultWideMaxPerTag(limit);
  final selected = <_WideCandidate>[];
  if (positives.isNotEmpty) {
    _selectDiversifiedPositives(
      pool: positives,
      maxTake: math.min(limit, positives.length),
      selected: selected,
      maxPerTag: effectiveCap,
    );
  }
  if (selected.length < limit && seenPositives.isNotEmpty) {
    _selectDiversifiedPositives(
      pool: seenPositives,
      maxTake: math.min(limit - selected.length, seenPositives.length),
      selected: selected,
      maxPerTag: effectiveCap,
    );
  }

  if (selected.length < limit) {
    for (final candidate in neutrals) {
      if (selected.length >= limit) {
        break;
      }
      selected.add(candidate);
    }
  }
  if (selected.length < limit) {
    for (final candidate in negatives) {
      if (selected.length >= limit) {
        break;
      }
      selected.add(candidate);
    }
  }

  final promotionPool = positives.isNotEmpty ? positives : seenPositives;
  if (promotionPool.any((candidate) => candidate.isPositiveDeep)) {
    _promoteDeepWork(
      positives: promotionPool,
      selected: selected,
      limit: limit,
    );
  }

  return List<DiscoveryPick>.unmodifiable(<DiscoveryPick>[
    for (final candidate in selected) candidate.pick,
  ]);
}

void _selectDiversifiedPositives({
  required List<_WideCandidate> pool,
  required int maxTake,
  required List<_WideCandidate> selected,
  required int maxPerTag,
}) {
  final state = _DiversityState();
  final reserveUnrepresented = maxTake >= 6;
  for (var step = 0; step < maxTake; step++) {
    var hasUncapped = false;
    var hasUnrepresented = false;
    for (final candidate in pool) {
      if (candidate.picked) {
        continue;
      }
      final primaryExposure = candidate.primaryTag.isEmpty
          ? 0
          : (state.tagExposure[candidate.primaryTag] ?? 0);
      if (maxPerTag > 0 && primaryExposure < maxPerTag) {
        hasUncapped = true;
      }
      if (candidate.primaryTag.isNotEmpty && primaryExposure == 0) {
        hasUnrepresented = true;
      }
      if (hasUncapped && hasUnrepresented) {
        break;
      }
    }

    final isExplorationSlot =
        reserveUnrepresented &&
        hasUnrepresented &&
        ((step + 1) % _explorationStride == 0);

    _WideCandidate? best;
    var bestEffective = double.negativeInfinity;
    for (final candidate in pool) {
      if (candidate.picked) {
        continue;
      }
      final primaryExposure = candidate.primaryTag.isEmpty
          ? 0
          : (state.tagExposure[candidate.primaryTag] ?? 0);
      if (isExplorationSlot) {
        if (candidate.primaryTag.isEmpty || primaryExposure != 0) {
          continue;
        }
      } else if (hasUncapped && maxPerTag > 0 && primaryExposure >= maxPerTag) {
        continue;
      }
      final factor = _diversityFactor(candidate, state);
      final effective = _quantize(candidate.pick.score * factor);
      if (best == null ||
          effective > bestEffective ||
          (effective == bestEffective &&
              _isPreferredSameScoreCandidate(candidate, best, state))) {
        best = candidate;
        bestEffective = effective;
      }
    }
    if (best == null) {
      break;
    }
    best.picked = true;
    selected.add(best);
    state.record(best);
  }
}

double _diversityFactor(_WideCandidate candidate, _DiversityState state) {
  if (candidate.canonicalTags.isEmpty) {
    return 1.0;
  }
  // Use the most-used shared label rather than a sum over tags so a work is
  // not penalized merely for matching more explicit evidence tags.
  var repeatedLabelExposure = 0;
  for (final tag in candidate.canonicalTags) {
    final exposure = state.tagExposure[tag] ?? 0;
    if (exposure > repeatedLabelExposure) {
      repeatedLabelExposure = exposure;
    }
  }
  final redundantSetExposure = candidate.tagSetKey.isEmpty
      ? 0
      : (state.setExposure[candidate.tagSetKey] ?? 0);
  final repeatedTitleExposure = candidate.titleKey.isEmpty
      ? 0
      : (state.titleExposure[candidate.titleKey] ?? 0);
  return 1.0 /
      (1.0 +
          _labelExposureDecay * repeatedLabelExposure +
          _redundancyDecay * redundantSetExposure +
          _titleExposureDecay * repeatedTitleExposure);
}

void _promoteDeepWork({
  required List<_WideCandidate> positives,
  required List<_WideCandidate> selected,
  required int limit,
}) {
  if (selected.isEmpty) {
    return;
  }
  final windowEnd = math.min(_deepVisibilityWindow, selected.length) - 1;
  _WideCandidate? firstDeepInWindow;
  for (var i = 0; i <= windowEnd; i++) {
    if (selected[i].isPositiveDeep) {
      firstDeepInWindow = selected[i];
      break;
    }
  }

  if (firstDeepInWindow == null) {
    final bestDeep = _selectDeepToPromote(positives);
    if (bestDeep != null) {
      final targetIndex = math.min(
        _deepVisibilityWindow - 1,
        selected.length - 1,
      );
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
      firstDeepInWindow = bestDeep;
    }
  }

  // When the batch is large enough, ensure a second distinct positive deep or
  // older-listed work is visible in the second half without disturbing slot 0..5.
  if (limit >= _secondDeepVisibilityWindow &&
      selected.length >= _secondDeepVisibilityWindow &&
      firstDeepInWindow != null) {
    var deepCount = 0;
    for (final candidate in selected) {
      if (candidate.isPositiveDeep) {
        deepCount++;
      }
    }
    if (deepCount < 2) {
      final secondDeep = _selectDeepToPromote(
        positives,
        exclude: <_WideCandidate>{firstDeepInWindow},
      );
      if (secondDeep != null) {
        final targetIndex = math.min(
          _secondDeepVisibilityWindow - 1,
          selected.length - 1,
        );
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
      }
    }
  }
}

_WideCandidate? _selectDeepToPromote(
  List<_WideCandidate> positives, {
  Set<_WideCandidate> exclude = const <_WideCandidate>{},
}) {
  var strongestPositiveScore = double.negativeInfinity;
  DateTime? newestPositiveDate;
  for (final candidate in positives) {
    final score = candidate.pick.score;
    if (score > strongestPositiveScore) {
      strongestPositiveScore = score;
    }
    final date = candidate.listedDate;
    if (date != null &&
        (newestPositiveDate == null || date.isAfter(newestPositiveDate))) {
      newestPositiveDate = date;
    }
  }
  final relevanceFloor = strongestPositiveScore > 0.0
      ? strongestPositiveScore * _olderDeepRelevanceFloorRatio
      : 0.0;

  _WideCandidate? bestDeep;
  _WideCandidate? bestOlderDeep;
  for (final candidate in positives) {
    if (!candidate.isPositiveDeep || exclude.contains(candidate)) {
      continue;
    }
    if (bestDeep == null || _compareWideCandidates(candidate, bestDeep) < 0) {
      bestDeep = candidate;
    }
    final date = candidate.listedDate;
    if (date == null ||
        newestPositiveDate == null ||
        candidate.pick.score < relevanceFloor ||
        !_isAtLeastCalendarMonthsOlder(
          date,
          newestPositiveDate,
          _olderDeepMinMonths,
        )) {
      continue;
    }
    if (bestOlderDeep == null ||
        _compareOlderDeepCandidates(candidate, bestOlderDeep) < 0) {
      bestOlderDeep = candidate;
    }
  }
  return bestOlderDeep ?? bestDeep;
}

bool _isAtLeastCalendarMonthsOlder(
  DateTime older,
  DateTime newest,
  int months,
) {
  final monthDelta = _calendarMonthIndex(newest) - _calendarMonthIndex(older);
  return monthDelta >= months;
}

int _calendarMonthIndex(DateTime date) => date.year * 12 + (date.month - 1);

int _compareOlderDeepCandidates(_WideCandidate a, _WideCandidate b) {
  final byBase = _compareWideCandidates(a, b);
  if (byBase != 0) {
    return byBase;
  }
  final dateA = a.listedDate;
  final dateB = b.listedDate;
  if (dateA != null && dateB != null) {
    return dateA.compareTo(dateB);
  }
  return 0;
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
  final byScore = b.pick.score.compareTo(a.pick.score);
  if (byScore != 0) {
    return byScore;
  }
  final byTagCount = b.canonicalTags.length.compareTo(
    a.canonicalTags.length,
  );
  if (byTagCount != 0) {
    return byTagCount;
  }
  final byBaseOrder = a.baseOrder.compareTo(b.baseOrder);
  if (byBaseOrder != 0) {
    return byBaseOrder;
  }
  return a.pick.comic.id.compareTo(b.pick.comic.id);
}

double _quantize(double value) {
  if (!value.isFinite || value == 0.0) {
    return 0.0;
  }
  final rounded = (value * _scoreScale).roundToDouble() / _scoreScale;
  return rounded == 0.0 ? 0.0 : rounded;
}

class _WideCandidate {
  final DiscoveryPick pick;
  final List<String> canonicalTags;
  final String tagSetKey;
  final int baseOrder;
  final bool isPositiveDeep;
  final DateTime? listedDate;
  // Exact normalized title only; this is a conservative duplicate-work signal,
  // not a guessed series or author key.
  final String titleKey;
  bool picked = false;

  _WideCandidate({
    required this.pick,
    required this.canonicalTags,
    required this.tagSetKey,
    required this.baseOrder,
    required this.isPositiveDeep,
    required this.listedDate,
    required this.titleKey,
  });

  String get primaryTag => canonicalTags.isEmpty ? '' : canonicalTags.first;
}

bool _isPreferredSameScoreCandidate(
  _WideCandidate candidate,
  _WideCandidate best,
  _DiversityState state,
) {
  if (candidate.primaryTag.isNotEmpty &&
      candidate.primaryTag == best.primaryTag &&
      candidate.isPositiveDeep != best.isPositiveDeep) {
    final exposure = state.tagExposure[candidate.primaryTag] ?? 0;
    if (exposure > 0) {
      final wantDeep = !(state.lastWasDeepByTag[candidate.primaryTag] ?? false);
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

  void record(_WideCandidate candidate) {
    for (final tag in candidate.canonicalTags) {
      tagExposure[tag] = (tagExposure[tag] ?? 0) + 1;
    }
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
