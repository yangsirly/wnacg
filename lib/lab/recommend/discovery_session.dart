// Bounded on-demand tag discovery session helpers for wnacg Lab.
//
// Attribution:
// - Original independent Dart implementation with zero new dependencies.
// - Conceptual inspiration for personalized tag-page discovery acknowledges
//   HongShi2333/jmcomic-next @ 50428f13efd23e359897972442afb0ebdd0c7dfd
//   (GPL-3.0) as read-only reference; no upstream source code was copied.

import 'dart:math' as math;

import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/discover/discover_filter.dart'
    show DiscoverDetailMetadata;

import 'discover_exclusion_bridge.dart';
import 'discovery_mixer.dart';
import 'recommend_controller.dart';
import 'recommend_request_governor.dart'
    show
        RecommendGovernorCancelledException,
        RecommendGovernorCircuitOpenException,
        RecommendRequestGovernor;
import 'tag_engine.dart';

/// Maximum number of positive profile tags selected for one discovery batch.
const int maxDiscoverySelectedTags = 3;

/// Maximum number of candidate positive tags displayed as editable chips.
const int maxDiscoveryCandidateTags = 12;

/// Maximum number of already-fetched picks revealed per explicit action.
const int discoveryBatchLimit = 30;

/// Hard upper bound on pages fetched per tag within a single discovery session.
const int maxDiscoveryPagesPerTag = 5;

/// Stop requesting more pages once this many picks have been retained.
/// The final fetched batch is kept in full and revealed in bounded chunks.
const int maxDiscoverySessionPicks = 150;

/// Fetches one explicit WNACG tag page (`methods.fetchComic("tag", tag, page)`).
typedef DiscoveryTagPageLoader =
    Future<FetchComicResult> Function(String tag, int page);

/// Per-tag pagination and recovery state within a discovery session.
enum DiscoveryTagStatus { idle, ready, exhausted, failed }

/// Tracks pagination and retry state for one queried tag.
class DiscoveryTagCursor {
  final String tag;
  final DiscoveryTagStatus status;
  final int lastLoadedPage;
  final int? maxPage;
  final int? failedPage;

  const DiscoveryTagCursor({
    required this.tag,
    this.status = DiscoveryTagStatus.idle,
    this.lastLoadedPage = 0,
    this.maxPage,
    this.failedPage,
  });

  bool get canRetry =>
      status == DiscoveryTagStatus.failed && failedPage != null;

  bool get hasMore {
    if (status == DiscoveryTagStatus.exhausted ||
        status == DiscoveryTagStatus.failed) {
      return false;
    }
    if (lastLoadedPage >= maxDiscoveryPagesPerTag) {
      return false;
    }
    if (lastLoadedPage == 0) {
      return true;
    }
    return maxPage != null && lastLoadedPage < maxPage!;
  }

  int get nextPage => lastLoadedPage + 1;

  int get retryPage => failedPage ?? (lastLoadedPage + 1);
}

/// Settled result for one tag-page request inside a bounded batch.
class DiscoveryTagFetchOutcome {
  final String tag;
  final int page;
  final FetchComicResult? result;
  final Object? error;

  const DiscoveryTagFetchOutcome({
    required this.tag,
    required this.page,
    this.result,
    this.error,
  });

  bool get succeeded => error == null && result != null;
}

/// Summary of the most recent completed batch request.
class DiscoveryBatchSummary {
  final int requestedTagCount;
  final int succeededTagCount;
  final int failedTagCount;
  final int rawComicCount;
  final int addedPickCount;
  final bool replacedPrevious;
  final bool keptPreviousOnFailure;

  const DiscoveryBatchSummary({
    required this.requestedTagCount,
    required this.succeededTagCount,
    required this.failedTagCount,
    required this.rawComicCount,
    required this.addedPickCount,
    required this.replacedPrevious,
    required this.keptPreviousOnFailure,
  });

  bool get allFailed => requestedTagCount > 0 && succeededTagCount == 0;

  bool get allSucceededNoRawComics =>
      succeededTagCount > 0 && failedTagCount == 0 && rawComicCount == 0;

  bool get allFilteredOut =>
      succeededTagCount > 0 && rawComicCount > 0 && addedPickCount == 0;
}

/// Immutable in-memory state of an explicit tag-discovery session.
class DiscoverySessionState {
  final List<String> activeTags;
  final Map<String, DiscoveryTagCursor> tagCursors;
  final List<DiscoveryPick> picks;
  final List<DiscoveryPick> pendingPicks;
  final Set<int> shownIds;
  final List<String> failedFreshTags;
  final DiscoveryBatchSummary? lastSummary;
  final bool hasSearched;

