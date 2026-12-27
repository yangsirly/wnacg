// Experimental pure-Dart offline tag recommendation engine for wnacg Lab.
//
// Design notes & attribution:
// - Original independent Dart implementation with zero external dependencies.
// - Conceptual inspiration (bounded multi-channel preference weighting,
//   exclusions, and explainable ranking) acknowledges HongShi2333/jmcomic-next
//   (GPL-3.0) as read-only reference; no upstream source code or fixed
//   constants were copied.
// - Strict privacy & local boundaries: no network access, no credentials,
//   no dwell-time inference, and no keyword extraction from titles or covers.

import 'dart:math' as math;

import 'recommend_helpers.dart';
import 'scoring_kernel.dart';

/// Converts a raw tag string into its canonical lookup key.
///
/// Callers may inject a custom canonicalizer (for example, wrapping a
/// traditional-to-simplified Chinese converter) without coupling this engine to
/// external packages.
typedef TagCanonicalizer = String Function(String rawTag);

/// Maps a raw signed affinity [score] to a normalized display value in
/// `[-100, 100]` relative to [referenceMaxAbs] (typically the strongest
/// absolute affinity in a [TagPreferenceProfile]).
///
/// Raw stored affinity semantics are unchanged. Returns `0.0` when [score] is
/// zero/non-finite or [referenceMaxAbs] is non-positive/non-finite.
double normalizeAffinityDisplayScore(
  double score, {
  required double referenceMaxAbs,
}) {
  if (!score.isFinite ||
      !referenceMaxAbs.isFinite ||
      referenceMaxAbs <= 0.0 ||
      score == 0.0) {
    return 0.0;
  }
  final scaled = (score / referenceMaxAbs) * 100.0;
  return scaled.clamp(-100.0, 100.0).toDouble();
}

final RegExp _whitespacePattern = RegExp(r'\s+');
final RegExp _fullWidthTagPattern = RegExp(r'[\u3000\uFF01-\uFF5E]');

/// Default canonicalizer: fold full-width ASCII/space, trim, collapse
/// whitespace, and lowercase.
///
/// Script conversion remains an injected concern because this pure engine does
/// not carry a locale dictionary. Width folding is locale-neutral and is
/// applied here so imported tags, local evidence, and site keys agree on the
/// common full-width variant without inventing aliases.
String defaultCanonicalizeTag(String rawTag) {
  final foldedWidth = _foldTagWidth(rawTag);
  final trimmed = foldedWidth.trim();
  if (trimmed.isEmpty) {
    return '';
  }
  return trimmed.replaceAll(_whitespacePattern, ' ').toLowerCase();
}

String _foldTagWidth(String rawTag) {
  if (!_fullWidthTagPattern.hasMatch(rawTag)) {
    return rawTag;
  }
  final buffer = StringBuffer();
  for (final rune in rawTag.runes) {
    if (rune == 0x3000) {
      buffer.write(' ');
    } else if (rune >= 0xFF01 && rune <= 0xFF5E) {
      buffer.writeCharCode(rune - 0xFEE0);
    } else {
      buffer.writeCharCode(rune);
    }
  }
  return buffer.toString();
}

String _canonicalizeWithWidth(TagCanonicalizer canonicalizer, String rawTag) {
  if (identical(canonicalizer, defaultCanonicalizeTag)) {
    return defaultCanonicalizeTag(rawTag);
  }
  // Fold before script/alias matching as well as after it, so an injected
  // canonicalizer need not duplicate width or case handling.
  return defaultCanonicalizeTag(canonicalizer(defaultCanonicalizeTag(rawTag)));
}

/// Explicit user feedback polarity for a specific work.
enum TagFeedbackVote {
  like,
  dislike,

  /// Retracts or clears any earlier explicit feedback for the same work ID.
  neutral,
}

/// Winning work-level evidence channel after per-work-ID deduplication.
enum TagSignalSource { explicitFeedback, folderSnapshot, implicitReading }

/// Scoring classification for a non-excluded candidate work in the ranked feed.
enum TagCandidateStatus {
  /// Candidate has tags and at least one tag matched a non-zero affinity.
  scored,

  /// Candidate has tags, none of which currently have non-zero affinity.
  neutral,

  /// Candidate has no usable tags; ignored for stats, retained in feed.
  untagged,
}

/// Immutable configuration for [TagRecommendationEngine].
///
/// Default channel weights sum to `1.0` and preserve strict precedence:
/// explicit feedback (`0.40`) > folder snapshot (`0.25`) >
/// imported tag prior (`0.20`) > implicit reading (`0.15`).
class TagEngineConfig {
  final double explicitWeight;
  final double folderWeight;
  final double importedWeight;
  final double implicitWeight;

  final double explicitShrinkage;
  final double folderShrinkage;
  final double implicitShrinkage;

  final double explicitLikeStrength;
  final double explicitDislikeStrength;

  final double explicitHalfLifeDays;
  final double explicitDecayFloor;
  final double folderHalfLifeDays;
  final double folderDecayFloor;
  final double implicitHalfLifeDays;
  final double implicitDecayFloor;

  final double implicitOpenedStrength;
  final double implicitHalfReadStrength;
  final double implicitFinishedStrength;
  final double implicitMaxTagSignal;

  final int maxFolderWorks;
  final int maxOrderedTags;
  final bool ignoreFutureEvents;

  const TagEngineConfig({
    this.explicitWeight = 0.40,
    this.folderWeight = 0.25,
    this.importedWeight = 0.20,
    this.implicitWeight = 0.15,
    this.explicitShrinkage = 2.0,
    this.folderShrinkage = 5.0,
    this.implicitShrinkage = 4.0,
    this.explicitLikeStrength = 1.0,
    this.explicitDislikeStrength = 2.0,
    this.explicitHalfLifeDays = 90.0,
    this.explicitDecayFloor = 0.25,
    this.folderHalfLifeDays = 180.0,
    this.folderDecayFloor = 0.35,
    this.implicitHalfLifeDays = 90.0,
    this.implicitDecayFloor = 0.20,
    this.implicitOpenedStrength = 0.10,
    this.implicitHalfReadStrength = 0.30,
    this.implicitFinishedStrength = 0.50,
    this.implicitMaxTagSignal = 0.50,
    this.maxFolderWorks = 500,
    this.maxOrderedTags = 5,
    this.ignoreFutureEvents = true,
  });
}

/// Explicit like/dislike/neutral feedback event for a work.
class TagFeedbackRecord {
  final int workId;
  final TagFeedbackVote vote;
  final List<String> tags;
  final DateTime? timestamp;

  const TagFeedbackRecord({
    required this.workId,
    required this.vote,
    required this.tags,
    this.timestamp,
  });
}

