// Shared strict local feed gate for recommendation ranking, session reranks,
// and Stage-2 detail enrichment.

import 'package:wnacg/lab/discover/discover_filter.dart'
    show DiscoverDetailMetadata;

import 'discover_exclusion_bridge.dart';
import 'tag_engine.dart';

/// Default minimum known page count for recommended works.
///
/// Works whose page count is unknown (`null` or `<= 0`) are NOT rejected here;
/// only works with a known positive page count strictly below this threshold
/// are filtered out as ultra-short / low-quality candidates.
const int defaultWideMinPageCount = 4;

/// Returns `true` when a recommendation candidate passes all strict local feed
/// quality and exclusion gates:
/// 1. Positive work ID not present in [excludedIds] or [hardExcludedIds].
/// 2. No tag in [tags] (canonicalized via [profile.tagKey]) is present in
///    [profile.excludedTags].
/// 3. Strictly positive [score] (`score > 0.0`) unless [requirePositiveScore]
///    is explicitly set to `false`.
/// 4. Known [pageCount] (if positive) is at least [minPageCount].
/// 5. Not excluded by active bridged Discover rules ([discoverExclusions]),
///    respecting `DiscoverRuleTarget` and `DiscoverRuleKind.keepException`.
bool passesStrictWideFeedGate({
  required int workId,
  required double score,
  required Iterable<String> tags,
  required TagPreferenceProfile profile,
  Set<int> excludedIds = const <int>{},
  Set<int> hardExcludedIds = const <int>{},
  int? pageCount,
  int minPageCount = defaultWideMinPageCount,
  bool requirePositiveScore = true,
  String? title,
  BridgedDiscoverExclusions? discoverExclusions,
  DiscoverDetailMetadata? discoverMetadata,
}) {
  if (workId <= 0) {
    return false;
  }
  if (hardExcludedIds.contains(workId) || excludedIds.contains(workId)) {
    return false;
  }
  if (requirePositiveScore && !(score > 0.0)) {
    return false;
  }
  if (profile.excludedTags.isNotEmpty) {
    for (final rawTag in tags) {
      final key = profile.tagKey(rawTag);
      if (key.isNotEmpty && profile.excludedTags.contains(key)) {
        return false;
      }
    }
  }
  if (discoverExclusions != null &&
      discoverExclusions.hasExclusions &&
      discoverExclusions.isExcluded(
        workId: workId,
        title: title ?? '',
        knownTags: tags,
        detailMetadata: discoverMetadata,
      )) {
    return false;
  }
  if (minPageCount > 0 &&
      pageCount != null &&
      pageCount > 0 &&
      pageCount < minPageCount) {
    return false;
  }
  return true;
}

/// Resolves the best known positive page count for [workId] from
/// [resolvedPageCountById] first, then falling back to [comicPageCount].
int? resolveCandidatePageCount(
  int workId, {
  Map<int, int> resolvedPageCountById = const <int, int>{},
  int? comicPageCount,
}) {
  final resolved = resolvedPageCountById[workId];
  if (resolved != null && resolved > 0) {
    return resolved;
  }
  if (comicPageCount != null && comicPageCount > 0) {
    return comicPageCount;
  }
  return null;
}