  const DiscoverySessionState({
    this.activeTags = const <String>[],
    this.tagCursors = const <String, DiscoveryTagCursor>{},
    this.picks = const <DiscoveryPick>[],
    this.pendingPicks = const <DiscoveryPick>[],
    this.shownIds = const <int>{},
    this.failedFreshTags = const <String>[],
    this.lastSummary,
    this.hasSearched = false,
  });

  static const DiscoverySessionState empty = DiscoverySessionState();

  bool get hasResults => picks.isNotEmpty;

  bool get hasBufferedPicks => pendingPicks.isNotEmpty;

  int get totalPickCount => picks.length + pendingPicks.length;

  List<String> get failedActiveTags => List<String>.unmodifiable(<String>[
    for (final tag in activeTags)
      if (tagCursors[tag]?.canRetry ?? false) tag,
  ]);

  List<String> get nextBatchTags => List<String>.unmodifiable(<String>[
    for (final tag in activeTags)
      if (tagCursors[tag]?.hasMore ?? false) tag,
  ]);

  bool get reachedSessionCap =>
      !hasBufferedPicks &&
      nextBatchTags.isNotEmpty &&
      totalPickCount >= maxDiscoverySessionPicks;

  bool get canLoadNextBatch =>
      hasBufferedPicks ||
      (nextBatchTags.isNotEmpty && totalPickCount < maxDiscoverySessionPicks);

  bool get hasAnyFailure =>
      failedFreshTags.isNotEmpty || failedActiveTags.isNotEmpty;

  bool get isExhausted =>
      hasSearched &&
      !hasBufferedPicks &&
      nextBatchTags.isEmpty &&
      failedActiveTags.isEmpty &&
      failedFreshTags.isEmpty;

  /// Restores a previously dismissed [pick] at [index] (clamped to bounds)
  /// if it is not already present in [picks].
  DiscoverySessionState restorePickAt(DiscoveryPick pick, int index) {
    final id = pick.comic.id;
    if (id <= 0 || picks.any((existing) => existing.comic.id == id)) {
      return this;
    }
    final nextPicks = List<DiscoveryPick>.of(picks);
    final insertAt = index.clamp(0, nextPicks.length);
    nextPicks.insert(insertAt, pick);
    return DiscoverySessionState(
      activeTags: activeTags,
      tagCursors: tagCursors,
      picks: List<DiscoveryPick>.unmodifiable(nextPicks),
      pendingPicks: pendingPicks,
      shownIds: Set<int>.unmodifiable(<int>{...shownIds, id}),
      hasSearched: hasSearched,
      failedFreshTags: failedFreshTags,
      lastSummary: lastSummary,
    );
  }

  /// Removes any displayed or buffered picks whose IDs entered [excludedIds].
  DiscoverySessionState withoutExcludedIds(Set<int> excludedIds) {
    if ((picks.isEmpty && pendingPicks.isEmpty) || excludedIds.isEmpty) {
      return this;
    }
    var changed = false;
    final keptPicks = <DiscoveryPick>[];
    for (final pick in picks) {
      if (excludedIds.contains(pick.comic.id)) {
        changed = true;
      } else {
        keptPicks.add(pick);
      }
    }
    final keptPending = <DiscoveryPick>[];
    for (final pick in pendingPicks) {
      if (excludedIds.contains(pick.comic.id)) {
        changed = true;
      } else {
        keptPending.add(pick);
      }
    }
    if (!changed) {
      return this;
    }
    return DiscoverySessionState(
      activeTags: activeTags,
      tagCursors: tagCursors,
      picks: List<DiscoveryPick>.unmodifiable(keptPicks),
      pendingPicks: List<DiscoveryPick>.unmodifiable(keptPending),
      shownIds: shownIds,
      failedFreshTags: failedFreshTags,
      lastSummary: lastSummary,
      hasSearched: hasSearched,
    );
  }
}

/// Builds a bounded, deduplicated list of positive profile tags for chip editing.
List<String> buildDiscoveryCandidateTags(
  TagPreferenceProfile profile, {
  int limit = maxDiscoveryCandidateTags,
  Map<String, int>? tagMaxPages,
}) {
  if (limit <= 0) {
    return const <String>[];
  }
  final candidates = <String>[];
  final seen = <String>{};

  void addTags(Iterable<String> rawTags) {
    for (final raw in rawTags) {
      if (candidates.length >= limit) {
        return;
      }
      final trimmed = raw.trim();
      if (trimmed.isEmpty || profile.isExcluded(trimmed)) {
        continue;
      }
      final key = profile.tagKey(trimmed);
      if (key.isEmpty || !seen.add(key)) {
        continue;
      }
      candidates.add(trimmed);
    }
  }

  addTags(
    suggestedDiscoveryTags(
      profile,
      limit: maxDiscoverySelectedTags,
      tagMaxPages: tagMaxPages,
    ),
  );
  if (candidates.length < limit) {
    addTags(
      suggestedDiscoveryTags(profile, limit: limit, tagMaxPages: tagMaxPages),
    );
  }
  if (candidates.length < limit) {
    addTags(profile.topPositiveTags(limit: limit).map((t) => t.displayTag));
  }
  return List<String>.unmodifiable(candidates);
}