/// Read-only work snapshot entry from a user-selected folder or collection.
class TagFolderRecord {
  final int workId;
  final List<String> tags;
  final DateTime? capturedAt;

  const TagFolderRecord({
    required this.workId,
    required this.tags,
    this.capturedAt,
  });
}

/// Local implicit reading progress record (page/completion only; no dwell time).
class TagReadingRecord {
  final int workId;
  final List<String> tags;
  final int lastPage;
  final int? totalPages;
  final bool isFinished;
  final DateTime? viewedAt;

  const TagReadingRecord({
    required this.workId,
    required this.tags,
    this.lastPage = 0,
    this.totalPages,
    this.isFinished = false,
    this.viewedAt,
  });
}

/// Feed candidate to be ranked solely from explicit tags (no title keywords).
class TagWorkCandidate {
  final int workId;
  final List<String> tags;

  const TagWorkCandidate({required this.workId, required this.tags});
}

/// Computed per-tag preference affinity and per-channel breakdown.
class TagAffinity {
  final String canonicalTag;
  final String displayTag;
  final double score;
  final double explicitContribution;
  final double folderContribution;
  final double importedContribution;
  final double implicitContribution;

  const TagAffinity({
    required this.canonicalTag,
    required this.displayTag,
    required this.score,
    required this.explicitContribution,
    required this.folderContribution,
    required this.importedContribution,
    required this.implicitContribution,
  });
}

/// Diagnostics describing how evidence channels were resolved into a profile.
class TagChannelStats {
  final int explicitWorkCount;
  final int folderWorkCount;
  final int implicitWorkCount;
  final int importedTagCount;
  final int ignoredUntaggedWorkCount;
  final int ignoredInvalidWorkCount;
  final int ignoredFutureEventCount;
  final int supersededFolderWorkCount;
  final int supersededImplicitWorkCount;
  final double explicitReliability;
  final double folderReliability;
  final double implicitReliability;

  const TagChannelStats({
    required this.explicitWorkCount,
    required this.folderWorkCount,
    required this.implicitWorkCount,
    required this.importedTagCount,
    required this.ignoredUntaggedWorkCount,
    required this.ignoredInvalidWorkCount,
    required this.ignoredFutureEventCount,
    required this.supersededFolderWorkCount,
    required this.supersededImplicitWorkCount,
    required this.explicitReliability,
    required this.folderReliability,
    required this.implicitReliability,
  });
}

/// Immutable offline tag preference profile produced by [TagRecommendationEngine].
class TagPreferenceProfile {
  final Map<String, TagAffinity> tagAffinities;
  final Set<String> excludedTags;
  final List<String> orderedTags;
  final Map<int, TagSignalSource> resolvedWorkSources;

  /// Valid work IDs whose latest active explicit vote is [TagFeedbackVote.dislike].
  ///
  /// Such works stay in the ranked feed for undo, but are ordered behind
  /// non-disliked works regardless of shared positive tags.
  final Set<int> dislikedWorkIds;
  final Map<String, int> tagWorkCounts;
  final int taggedWorkCount;
  final TagChannelStats channelStats;
  final DateTime? referenceTime;
  final TagCanonicalizer _canonicalizer;
  final Map<String, String> _tagLabels;

  /// Profile-bound comparison key. Optional script folding never changes the
  /// original display/query spelling or any stored payload.
  String tagKey(String rawTag) =>
      _canonicalizeWithWidth(_canonicalizer, rawTag);

  /// Prefer an observed site's spelling, then the original imported spelling.
  String tagLabel(String rawTag) {
    final key = tagKey(rawTag);
    return _tagLabels[key] ?? tagAffinities[key]?.displayTag ?? rawTag.trim();
  }

  TagPreferenceProfile({
    required Map<String, TagAffinity> tagAffinities,
    required Set<String> excludedTags,
    required List<String> orderedTags,
    required Map<int, TagSignalSource> resolvedWorkSources,
    Set<int> dislikedWorkIds = const <int>{},
    Map<String, int> tagWorkCounts = const <String, int>{},
    int taggedWorkCount = 0,
    required this.channelStats,
    required this.referenceTime,
    TagCanonicalizer canonicalizer = defaultCanonicalizeTag,
    Map<String, String> tagLabels = const <String, String>{},
  }) : tagAffinities = Map<String, TagAffinity>.unmodifiable(tagAffinities),
       excludedTags = Set<String>.unmodifiable(excludedTags),
       orderedTags = List<String>.unmodifiable(orderedTags),
       resolvedWorkSources = Map<int, TagSignalSource>.unmodifiable(
         resolvedWorkSources,
       ),
       dislikedWorkIds = Set<int>.unmodifiable(dislikedWorkIds),
       tagWorkCounts = Map<String, int>.unmodifiable(tagWorkCounts),
       taggedWorkCount = taggedWorkCount < 0 ? 0 : taggedWorkCount,
       _canonicalizer = canonicalizer,
       _tagLabels = Map<String, String>.unmodifiable(tagLabels);

  /// True when no evidence channel (explicit, folder, imported, or implicit)
  /// produced any usable signal.
  bool get isColdStart =>
      channelStats.explicitWorkCount == 0 &&
      channelStats.folderWorkCount == 0 &&
      channelStats.implicitWorkCount == 0 &&
      channelStats.importedTagCount == 0;

  /// Returns whether [rawTag] is hard-excluded.
  bool isExcluded(String rawTag) {
    final key = tagKey(rawTag);
    return key.isNotEmpty && excludedTags.contains(key);
  }

  /// Returns the signed affinity for [rawTag], or `0.0` if absent or excluded.
  double affinityOf(String rawTag) {
    final key = tagKey(rawTag);
    if (key.isEmpty || excludedTags.contains(key)) {
      return 0.0;
    }
    return tagAffinities[key]?.score ?? 0.0;
  }

  /// Largest absolute affinity magnitude across all scored tags in this
  /// profile, or `0.0` when no non-zero affinities exist.
  double get maxAbsAffinity {
    var maxAbs = 0.0;
    for (final entry in tagAffinities.values) {
      if (!entry.score.isFinite) {
        continue;
      }
      final abs = entry.score.abs();
      if (abs > maxAbs) {
        maxAbs = abs;
      }
    }
    return maxAbs;
  }

  /// Top positively weighted tags ordered deterministically by score desc, key asc.
  List<TagAffinity> topPositiveTags({int limit = 5}) {
    if (limit <= 0) {
      return const <TagAffinity>[];
    }
    final list = <TagAffinity>[
      for (final entry in tagAffinities.values)
        if (entry.score > 0.0) entry,
    ];
    list.sort((a, b) {
      final byScore = b.score.compareTo(a.score);
      if (byScore != 0) {
        return byScore;
      }
      return a.canonicalTag.compareTo(b.canonicalTag);
    });
    if (list.length <= limit) {
      return List<TagAffinity>.unmodifiable(list);
    }
    return List<TagAffinity>.unmodifiable(list.sublist(0, limit));
  }
}

/// Explainable per-tag score contribution for a ranked candidate work.
class TagScoreContribution {
  final String canonicalTag;
  final String displayTag;
  final double score;
  final double explicitContribution;
  final double folderContribution;
  final double importedContribution;
  final double implicitContribution;

  const TagScoreContribution({
    required this.canonicalTag,
    required this.displayTag,
    required this.score,
    required this.explicitContribution,
    required this.folderContribution,
    required this.importedContribution,
    required this.implicitContribution,
  });
}

/// Single ranked candidate work with deterministic breakdown and explanation.
class RankedTagWork {
  final int workId;
  final int inputIndex;
  final double score;
  final TagCandidateStatus status;
  final List<String> canonicalTags;
  final List<TagScoreContribution> contributions;
  final int positiveMatchCount;
  final int negativeMatchCount;
  final int? bestOrderedTagRank;

  /// True when the work itself has an active explicit dislike in the profile.
  final bool isExplicitlyDisliked;
  final String explanation;

  RankedTagWork({
    required this.workId,
    required this.inputIndex,
    required this.score,
    required this.status,
    required List<String> canonicalTags,
    required List<TagScoreContribution> contributions,
    required this.positiveMatchCount,
    required this.negativeMatchCount,
    required this.bestOrderedTagRank,
    this.isExplicitlyDisliked = false,
    required this.explanation,
  }) : canonicalTags = List<String>.unmodifiable(canonicalTags),
       contributions = List<TagScoreContribution>.unmodifiable(contributions);

  bool get isUntagged => status == TagCandidateStatus.untagged;
}

/// Output of [TagRecommendationEngine.rankCandidates] / [TagRecommendationEngine.recommend].
class TagRankingResult {
  final TagPreferenceProfile profile;
  final List<RankedTagWork> items;
  final int excludedCount;
  final List<int> excludedWorkIds;
  final int untaggedCount;
  final int deduplicatedCandidateCount;
  final int totalInputCandidates;

  TagRankingResult({
    required this.profile,
    required List<RankedTagWork> items,
    required this.excludedCount,
    required List<int> excludedWorkIds,
    required this.untaggedCount,
    required this.deduplicatedCandidateCount,
    required this.totalInputCandidates,
  }) : items = List<RankedTagWork>.unmodifiable(items),
       excludedWorkIds = List<int>.unmodifiable(excludedWorkIds);
}

/// Pure offline tag recommendation engine.
///
/// Key guarantees:
/// - Explicit tags only: never infers or tokenizes keywords from titles/covers.
/// - Untagged works are ignored for preference stats, yet remain in the ranked
///   feed with neutral `0.0` score and explicit [TagCandidateStatus.untagged].
/// - Evidence is deduplicated per valid `workId > 0` with strict precedence:
///   latest explicit like/dislike > folder snapshot > implicit reading.
/// - Reading progress is strictly bounded without dwell-time assumptions.
/// - Exclusions are hard constraints applied before stats and candidate output.
/// - Ranking is deterministic, quantized for total-order stability, and
///   explainable per work and per tag.
class TagRecommendationEngine {
  static const double _msPerDay = 86400000.0;

  final TagEngineConfig config;
  final TagCanonicalizer canonicalizer;

  const TagRecommendationEngine({
    this.config = const TagEngineConfig(),
    this.canonicalizer = defaultCanonicalizeTag,
  });

  /// Canonicalizes [rawTag] using [canonicalizer].
  String canonicalizeTag(String rawTag) =>
      _canonicalizeWithWidth(canonicalizer, rawTag);