/// Computes the initial pre-selected subset of suggested tags (max 3).
List<String> initialSelectedDiscoveryTags(
  TagPreferenceProfile profile,
  List<String> candidates, {
  Map<String, int>? tagMaxPages,
}) {
  final byKey = <String, String>{
    for (final tag in candidates) profile.tagKey(tag): tag,
  };
  final selected = <String>[];
  final seen = <String>{};
  for (final raw in suggestedDiscoveryTags(
    profile,
    limit: maxDiscoverySelectedTags,
    tagMaxPages: tagMaxPages,
  )) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty || profile.isExcluded(trimmed)) {
      continue;
    }
    final key = profile.tagKey(trimmed);
    if (key.isEmpty || !seen.add(key)) {
      continue;
    }
    selected.add(byKey[key] ?? trimmed);
    if (selected.length >= maxDiscoverySelectedTags) {
      break;
    }
  }
  return List<String>.unmodifiable(selected);
}

/// Reconciles previously selected tags against a safely refreshed [profile]
/// and its [candidates], mapping each surviving selection to the current
/// site's raw observed spelling via `profile.tagKey`.
({List<String> candidates, List<String> selected}) reconcileDiscoverySelection({
  required TagPreferenceProfile profile,
  required List<String> candidates,
  required List<String> previousSelected,
}) {
  final candidateByKey = <String, String>{};
  for (final tag in candidates) {
    final key = profile.tagKey(tag);
    if (key.isNotEmpty) {
      candidateByKey.putIfAbsent(key, () => tag);
    }
  }
  final merged = List<String>.of(candidates);
  final keptSelected = <String>[];
  final selectedKeys = <String>{};
  for (final tag in previousSelected) {
    final key = profile.tagKey(tag);
    if (key.isEmpty || profile.isExcluded(tag) || !selectedKeys.add(key)) {
      continue;
    }
    final observed = profile.tagLabel(tag).trim();
    final resolved =
        candidateByKey[key] ?? (observed.isNotEmpty ? observed : tag.trim());
    if (resolved.isEmpty) {
      continue;
    }
    keptSelected.add(resolved);
    if (!candidateByKey.containsKey(key)) {
      candidateByKey[key] = resolved;
      merged.add(resolved);
    }
  }
  return (
    candidates: List<String>.unmodifiable(merged),
    selected: List<String>.unmodifiable(keptSelected),
  );
}

/// Collects work IDs that must remain unconditionally excluded even when the
/// user previously opened the work's detail page during the session (explicit
/// dislikes and engine-excluded works).
Set<int> collectHardExcludedWorkIds(RecommendViewSnapshot snapshot) {
  final ids = <int>{};
  for (final entry in snapshot.stored.feedback.entries) {
    if (entry.key > 0 && entry.value.vote == TagFeedbackVote.dislike) {
      ids.add(entry.key);
    }
  }
  final rankingExcluded = snapshot.ranking?.excludedWorkIds;
  if (rankingExcluded != null) {
    for (final id in rankingExcluded) {
      if (id > 0) {
        ids.add(id);
      }
    }
  }
  return Set<int>.unmodifiable(ids);
}

/// Collects all known local, feedback, negative, and folder-snapshot work IDs
/// that should be excluded from newly discovered results.
Set<int> collectKnownExcludedWorkIds(RecommendViewSnapshot snapshot) {
  final ids = <int>{};
  void addAll(Iterable<int>? source) {
    if (source == null) return;
    for (final id in source) {
      if (id > 0) {
        ids.add(id);
      }
    }
  }

  addAll(snapshot.dataset?.taggedById.keys);
  addAll(snapshot.dataset?.knownWorkIds);
  addAll(snapshot.stored.feedback.keys);
  addAll(snapshot.stored.folderSnapshot?.taggedWorkIds);
  addAll(snapshot.stored.folderSnapshot?.untaggedWorkIds);
  addAll(snapshot.ranking?.excludedWorkIds);
  addAll(snapshot.ranking?.profile.resolvedWorkSources.keys);
  return Set<int>.unmodifiable(ids);
}

/// Deterministic fingerprint of preference profile state for stale invalidation.
/// Always includes the active style ID so equal profiles across distinct styles
/// still invalidate style-scoped discovery state.
String buildDiscoveryProfileFingerprint(RecommendViewSnapshot snapshot) {
  final styleId = snapshot.stored.activeStyleId;
  final profile = snapshot.ranking?.profile;
  if (!snapshot.isEnabled) {
    return 'disabled|style:$styleId';
  }
  if (profile == null) {
    return 'enabled|style:$styleId|no-profile';
  }
  final buffer = StringBuffer('enabled|style:');
  buffer
    ..write(styleId)
    ..write('|');
  final excluded = profile.excludedTags.toList()..sort();
  buffer
    ..write('exc:')
    ..write(excluded.join(','))
    ..write('|ord:');
  for (final key in profile.orderedTags) {
    buffer
      ..write(key)
      ..write('=')
      ..write(profile.tagLabel(key))
      ..write(',');
  }
  buffer.write('|aff:');
  final keys = profile.tagAffinities.keys.toList()..sort();
  for (final key in keys) {
    final affinity = profile.tagAffinities[key];
    final score = affinity?.score ?? 0.0;
    final label = affinity?.displayTag ?? profile.tagLabel(key);
    buffer
      ..write(key)
      ..write('=')
      ..write(score.toStringAsFixed(6))
      ..write(':')
      ..write(label)
      ..write(';');
  }
  return buffer.toString();
}

/// Executes a bounded batch (at most [maxDiscoverySelectedTags] requests) where
/// each tag settles independently so partial failures never discard sibling
/// results.
///
/// When [governor] is supplied, requests execute strictly sequentially under
/// the shared origin-scoped governor and circuit breaker.
Future<List<DiscoveryTagFetchOutcome>> fetchDiscoveryTagBatch(
  List<({String tag, int page})> requests,
  DiscoveryTagPageLoader loader, {
  RecommendRequestGovernor? governor,
  String? origin,
  bool Function()? isCurrent,
}) async {
  final bounded = requests
      .where((req) => req.tag.trim().isNotEmpty && req.page >= 1)
      .take(maxDiscoverySelectedTags)
      .toList(growable: false);
  if (bounded.isEmpty) {
    return const <DiscoveryTagFetchOutcome>[];
  }
  if (governor != null) {
    final outcomes = <DiscoveryTagFetchOutcome>[];
    final resolvedOrigin = origin ?? '';
    for (final req in bounded) {
      if (isCurrent != null && !isCurrent()) {
        break;
      }
      try {
        final result = await governor.run(
          origin: resolvedOrigin,
          action: () => loader(req.tag, req.page),
          isCurrent: isCurrent,
        );
        outcomes.add(
          DiscoveryTagFetchOutcome(
            tag: req.tag,
            page: req.page,
            result: result,
          ),
        );
      } on RecommendGovernorCancelledException {
        break;
      } on RecommendGovernorCircuitOpenException catch (error) {
        outcomes.add(
          DiscoveryTagFetchOutcome(tag: req.tag, page: req.page, error: error),
        );
        break;
      } catch (error) {
        outcomes.add(
          DiscoveryTagFetchOutcome(tag: req.tag, page: req.page, error: error),
        );
      }
    }
    return outcomes;
  }
  return Future.wait<DiscoveryTagFetchOutcome>(
    bounded.map((req) async {
      try {
        final result = await loader(req.tag, req.page);
        return DiscoveryTagFetchOutcome(
          tag: req.tag,
          page: req.page,
          result: result,
        );
      } catch (error) {
        return DiscoveryTagFetchOutcome(
          tag: req.tag,
          page: req.page,
          error: error,
        );
      }
    }),
  );
}

/// Computes the default bounded per-primary-tag cap for a manual discovery
/// batch so one dominant tag cannot fill most of the batch while still
/// relaxing naturally when only 1–2 positive tags exist.
int defaultManualDiscoveryMaxPerTag(int candidateCount) {
  final effective = candidateCount < discoveryBatchLimit
      ? candidateCount
      : discoveryBatchLimit;
  if (effective <= 0) {
    return 0;
  }
  return math.max(2, (effective + 2) ~/ 3);
}