  /// Builds an immutable [TagPreferenceProfile] from local evidence channels.
  ///
  /// When [referenceTime] is omitted, a deterministic reference time is derived
  /// from the latest timestamp across supplied records (never calling
  /// `DateTime.now()`), ensuring reproducible offline evaluation.
  TagPreferenceProfile buildProfile({
    Iterable<TagFeedbackRecord> feedback = const <TagFeedbackRecord>[],
    Iterable<TagFolderRecord> folderItems = const <TagFolderRecord>[],
    Iterable<TagReadingRecord> readingHistory = const <TagReadingRecord>[],
    Map<String, double> importedTagWeights = const <String, double>{},
    Iterable<String> excludedTags = const <String>[],
    Iterable<String> orderedTags = const <String>[],
    Iterable<String> preferredTagLabels = const <String>[],
    DateTime? referenceTime,
  }) {
    final excluded = <String>{};
    for (final raw in excludedTags) {
      final key = canonicalizeTag(raw);
      if (key.isNotEmpty) {
        excluded.add(key);
      }
    }

    final normalizedOrderedTags = <String>[];
    final orderedLabels = <String, String>{};
    final seenOrdered = <String>{};
    final orderedLimit = config.maxOrderedTags < 0 ? 0 : config.maxOrderedTags;
    for (final raw in orderedTags) {
      if (normalizedOrderedTags.length >= orderedLimit) {
        break;
      }
      final key = canonicalizeTag(raw);
      if (key.isEmpty || excluded.contains(key) || !seenOrdered.add(key)) {
        continue;
      }
      normalizedOrderedTags.add(key);
      // Preserve pure-engine lowercase cold-start behavior for unchanged keys.
      orderedLabels[key] = defaultCanonicalizeTag(raw) == key
          ? key
          : raw.trim();
    }

    final feedbackList = feedback.toList(growable: false);
    final folderList = folderItems.toList(growable: false);
    final readingList = readingHistory.toList(growable: false);

    final effectiveRef =
        referenceTime ??
        _deriveDeterministicReferenceTime(
          feedbackList,
          folderList,
          readingList,
        );

    var ignoredInvalidWorkCount = 0;
    var ignoredFutureEventCount = 0;

    final displayTags = <String, String>{};
    for (final raw in preferredTagLabels) {
      final key = canonicalizeTag(raw);
      if (key.isNotEmpty && !excluded.contains(key)) {
        displayTags.putIfAbsent(key, () => raw.trim());
      }
    }
    final tagsByWorkId = <int, Set<String>>{};

    Set<String> canonicalizeTags(List<String> rawTags) {
      final tags = <String>{};
      for (final raw in rawTags) {
        final key = canonicalizeTag(raw);
        if (key.isEmpty || excluded.contains(key)) {
          continue;
        }
        tags.add(key);
        displayTags.putIfAbsent(key, () => raw.trim());
      }
      return tags;
    }

    void recordWorkTags(int workId, List<String> rawTags) {
      final target = tagsByWorkId.putIfAbsent(workId, () => <String>{});
      target.addAll(canonicalizeTags(rawTags));
    }

    // 1. Deduplicate explicit feedback per workId: latest timestamp wins
    //    (tie-break: later input index). Neutral retracts prior explicit vote.
    //    Only the winning event's tags are retained for this channel; tags from
    //    other channels are intentionally unioned when the work is resolved.
    final latestExplicitByWork = <int, _ExplicitEntry>{};
    for (var i = 0; i < feedbackList.length; i++) {
      final record = feedbackList[i];
      if (record.workId <= 0) {
        ignoredInvalidWorkCount++;
        continue;
      }
      if (_isFuture(record.timestamp, effectiveRef)) {
        ignoredFutureEventCount++;
        continue;
      }
      final current = latestExplicitByWork[record.workId];
      if (current == null ||
          _isNewerEvent(
            candidateTime: record.timestamp,
            candidateIndex: i,
            existingTime: current.timestamp,
            existingIndex: current.inputIndex,
          )) {
        latestExplicitByWork[record.workId] = _ExplicitEntry(
          vote: record.vote,
          tags: record.tags,
          timestamp: record.timestamp,
          inputIndex: i,
        );
      }
    }

    // 2. Deduplicate folder snapshot per workId (bounded to maxFolderWorks),
    //    retaining the latest non-future capturedAt timestamp per work.
    final folderByWork = <int, ({DateTime? capturedAt, int inputIndex})>{};
    final folderLimit = config.maxFolderWorks < 0 ? 0 : config.maxFolderWorks;
    for (var i = 0; i < folderList.length; i++) {
      final record = folderList[i];
      if (record.workId <= 0) {
        ignoredInvalidWorkCount++;
        continue;
      }
      if (_isFuture(record.capturedAt, effectiveRef)) {
        ignoredFutureEventCount++;
        continue;
      }
      final existing = folderByWork[record.workId];
      if (existing == null) {
        if (folderByWork.length >= folderLimit) {
          continue;
        }
        folderByWork[record.workId] = (
          capturedAt: record.capturedAt,
          inputIndex: i,
        );
      } else if (_isNewerEvent(
        candidateTime: record.capturedAt,
        candidateIndex: i,
        existingTime: existing.capturedAt,
        existingIndex: existing.inputIndex,
      )) {
        folderByWork[record.workId] = (
          capturedAt: record.capturedAt,
          inputIndex: i,
        );
      }
      recordWorkTags(record.workId, record.tags);
    }
    final seenFolderWorks = folderByWork.keys.toSet();

    // 3. Deduplicate implicit reading per workId: strongest bounded progress
    //    wins (no stacking from repeated opens; equal strength uses latest
    //    timestamp, then input order). Only the winning event's tags are kept
    //    for this channel; other channels still union their metadata.
    final implicitByWork = <int, _ImplicitEntry>{};
    for (var i = 0; i < readingList.length; i++) {
      final record = readingList[i];
      if (record.workId <= 0) {
        ignoredInvalidWorkCount++;
        continue;
      }
      if (_isFuture(record.viewedAt, effectiveRef)) {
        ignoredFutureEventCount++;
        continue;
      }
      final strength = _boundedReadingStrength(record);
      final existing = implicitByWork[record.workId];
      final isStronger = existing == null || strength > existing.strength;
      final isEqualAndNewer =
          existing != null &&
          strength == existing.strength &&
          _isNewerEvent(
            candidateTime: record.viewedAt,
            candidateIndex: i,
            existingTime: existing.latestViewedAt,
            existingIndex: existing.inputIndex,
          );
      if (isStronger || isEqualAndNewer) {
        implicitByWork[record.workId] = _ImplicitEntry(
          strength: strength,
          tags: record.tags,
          latestViewedAt: record.viewedAt,
          inputIndex: i,
        );
      }
    }

    // 4. Resolve per-work-ID precedence:
    //    active explicit like/dislike > folder snapshot > implicit reading.
    final activeWorkIds = <int>{};
    for (final entry in latestExplicitByWork.entries) {
      if (entry.value.vote != TagFeedbackVote.neutral) {
        activeWorkIds.add(entry.key);
      }
    }
    activeWorkIds.addAll(seenFolderWorks);
    activeWorkIds.addAll(implicitByWork.keys);

    final sortedWorkIds = activeWorkIds.toList()..sort();

    final explicitLikeUnits = <String, double>{};
    final explicitDislikeUnits = <String, double>{};
    final folderRawUnits = <String, double>{};
    final implicitRawUnits = <String, double>{};
    final resolvedWorkSources = <int, TagSignalSource>{};
    final dislikedWorkIds = <int>{};

    var explicitWorkCount = 0;
    var folderWorkCount = 0;
    var implicitWorkCount = 0;
    var ignoredUntaggedWorkCount = 0;
    var supersededFolderWorkCount = 0;
    var supersededImplicitWorkCount = 0;

    // Pass 4a: collect winning-channel tags per active work and record
    // directly disliked work IDs before accumulating channel signals.
    final taggedWorkIds = <int>[];
    for (final workId in sortedWorkIds) {
      final explicitEntry = latestExplicitByWork[workId];
      final hasActiveExplicit =
          explicitEntry != null &&
          explicitEntry.vote != TagFeedbackVote.neutral;
      final implicitEntry = implicitByWork[workId];

      // Folder records intentionally contribute their metadata as they are
      // read (including duplicate-folder conflicts). For deduplicated
      // explicit/implicit channels, add only the selected event here. This
      // preserves cross-source union without reviving obsolete same-channel
      // tags.
      if (hasActiveExplicit) {
        recordWorkTags(workId, explicitEntry.tags);
      }
      if (implicitEntry != null) {
        recordWorkTags(workId, implicitEntry.tags);
      }

      // A direct work vote does not require tag metadata. Keep untagged
      // evidence out of affinity stats, but do not lose the user's rejection.
      if (hasActiveExplicit && explicitEntry.vote == TagFeedbackVote.dislike) {
        dislikedWorkIds.add(workId);
      }
      final tags = tagsByWorkId[workId];
      if (tags == null || tags.isEmpty) {
        ignoredUntaggedWorkCount++;
        continue;
      }
      taggedWorkIds.add(workId);
    }

    // Pass 4b: accumulate channel support units without user-local profile IDF
    // dampening, while recording per-tag work document counts for downstream
    // seed-selection coverage dampening. Explicit likes/dislikes use sublinear
    // 1/sqrt(N) tag-share damping so richly tagged works stay responsive to
    // explicit feedback.
    var folderDecaySum = 0.0;
    final tagWorkCounts = <String, int>{};
    for (final workId in taggedWorkIds) {
      final explicitEntry = latestExplicitByWork[workId];
      final hasActiveExplicit =
          explicitEntry != null &&
          explicitEntry.vote != TagFeedbackVote.neutral;
      final folderEntry = folderByWork[workId];
      final hasFolder = folderEntry != null;
      final implicitEntry = implicitByWork[workId];
      final hasImplicit = implicitEntry != null;

      final sortedTags = tagsByWorkId[workId]!.toList()..sort();
      for (final tag in sortedTags) {
        tagWorkCounts[tag] = (tagWorkCounts[tag] ?? 0) + 1;
      }
      final share = 1.0 / sortedTags.length;

      if (hasActiveExplicit) {
        resolvedWorkSources[workId] = TagSignalSource.explicitFeedback;
        if (hasFolder) {
          supersededFolderWorkCount++;
        }
        if (hasImplicit) {
          supersededImplicitWorkCount++;
        }
        explicitWorkCount++;
        final decay = _halfLifeDecay(
          eventTime: explicitEntry.timestamp,
          referenceTime: effectiveRef,
          halfLifeDays: config.explicitHalfLifeDays,
          minRetention: config.explicitDecayFloor,
        );
        final isLike = explicitEntry.vote == TagFeedbackVote.like;
        final explicitShare = 1.0 / math.sqrt(sortedTags.length);
        final unitDelta = decay * explicitShare;
        final targetUnits = isLike ? explicitLikeUnits : explicitDislikeUnits;
        for (final tag in sortedTags) {
          targetUnits[tag] = (targetUnits[tag] ?? 0.0) + unitDelta;
        }
      } else if (hasFolder) {
        resolvedWorkSources[workId] = TagSignalSource.folderSnapshot;
        if (hasImplicit) {
          supersededImplicitWorkCount++;
        }
        folderWorkCount++;
        final decay = _halfLifeDecay(
          eventTime: folderEntry.capturedAt,
          referenceTime: effectiveRef,
          halfLifeDays: config.folderHalfLifeDays,
          minRetention: config.folderDecayFloor,
        );
        folderDecaySum += decay;
        final unitDelta = decay * share;
        for (final tag in sortedTags) {
          folderRawUnits[tag] = (folderRawUnits[tag] ?? 0.0) + unitDelta;
        }
      } else if (hasImplicit) {
        resolvedWorkSources[workId] = TagSignalSource.implicitReading;
        implicitWorkCount++;
        final decay = _halfLifeDecay(
          eventTime: implicitEntry.latestViewedAt,
          referenceTime: effectiveRef,
          halfLifeDays: config.implicitHalfLifeDays,
          minRetention: config.implicitDecayFloor,
        );
        final baseDelta = decay * implicitEntry.strength * share;
        for (final tag in sortedTags) {
          implicitRawUnits[tag] = (implicitRawUnits[tag] ?? 0.0) + baseDelta;
        }
      }
    }

    // 5. Canonicalize and bound imported weighted +/- tags.
    final importedRaw = <String, double>{};
    for (final entry in importedTagWeights.entries) {
      final weight = entry.value;
      if (!weight.isFinite || weight == 0.0) {
        continue;
      }
      final key = canonicalizeTag(entry.key);
      if (key.isEmpty || excluded.contains(key)) {
        continue;
      }
      displayTags.putIfAbsent(key, () => entry.key.trim());
      importedRaw[key] = (importedRaw[key] ?? 0.0) + weight;
    }

    final importedBounded = <String, double>{};
    for (final entry in importedRaw.entries) {
      final clamped = entry.value.clamp(-1.0, 1.0).toDouble();
      if (clamped != 0.0) {
        importedBounded[entry.key] = clamped;
      }
    }

    // 6. Compute channel reliabilities and per-tag affinities.
    final explicitReliability = _reliability(
      explicitWorkCount,
      config.explicitShrinkage,
    );
    final folderReliability = _reliability(
      folderWorkCount,
      config.folderShrinkage,
    );
    final implicitReliability = _reliability(
      implicitWorkCount,
      config.implicitShrinkage,
    );

    final folderRaw = <String, double>{
      for (final entry in folderRawUnits.entries)
        entry.key: math.log(1.0 + entry.value),
    };
    var folderMax = 0.0;
    for (final value in folderRaw.values) {
      if (value > folderMax) {
        folderMax = value;
      }
    }

    final allTags = <String>{
      ...explicitLikeUnits.keys,
      ...explicitDislikeUnits.keys,
      ...folderRaw.keys,
      ...importedBounded.keys,
      ...implicitRawUnits.keys,
    }.toList()..sort();

    final maxImplicit = config.implicitMaxTagSignal < 0.0
        ? 0.0
        : config.implicitMaxTagSignal;
    final likeStrength = config.explicitLikeStrength.abs();
    final dislikeStrength = config.explicitDislikeStrength.abs();

    final affinities = <String, TagAffinity>{};
    for (final tag in allTags) {
      final posE =
          likeStrength * _monotonicLogDamp(explicitLikeUnits[tag] ?? 0.0);
      final negE =
          dislikeStrength * _monotonicLogDamp(explicitDislikeUnits[tag] ?? 0.0);
      final rawE = posE - negE;
      final compressedE = rawE == 0.0 ? 0.0 : rawE / (1.0 + rawE.abs());
      final explicitContrib = quantizeRecommendScore(
        config.explicitWeight * explicitReliability * compressedE,
      );

      final rawF = folderRaw[tag] ?? 0.0;
      final normalizedF = folderMax > 0.0 ? rawF / folderMax : 0.0;
      final folderFreshness = folderWorkCount > 0
          ? folderDecaySum / folderWorkCount
          : 1.0;
      final folderContrib = quantizeRecommendScore(
        config.folderWeight * folderReliability * normalizedF * folderFreshness,
      );

      final boundedM = importedBounded[tag] ?? 0.0;
      var importedContrib = quantizeRecommendScore(
        config.importedWeight * boundedM,
      );
      if (explicitContrib < 0.0 && importedContrib > 0.0) {
        // A net-downvoted tag must not be flipped positive by the weaker
        // imported-priority channel (explicit feedback outranks imports).
        // Stronger folder or implicit evidence can still outweigh the dislike.
        importedContrib = 0.0;
      }

      final rawI = _monotonicLogDamp(implicitRawUnits[tag] ?? 0.0);
      final saturatedI = (rawI <= 0.0 || maxImplicit <= 0.0)
          ? 0.0
          : (maxImplicit * rawI) / (1.0 + rawI);
      final implicitContrib = quantizeRecommendScore(
        config.implicitWeight * implicitReliability * saturatedI,
      );

      final totalScore = quantizeRecommendScore(
        explicitContrib + folderContrib + importedContrib + implicitContrib,
      );

      affinities[tag] = TagAffinity(
        canonicalTag: tag,
        displayTag: displayTags[tag] ?? tag,
        score: totalScore,
        explicitContribution: explicitContrib,
        folderContribution: folderContrib,
        importedContribution: importedContrib,
        implicitContribution: implicitContrib,
      );
    }

    return TagPreferenceProfile(
      tagAffinities: affinities,
      excludedTags: excluded,
      orderedTags: normalizedOrderedTags,
      resolvedWorkSources: resolvedWorkSources,
      dislikedWorkIds: dislikedWorkIds,
      tagWorkCounts: tagWorkCounts,
      taggedWorkCount: taggedWorkIds.length,
      channelStats: TagChannelStats(
        explicitWorkCount: explicitWorkCount,
        folderWorkCount: folderWorkCount,
        implicitWorkCount: implicitWorkCount,
        importedTagCount: importedBounded.length,
        ignoredUntaggedWorkCount: ignoredUntaggedWorkCount,
        ignoredInvalidWorkCount: ignoredInvalidWorkCount,
        ignoredFutureEventCount: ignoredFutureEventCount,
        supersededFolderWorkCount: supersededFolderWorkCount,
        supersededImplicitWorkCount: supersededImplicitWorkCount,
        explicitReliability: quantizeRecommendScore(explicitReliability),
        folderReliability: quantizeRecommendScore(folderReliability),
        implicitReliability: quantizeRecommendScore(implicitReliability),
      ),
      referenceTime: effectiveRef,
      canonicalizer: canonicalizer,
      tagLabels: <String, String>{...orderedLabels, ...displayTags},
    );
  }