/// Deterministically interleaves front (newer) and back (older) entries within
/// a single tag page so same-tag ties do not collapse strictly newest-to-oldest.
///
/// Uses observed [ComicSimple.listedDate] when at least two distinct calendar
/// dates are present, otherwise uses the page listing order. Never infers
/// relevance from titles or unverified tags.
List<ComicSimple> interleaveTagPageComics(List<ComicSimple> comics) {
  if (comics.length <= 2) {
    return comics;
  }
  final indexed = <({ComicSimple comic, int index, DateTime? day})>[];
  final distinctDays = <DateTime>{};
  for (var i = 0; i < comics.length; i++) {
    final comic = comics[i];
    final raw = comic.listedDate;
    final day = raw == null
        ? null
        : DateTime.utc(raw.toUtc().year, raw.toUtc().month, raw.toUtc().day);
    if (day != null) {
      distinctDays.add(day);
    }
    indexed.add((comic: comic, index: i, day: day));
  }
  if (distinctDays.length >= 2) {
    indexed.sort((a, b) {
      if (a.day != null && b.day != null) {
        final byDay = b.day!.compareTo(a.day!);
        if (byDay != 0) {
          return byDay;
        }
      } else if (a.day != null) {
        return -1;
      } else if (b.day != null) {
        return 1;
      }
      return a.index.compareTo(b.index);
    });
  }
  final n = indexed.length;
  final firstEnd = (n + 2) ~/ 3;
  final secondEnd = firstEnd + ((n - firstEnd + 1) ~/ 2);
  final newest = indexed.sublist(0, firstEnd);
  final middle = indexed.sublist(firstEnd, secondEnd);
  final oldest = indexed.sublist(secondEnd);
  final buckets = <List<({ComicSimple comic, int index, DateTime? day})>>[
    newest,
    oldest,
    middle,
  ];
  final interleaved = <ComicSimple>[];
  var maxLen = 0;
  for (final bucket in buckets) {
    if (bucket.length > maxLen) {
      maxLen = bucket.length;
    }
  }
  for (var i = 0; i < maxLen; i++) {
    for (final bucket in buckets) {
      if (i < bucket.length) {
        interleaved.add(bucket[i].comic);
      }
    }
  }
  return List<ComicSimple>.unmodifiable(interleaved);
}