  /// Ranks [candidates] deterministically against [profile].
  ///
  /// - Deduplicates candidates sharing the same valid `workId > 0`, taking the
  ///   union of their explicit tags and keeping the first occurrence index.
  /// - Hard-excludes candidates containing any tag in `profile.excludedTags`.
  /// - Retains works with an active explicit dislike for undo, but orders them
  ///   behind all non-disliked works regardless of shared positive tags.
  /// - Retains untagged candidates in the feed with neutral score `0.0` and
  ///   [TagCandidateStatus.untagged].
  TagRankingResult rankCandidates({
    required TagPreferenceProfile profile,
    required Iterable<TagWorkCandidate> candidates,
    Map<String, int>? tagMaxPages,
    bool applyTagRarity = false,
    bool applyOrderedTagFallback = false,
    int? limit,
    int? maxCandidates,
  }) {
    final rawList = candidates.toList(growable: false);
    if (limit != null && limit <= 0) {
      return TagRankingResult(
        profile: profile,
        items: const <RankedTagWork>[],
        excludedCount: 0,
        excludedWorkIds: const <int>[],
        untaggedCount: 0,
        deduplicatedCandidateCount: 0,
        totalInputCandidates: rawList.length,
      );
    }

    final cappedCount = maxCandidates == null
        ? rawList.length
        : (maxCandidates <= 0 ? 0 : math.min(rawList.length, maxCandidates));

    final merged = <_MergedCandidate>[];
    final byWorkId = <int, _MergedCandidate>{};
    var deduplicatedCount = 0;

    for (var i = 0; i < cappedCount; i++) {
      final candidate = rawList[i];
      if (candidate.workId > 0) {
        final existing = byWorkId[candidate.workId];
        if (existing != null) {
          deduplicatedCount++;
          _appendCandidateTags(existing, candidate.tags, profile.tagKey);
          continue;
        }
        final created = _MergedCandidate(
          workId: candidate.workId,
          inputIndex: i,
        );
        _appendCandidateTags(created, candidate.tags, profile.tagKey);
        byWorkId[candidate.workId] = created;
        merged.add(created);
      } else {
        final unidentified = _MergedCandidate(
          workId: candidate.workId,
          inputIndex: i,
        );
        _appendCandidateTags(unidentified, candidate.tags, profile.tagKey);
        merged.add(unidentified);
      }
    }

    final orderedRankMap = <String, int>{};
    for (var i = 0; i < profile.orderedTags.length; i++) {
      final canonical = profile.tagKey(profile.orderedTags[i]);
      if (canonical.isEmpty || profile.excludedTags.contains(canonical)) {
        continue;
      }
      orderedRankMap.putIfAbsent(canonical, () => i);
    }

    double resolveCandidateTagRawWeight(String tag) {
      final affinity = profile.tagAffinities[tag];
      if (affinity != null && affinity.score != 0.0) {
        return affinity.score;
      }
      if (!applyOrderedTagFallback) {
        return 0.0;
      }
      return computeOrderedTagFallbackWeight(
        orderedRankMap[tag],
        isExcluded: profile.excludedTags.contains(tag),
        explicitContribution: affinity?.explicitContribution ?? 0.0,
      );
    }

    final generalityFactors = buildCanonicalTagGeneralityFactors(
      tagMaxPages: tagMaxPages,
      canonicalizeTag: profile.tagKey,
    );

    final surviving = <_MergedCandidate>[];
    final excludedWorkIds = <int>[];
    for (final candidate in merged) {
      var isExcluded = false;
      for (final tag in candidate.canonicalTags) {
        if (profile.excludedTags.contains(tag)) {
          isExcluded = true;
          break;
        }
      }
      if (isExcluded) {
        excludedWorkIds.add(candidate.workId);
        continue;
      }
      surviving.add(candidate);
    }

    Map<String, double> rarityFactors = const <String, double>{};
    if (applyTagRarity && surviving.length >= recommendRarityMinPoolDocs) {
      final docCounts = <String, int>{};
      var scoredCandidateCount = 0;
      for (final candidate in surviving) {
        if (candidate.canonicalTags.isEmpty) {
          continue;
        }
        var hasScoredTag = false;
        for (final tag in candidate.canonicalTags) {
          final rawWeight = resolveCandidateTagRawWeight(tag);
          if (rawWeight == 0.0) {
            continue;
          }
          hasScoredTag = true;
          docCounts[tag] = (docCounts[tag] ?? 0) + 1;
        }
        if (hasScoredTag) {
          scoredCandidateCount++;
        }
      }
      if (docCounts.isNotEmpty) {
        rarityFactors = computeLocalTagRarityFactors(
          docCounts,
          scoredCandidateCount,
        );
      }
    }

    final ranked = <RankedTagWork>[];
    var untaggedCount = 0;

    for (final candidate in surviving) {
      final isExplicitlyDisliked =
          candidate.workId > 0 &&
          profile.dislikedWorkIds.contains(candidate.workId);

      if (candidate.canonicalTags.isEmpty) {
        untaggedCount++;
        ranked.add(
          RankedTagWork(
            workId: candidate.workId,
            inputIndex: candidate.inputIndex,
            score: 0.0,
            status: TagCandidateStatus.untagged,
            canonicalTags: const <String>[],
            contributions: const <TagScoreContribution>[],
            positiveMatchCount: 0,
            negativeMatchCount: 0,
            bestOrderedTagRank: null,
            isExplicitlyDisliked: isExplicitlyDisliked,
            explanation: isExplicitlyDisliked
                ? 'untagged; kept in feed without tag scoring; explicitly disliked work placed after other works'
                : 'untagged; kept in feed without tag scoring',
          ),
        );
        continue;
      }

      final contributions = <TagScoreContribution>[];
      int? bestOrderedRank;

      final sortedTagsForSum = candidate.canonicalTags.toList()..sort();
      final tagWeights = <({String canonicalTag, double rawWeight})>[];

      for (final tag in sortedTagsForSum) {
        final orderedRank = orderedRankMap[tag];
        if (orderedRank != null &&
            (bestOrderedRank == null || orderedRank < bestOrderedRank)) {
          bestOrderedRank = orderedRank;
        }

        final affinity = profile.tagAffinities[tag];
        final rawWeight = resolveCandidateTagRawWeight(tag);
        if (rawWeight == 0.0) {
          continue;
        }

        tagWeights.add((canonicalTag: tag, rawWeight: rawWeight));
        final effectiveScore = computeEffectiveTagWeight(
          rawWeight,
          generalityFactor: generalityFactors[tag] ?? 1.0,
          rarityFactor: rarityFactors[tag] ?? 1.0,
        );
        contributions.add(
          TagScoreContribution(
            canonicalTag: affinity?.canonicalTag ?? tag,
            displayTag: affinity?.displayTag ?? profile._tagLabels[tag] ?? tag,
            score: effectiveScore,
            explicitContribution: affinity?.explicitContribution ?? 0.0,
            folderContribution: affinity?.folderContribution ?? 0.0,
            importedContribution: affinity?.importedContribution ?? 0.0,
            implicitContribution: affinity?.implicitContribution ?? 0.0,
          ),
        );
      }

      final scored = scoreCandidateTagWeights(
        tagWeights,
        generalityFactors: generalityFactors,
        rarityFactors: rarityFactors,
      );

      contributions.sort((a, b) {
        final byAbs = b.score.abs().compareTo(a.score.abs());
        if (byAbs != 0) {
          return byAbs;
        }
        final byScore = b.score.compareTo(a.score);
        if (byScore != 0) {
          return byScore;
        }
        return a.canonicalTag.compareTo(b.canonicalTag);
      });

      final finalScore = scored.score;
      final status = contributions.isEmpty
          ? TagCandidateStatus.neutral
          : TagCandidateStatus.scored;

      final baseExplanation = _buildExplanation(
        status: status,
        contributions: contributions,
        bestOrderedTagRank: bestOrderedRank,
        orderedTags: profile.orderedTags,
      );
      ranked.add(
        RankedTagWork(
          workId: candidate.workId,
          inputIndex: candidate.inputIndex,
          score: finalScore,
          status: status,
          canonicalTags: candidate.canonicalTags,
          contributions: contributions,
          positiveMatchCount: scored.positiveMatchCount,
          negativeMatchCount: scored.negativeMatchCount,
          bestOrderedTagRank: bestOrderedRank,
          isExplicitlyDisliked: isExplicitlyDisliked,
          explanation: isExplicitlyDisliked
              ? '$baseExplanation; explicitly disliked work placed after other works'
              : baseExplanation,
        ),
      );
    }

    ranked.sort(_compareRankedWorks);

    final output = (limit != null && ranked.length > limit)
        ? ranked.sublist(0, limit)
        : ranked;

    final outputUntaggedCount = limit == null
        ? untaggedCount
        : output.where((item) => item.isUntagged).length;

    return TagRankingResult(
      profile: profile,
      items: output,
      excludedCount: excludedWorkIds.length,
      excludedWorkIds: excludedWorkIds,
      untaggedCount: outputUntaggedCount,
      deduplicatedCandidateCount: deduplicatedCount,
      totalInputCandidates: cappedCount,
    );
  }