/// Applies settled batch outcomes to [current], mixing via [mixDiscovery],
/// deduplicating against [excludedIds] and prior `shownIds`, and keeping
/// previous results intact whenever a batch fails completely.
DiscoverySessionState applyDiscoveryBatchOutcomes({
  required DiscoverySessionState current,
  required TagPreferenceProfile profile,
  required Set<int> excludedIds,
  required List<String> requestedTags,
  required List<DiscoveryTagFetchOutcome> outcomes,
  required bool isFreshSearch,
  Set<int> priorSeenIds = const <int>{},
  Set<int> explicitlySelectedIds = const <int>{},
  Set<int> hardExcludedIds = const <int>{},
  int? maxPerTag,
  bool applyTagRarity = true,
  BridgedDiscoverExclusions? discoverExclusions,
  DiscoverDetailMetadata? Function(int workId)? discoverMetadataLookup,
}) {
  final byTag = <String, List<ComicSimple>>{};
  var succeededCount = 0;
  var failedCount = 0;
  var rawComicCount = 0;

  for (final outcome in outcomes) {
    if (outcome.succeeded) {
      succeededCount++;
      final res = outcome.result!;
      final clampedBack =
          res.currentPage >= 1 && res.currentPage < outcome.page;
      if (!clampedBack) {
        final comics = res.comics;
        rawComicCount += comics.length;
        byTag[outcome.tag] = comics;
      }
    } else {
      failedCount++;
    }
  }

  if (succeededCount == 0) {
    final hasPreviousPicks = current.hasResults || current.hasBufferedPicks;
    if (isFreshSearch && hasPreviousPicks) {
      return DiscoverySessionState(
        activeTags: current.activeTags,
        tagCursors: current.tagCursors,
        picks: current.picks,
        pendingPicks: current.pendingPicks,
        shownIds: current.shownIds,
        failedFreshTags: List<String>.unmodifiable(requestedTags),
        hasSearched: current.hasSearched,
        lastSummary: DiscoveryBatchSummary(
          requestedTagCount: outcomes.length,
          succeededTagCount: 0,
          failedTagCount: failedCount,
          rawComicCount: 0,
          addedPickCount: 0,
          replacedPrevious: false,
          keptPreviousOnFailure: true,
        ),
      );
    }

    final nextActiveTags = isFreshSearch ? requestedTags : current.activeTags;
    final nextCursors = isFreshSearch
        ? <String, DiscoveryTagCursor>{}
        : Map<String, DiscoveryTagCursor>.of(current.tagCursors);
    for (final outcome in outcomes) {
      final prev = isFreshSearch ? null : nextCursors[outcome.tag];
      nextCursors[outcome.tag] = DiscoveryTagCursor(
        tag: outcome.tag,
        status: DiscoveryTagStatus.failed,
        lastLoadedPage: prev?.lastLoadedPage ?? 0,
        maxPage: prev?.maxPage,
        failedPage: outcome.page,
      );
    }
    return DiscoverySessionState(
      activeTags: List<String>.unmodifiable(nextActiveTags),
      tagCursors: Map<String, DiscoveryTagCursor>.unmodifiable(nextCursors),
      picks: current.picks,
      pendingPicks: current.pendingPicks,
      shownIds: current.shownIds,
      failedFreshTags: const <String>[],
      hasSearched: true,
      lastSummary: DiscoveryBatchSummary(
        requestedTagCount: outcomes.length,
        succeededTagCount: 0,
        failedTagCount: failedCount,
        rawComicCount: 0,
        addedPickCount: 0,
        replacedPrevious: false,
        keptPreviousOnFailure: hasPreviousPicks,
      ),
    );
  }

  final nextActiveTags = isFreshSearch ? requestedTags : current.activeTags;
  final nextCursors = isFreshSearch
      ? <String, DiscoveryTagCursor>{}
      : Map<String, DiscoveryTagCursor>.of(current.tagCursors);
  final nextPicks = isFreshSearch
      ? <DiscoveryPick>[]
      : List<DiscoveryPick>.of(current.picks);
  final nextShownIds = isFreshSearch ? <int>{} : Set<int>.of(current.shownIds);
  final visibleIds = <int>{};
  if (!isFreshSearch) {
    for (final pick in nextPicks) {
      final id = pick.comic.id;
      if (id > 0) {
        visibleIds.add(id);
        nextShownIds.add(id);
      }
    }
  }
  final nextPendingPicks = <DiscoveryPick>[];
  if (!isFreshSearch) {
    final seenPendingIds = <int>{};
    for (final pick in current.pendingPicks) {
      final id = pick.comic.id;
      if (id <= 0 ||
          excludedIds.contains(id) ||
          visibleIds.contains(id) ||
          !seenPendingIds.add(id)) {
        continue;
      }
      nextShownIds.add(id);
      nextPendingPicks.add(pick);
    }
  }

  for (final outcome in outcomes) {
    if (outcome.succeeded) {
      final res = outcome.result!;
      final prevLoaded = isFreshSearch
          ? 0
          : (nextCursors[outcome.tag]?.lastLoadedPage ?? 0);
      final clampedBack =
          res.currentPage >= 1 && res.currentPage < outcome.page;
      final loadedPage = clampedBack
          ? (prevLoaded > outcome.page ? prevLoaded : outcome.page)
          : (res.currentPage > outcome.page ? res.currentPage : outcome.page);
      final effectiveMaxPage = res.maxPage >= loadedPage
          ? res.maxPage
          : loadedPage;
      final exhausted =
          clampedBack ||
          res.comics.isEmpty ||
          loadedPage >= effectiveMaxPage ||
          loadedPage >= maxDiscoveryPagesPerTag;
      nextCursors[outcome.tag] = DiscoveryTagCursor(
        tag: outcome.tag,
        status: exhausted
            ? DiscoveryTagStatus.exhausted
            : DiscoveryTagStatus.ready,
        lastLoadedPage: loadedPage,
        maxPage: effectiveMaxPage,
        failedPage: null,
      );
    } else {
      final prev = isFreshSearch ? null : nextCursors[outcome.tag];
      nextCursors[outcome.tag] = DiscoveryTagCursor(
        tag: outcome.tag,
        status: DiscoveryTagStatus.failed,
        lastLoadedPage: prev?.lastLoadedPage ?? 0,
        maxPage: prev?.maxPage,
        failedPage: outcome.page,
      );
    }
  }

  // The session threshold limits future requests, not already-fetched results.
  // Keep the complete final batch instead of advancing cursors past lost picks.
  // Hard exclusions (explicit dislike, excluded tags, dismissed) always win
  // over detail-open click exemptions.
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
  final effectiveMaxPerTag = (maxPerTag != null && maxPerTag > 0)
      ? maxPerTag
      : defaultManualDiscoveryMaxPerTag(rawComicCount);
  final interleavedByTag = <String, List<ComicSimple>>{
    for (final entry in byTag.entries)
      entry.key: interleaveTagPageComics(entry.value),
  };
  final tagMaxPages = <String, int>{
    for (final tag in byTag.keys)
      if ((nextCursors[tag]?.maxPage ?? 0) > 1) tag: nextCursors[tag]!.maxPage!,
  };
  final mixed = mixDiscovery(
    profile: profile,
    byTag: interleavedByTag,
    excludedIds: effectiveExcluded,
    seenIds: nextShownIds,
    limit: rawComicCount,
    maxPerTag: effectiveMaxPerTag > 0 ? effectiveMaxPerTag : null,
    applyTagRarity: applyTagRarity,
    tagMaxPages: tagMaxPages.isEmpty ? null : tagMaxPages,
    priorPicks: isFreshSearch
        ? const <DiscoveryPick>[]
        : <DiscoveryPick>[...current.picks, ...current.pendingPicks],
  );
  final orderedMixed = _demotePriorSeenByTier(
    mixed,
    priorSeenIds: priorSeenIds,
    explicitlySelectedIds: effectiveSelected,
  );

  final addedPicks = <DiscoveryPick>[];
  for (final pick in orderedMixed) {
    final id = pick.comic.id;
    if (id <= 0 ||
        effectiveExcluded.contains(id) ||
        nextShownIds.contains(id)) {
      continue;
    }
    if (discoverExclusions != null &&
        discoverExclusions.hasExclusions &&
        discoverExclusions.isComicExcluded(
          pick.comic,
          knownTags: pick.matchedTags,
          detailMetadata: discoverMetadataLookup?.call(id),
        )) {
      continue;
    }
    nextShownIds.add(id);
    addedPicks.add(pick);
  }

  // Reveal at most one bounded render chunk from this batch while preserving
  // any earlier buffered picks for explicit offline load-more.
  final revealTake = _revealCount(pendingCount: addedPicks.length);
  if (revealTake > 0) {
    nextPicks.addAll(addedPicks.sublist(0, revealTake));
  }
  if (revealTake < addedPicks.length) {
    nextPendingPicks.addAll(addedPicks.sublist(revealTake));
  }

  return DiscoverySessionState(
    activeTags: List<String>.unmodifiable(nextActiveTags),
    tagCursors: Map<String, DiscoveryTagCursor>.unmodifiable(nextCursors),
    picks: List<DiscoveryPick>.unmodifiable(nextPicks),
    pendingPicks: List<DiscoveryPick>.unmodifiable(nextPendingPicks),
    shownIds: Set<int>.unmodifiable(nextShownIds),
    failedFreshTags: const <String>[],
    hasSearched: true,
    lastSummary: DiscoveryBatchSummary(
      requestedTagCount: outcomes.length,
      succeededTagCount: succeededCount,
      failedTagCount: failedCount,
      rawComicCount: rawComicCount,
      addedPickCount: addedPicks.length,
      replacedPrevious: isFreshSearch,
      keptPreviousOnFailure: false,
    ),
  );
}