  /// Convenience one-shot API combining [buildProfile] and [rankCandidates].
  TagRankingResult recommend({
    required Iterable<TagWorkCandidate> candidates,
    Iterable<TagFeedbackRecord> feedback = const <TagFeedbackRecord>[],
    Iterable<TagFolderRecord> folderItems = const <TagFolderRecord>[],
    Iterable<TagReadingRecord> readingHistory = const <TagReadingRecord>[],
    Map<String, double> importedTagWeights = const <String, double>{},
    Iterable<String> excludedTags = const <String>[],
    Iterable<String> orderedTags = const <String>[],
    Iterable<String> preferredTagLabels = const <String>[],
    DateTime? referenceTime,
    Map<String, int>? tagMaxPages,
    bool applyTagRarity = false,
    int? limit,
    int? maxCandidates,
  }) {
    final profile = buildProfile(
      feedback: feedback,
      folderItems: folderItems,
      readingHistory: readingHistory,
      importedTagWeights: importedTagWeights,
      excludedTags: excludedTags,
      orderedTags: orderedTags,
      preferredTagLabels: preferredTagLabels,
      referenceTime: referenceTime,
    );
    return rankCandidates(
      profile: profile,
      candidates: candidates,
      tagMaxPages: tagMaxPages,
      applyTagRarity: applyTagRarity,
      limit: limit,
      maxCandidates: maxCandidates,
    );
  }

  void _appendCandidateTags(
    _MergedCandidate target,
    List<String> rawTags,
    TagCanonicalizer tagKey,
  ) {
    for (final raw in rawTags) {
      final key = tagKey(raw);
      if (key.isEmpty) {
        continue;
      }
      if (target.seenTags.add(key)) {
        target.canonicalTags.add(key);
      }
    }
  }

  double _boundedReadingStrength(TagReadingRecord record) {
    final opened = config.implicitOpenedStrength.clamp(0.0, 1.0).toDouble();
    final halfRead = math.max(
      opened,
      config.implicitHalfReadStrength.clamp(0.0, 1.0).toDouble(),
    );
    final finished = math.max(
      halfRead,
      config.implicitFinishedStrength.clamp(0.0, 1.0).toDouble(),
    );

    if (record.isFinished) {
      return finished;
    }

    final safePage = record.lastPage < 0 ? 0 : record.lastPage;
    final total = record.totalPages;
    if (total != null && total > 0) {
      final progress = (safePage / total).clamp(0.0, 1.0).toDouble();
      if (progress >= 0.9 || safePage >= total) {
        return finished;
      }
      if (progress >= 0.5) {
        return halfRead;
      }
      if (progress > 0.0) {
        return opened + (halfRead - opened) * (progress / 0.5);
      }
      return opened;
    }

    // Total page count unknown: smoothly bounded below halfRead regardless of
    // how large lastPage grows, without assuming dwell time.
    if (safePage > 0) {
      return opened + (halfRead - opened) * (safePage / (safePage + 10.0));
    }
    return opened;
  }