/// Exposes the next bounded chunk of already-fetched buffered picks without
/// any network request, filtering out IDs known/excluded since the fetch.
DiscoverySessionState revealBufferedDiscoveryPicks({
  required DiscoverySessionState current,
  required Set<int> excludedIds,
  int chunkSize = discoveryBatchLimit,
  BridgedDiscoverExclusions? discoverExclusions,
  DiscoverDetailMetadata? Function(int workId)? discoverMetadataLookup,
}) {
  if (!current.hasBufferedPicks) {
    return current;
  }
  final eligiblePending = <DiscoveryPick>[];
  var filteredAny = false;
  for (final pick in current.pendingPicks) {
    final id = pick.comic.id;
    final excludedByDiscover =
        discoverExclusions != null &&
        discoverExclusions.hasExclusions &&
        discoverExclusions.isComicExcluded(
          pick.comic,
          knownTags: pick.matchedTags,
          detailMetadata: discoverMetadataLookup?.call(id),
        );
    if (id <= 0 || excludedIds.contains(id) || excludedByDiscover) {
      filteredAny = true;
    } else {
      eligiblePending.add(pick);
    }
  }
  final revealTake = _revealCount(
    pendingCount: eligiblePending.length,
    chunkSize: chunkSize,
  );
  if (revealTake <= 0) {
    if (!filteredAny) {
      return current;
    }
    return DiscoverySessionState(
      activeTags: current.activeTags,
      tagCursors: current.tagCursors,
      picks: current.picks,
      pendingPicks: List<DiscoveryPick>.unmodifiable(eligiblePending),
      shownIds: current.shownIds,
      failedFreshTags: current.failedFreshTags,
      lastSummary: current.lastSummary,
      hasSearched: current.hasSearched,
    );
  }
  final nextPicks = List<DiscoveryPick>.of(current.picks)
    ..addAll(eligiblePending.sublist(0, revealTake));
  final nextPending = eligiblePending.sublist(revealTake);
  return DiscoverySessionState(
    activeTags: current.activeTags,
    tagCursors: current.tagCursors,
    picks: List<DiscoveryPick>.unmodifiable(nextPicks),
    pendingPicks: List<DiscoveryPick>.unmodifiable(nextPending),
    shownIds: current.shownIds,
    failedFreshTags: current.failedFreshTags,
    lastSummary: DiscoveryBatchSummary(
      requestedTagCount: 0,
      succeededTagCount: 0,
      failedTagCount: 0,
      rawComicCount: 0,
      addedPickCount: revealTake,
      replacedPrevious: false,
      keptPreviousOnFailure: false,
    ),
    hasSearched: current.hasSearched,
  );
}