  bool _isFuture(DateTime? eventTime, DateTime? referenceTime) {
    if (!config.ignoreFutureEvents ||
        eventTime == null ||
        referenceTime == null) {
      return false;
    }
    return eventTime.isAfter(referenceTime);
  }

  static DateTime? _deriveDeterministicReferenceTime(
    List<TagFeedbackRecord> feedback,
    List<TagFolderRecord> folderItems,
    List<TagReadingRecord> readingHistory,
  ) {
    DateTime? latest;
    for (final item in feedback) {
      latest = _maxDateTime(latest, item.timestamp);
    }
    for (final item in folderItems) {
      latest = _maxDateTime(latest, item.capturedAt);
    }
    for (final item in readingHistory) {
      latest = _maxDateTime(latest, item.viewedAt);
    }
    return latest;
  }

  static DateTime? _maxDateTime(DateTime? a, DateTime? b) {
    if (a == null) {
      return b;
    }
    if (b == null) {
      return a;
    }
    return b.isAfter(a) ? b : a;
  }

  static bool _isNewerEvent({
    required DateTime? candidateTime,
    required int candidateIndex,
    required DateTime? existingTime,
    required int existingIndex,
  }) {
    if (candidateTime != null && existingTime != null) {
      final cmp = candidateTime.compareTo(existingTime);
      if (cmp != 0) {
        return cmp > 0;
      }
      return candidateIndex >= existingIndex;
    }
    if (candidateTime != null && existingTime == null) {
      return true;
    }
    if (candidateTime == null && existingTime != null) {
      return false;
    }
    return candidateIndex >= existingIndex;
  }

  static double _monotonicLogDamp(double value) {
    if (!value.isFinite || value <= 0.0) {
      return 0.0;
    }
    if (value <= 1.0) {
      return value;
    }
    return 1.0 + math.log(value);
  }

  static double _halfLifeDecay({
    required DateTime? eventTime,
    required DateTime? referenceTime,
    required double halfLifeDays,
    double minRetention = 0.0,
  }) {
    if (eventTime == null ||
        referenceTime == null ||
        !halfLifeDays.isFinite ||
        halfLifeDays <= 0.0) {
      return 1.0;
    }
    final deltaMs =
        referenceTime.millisecondsSinceEpoch - eventTime.millisecondsSinceEpoch;
    if (deltaMs <= 0) {
      return 1.0;
    }
    final ageDays = deltaMs / _msPerDay;
    final floor = minRetention.isFinite
        ? minRetention.clamp(0.0, 1.0).toDouble()
        : 0.0;
    final decayed = math.pow(0.5, ageDays / halfLifeDays).toDouble();
    return decayed < floor ? floor : decayed;
  }

  static double _reliability(int count, double shrinkage) {
    if (count <= 0) {
      return 0.0;
    }
    if (!shrinkage.isFinite || shrinkage <= 0.0) {
      return 1.0;
    }
    return count / (count + shrinkage);
  }

  static int _compareRankedWorks(RankedTagWork a, RankedTagWork b) {
    if (a.isExplicitlyDisliked != b.isExplicitlyDisliked) {
      return a.isExplicitlyDisliked ? 1 : -1;
    }
    final byScore = b.score.compareTo(a.score);
    if (byScore != 0) {
      return byScore;
    }
    final byPositive = b.positiveMatchCount.compareTo(a.positiveMatchCount);
    if (byPositive != 0) {
      return byPositive;
    }
    final byNegative = a.negativeMatchCount.compareTo(b.negativeMatchCount);
    if (byNegative != 0) {
      return byNegative;
    }
    final rankA = a.bestOrderedTagRank;
    final rankB = b.bestOrderedTagRank;
    if (rankA != null && rankB != null) {
      final byOrdered = rankA.compareTo(rankB);
      if (byOrdered != 0) {
        return byOrdered;
      }
    } else if (rankA != null) {
      return -1;
    } else if (rankB != null) {
      return 1;
    }
    final byInput = a.inputIndex.compareTo(b.inputIndex);
    if (byInput != 0) {
      return byInput;
    }
    return a.workId.compareTo(b.workId);
  }

  static String _buildExplanation({
    required TagCandidateStatus status,
    required List<TagScoreContribution> contributions,
    required int? bestOrderedTagRank,
    required List<String> orderedTags,
  }) {
    if (status == TagCandidateStatus.untagged) {
      return 'untagged; kept in feed without tag scoring';
    }
    if (contributions.isEmpty) {
      if (bestOrderedTagRank != null &&
          bestOrderedTagRank >= 0 &&
          bestOrderedTagRank < orderedTags.length) {
        return 'cold-start/tie-break by ordered tag: ${orderedTags[bestOrderedTagRank]}';
      }
      return 'no scored tags; neutral';
    }
    final parts = <String>[];
    final shown = contributions.length > 3 ? 3 : contributions.length;
    for (var i = 0; i < shown; i++) {
      final c = contributions[i];
      final sign = c.score >= 0.0 ? '+' : '';
      parts.add('${c.displayTag}($sign${c.score.toStringAsFixed(3)})');
    }
    if (contributions.length > shown) {
      parts.add('+${contributions.length - shown} more');
    }
    return parts.join(', ');
  }
}

class _ExplicitEntry {
  final TagFeedbackVote vote;
  final List<String> tags;
  final DateTime? timestamp;
  final int inputIndex;

  const _ExplicitEntry({
    required this.vote,
    required this.tags,
    required this.timestamp,
    required this.inputIndex,
  });
}

class _ImplicitEntry {
  final double strength;
  final List<String> tags;
  final DateTime? latestViewedAt;
  final int inputIndex;

  const _ImplicitEntry({
    required this.strength,
    required this.tags,
    required this.latestViewedAt,
    required this.inputIndex,
  });
}

class _MergedCandidate {
  final int workId;
  final int inputIndex;
  final List<String> canonicalTags = <String>[];
  final Set<String> seenTags = <String>{};

  _MergedCandidate({required this.workId, required this.inputIndex});
}