int _revealCount({
  required int pendingCount,
  int chunkSize = discoveryBatchLimit,
}) {
  if (pendingCount <= 0 || chunkSize <= 0) {
    return 0;
  }
  return pendingCount < chunkSize ? pendingCount : chunkSize;
}

List<DiscoveryPick> _demotePriorSeenByTier(
  List<DiscoveryPick> picks, {
  required Set<int> priorSeenIds,
  required Set<int> explicitlySelectedIds,
}) {
  if (picks.length <= 1 || priorSeenIds.isEmpty) {
    return picks;
  }
  final unseenPos = <DiscoveryPick>[];
  final seenPos = <DiscoveryPick>[];
  final unseenNeu = <DiscoveryPick>[];
  final seenNeu = <DiscoveryPick>[];
  final unseenNeg = <DiscoveryPick>[];
  final seenNeg = <DiscoveryPick>[];

  for (final pick in picks) {
    final id = pick.comic.id;
    final isPriorSeen =
        priorSeenIds.contains(id) && !explicitlySelectedIds.contains(id);
    if (pick.score > 0.0) {
      (isPriorSeen ? seenPos : unseenPos).add(pick);
    } else if (pick.score == 0.0) {
      (isPriorSeen ? seenNeu : unseenNeu).add(pick);
    } else {
      (isPriorSeen ? seenNeg : unseenNeg).add(pick);
    }
  }

  return <DiscoveryPick>[
    ...unseenPos,
    ...seenPos,
    ...unseenNeu,
    ...seenNeu,
    ...unseenNeg,
    ...seenNeg,
  ];
}

/// Formats a concise match reason using ONLY the matched tags present in
/// [matchedTags], matched watched artists in [matchedCreators], and optional
/// [rankingMetadata] (classic age tier, deep-stratum promotion, and
/// age-adjusted favorite quality); never invents or infers unseen tags.
String formatDiscoveryMatchReason(
  List<String> matchedTags, {
  List<String> matchedCreators = const <String>[],
  TagPreferenceProfile? profile,
  bool detailEnriched = false,
  DiscoveryRankingMetadata? rankingMetadata,
}) {
  final uniqueCreators = <String>[];
  final seenCreators = <String>{};
  for (final raw in matchedCreators) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) continue;
    final key = trimmed.toLowerCase();
    if (!seenCreators.add(key)) continue;
    uniqueCreators.add(trimmed);
  }
  final unique = <String>[];
  final seen = <String>{};
  for (final raw in matchedTags) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) continue;
    final key = profile?.tagKey(trimmed) ?? defaultCanonicalizeTag(trimmed);
    if (key.isEmpty || !seen.add(key)) continue;
    unique.add(trimmed);
  }
  final parts = <String>[];
  if (uniqueCreators.isNotEmpty) {
    final shown = uniqueCreators.take(2).join('、');
    final suffix = uniqueCreators.length > 2 ? ' 等' : '';
    parts.add('关注画师：$shown$suffix');
  }
  if (unique.isNotEmpty) {
    parts.add(
      unique.length == 1
          ? (detailEnriched ? '命中偏好标签：${unique.first}' : '来自标签：${unique.first}')
          : '同时命中 ${unique.length} 个标签：${unique.join('、')}',
    );
  }
  if (rankingMetadata != null) {
    final tierCue = formatDiscoveryClassicTierCue(rankingMetadata);
    if (tierCue != null) {
      parts.add(tierCue);
    }
    if (rankingMetadata.hasFavoriteBoost) {
      final favCount = rankingMetadata.resolvedFavoriteCount;
      parts.add(favCount != null ? '高收藏口碑（$favCount收藏）' : '高收藏口碑');
    }
  }
  if (parts.isEmpty) {
    return detailEnriched ? '详情已核验（暂无正向偏好命中）' : '来自所选标签页';
  }
  return parts.join(' · ');
}

/// Formats a concise classic-tier or deep-stratum cue for [metadata], or
/// `null` when the pick has no classic/deep promotion cue to show.
String? formatDiscoveryClassicTierCue(DiscoveryRankingMetadata metadata) {
  if (metadata.classicAgeTier >= 3) {
    return '经典老作';
  }
  if (metadata.classicAgeTier == 2) {
    return '年度佳作';
  }
  if (metadata.classicAgeTier == 1) {
    return '往期推荐';
  }
  if (metadata.promotedAsDeep) {
    return '深页精选';
  }
  return null;
}
