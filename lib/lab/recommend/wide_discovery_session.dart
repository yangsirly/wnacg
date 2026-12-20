// Bounded in-memory wide-discovery session for wnacg Lab.
//
// Attribution:
// - Original independent Dart implementation with zero new dependencies and no
//   direct network access; all tag-page requests go through the explicit
//   planner/loader handoff on user action.
// - Conceptual inspiration for wider tag interests and deeper-page discovery
//   acknowledges HongShi2333/jmcomic-next @ 50428f13efd23e359897972442afb0ebdd0c7dfd
//   (GPL-3.0) as read-only reference; no upstream source code was copied.

import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/basic/entities.dart';

import 'discovery_mixer.dart';
import 'discovery_session.dart';
import 'folder_analysis_task.dart' show folderAnalysisRetryAfter;
import 'tag_engine.dart';
import 'wide_discovery_plan.dart';
import 'wide_discovery_rank.dart';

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

/// Reason why [WideDiscoverySession.runBudgetedScan] stopped.
enum WideDiscoveryScanStopReason {
  none,
  completed,
  budgetExhausted,
  cancelled,
  rateLimited,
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
  late final Set<int> _profileKnownIds;
  late final List<String> _tags;
  late final WideDiscoveryPlan _plan;
  final Set<int> _hiddenIds = <int>{};
  final Set<int> _displayedIds = <int>{};
  final Set<int> _priorSeenIds = <int>{};
  final Set<int> _explicitlySelectedIds = <int>{};
  // Bounded provenance for currently visible picks only; pending candidates
  // keep their provenance in the bounded _pool placements.
  final Set<int> _displayedDeeperIds = <int>{};
  final List<DiscoveryPick> _picks = <DiscoveryPick>[];
  final Map<int, _WidePoolEntry> _pool = <int, _WidePoolEntry>{};
  bool _loading = false;
  int _sequence = 0;

  WideDiscoverySession({required TagPreferenceProfile profile, int seed = 0})
    : _profile = profile {
    _profileKnownIds = Set<int>.unmodifiable(
      profile.resolvedWorkSources.keys.where((id) => id > 0),
    );
    _tags = List<String>.unmodifiable(_buildWideTags(profile));
    _plan = WideDiscoveryPlan(_tags, seed: seed);
  }

  /// Ordered positive tag labels assigned to the planner (up to 50).
  List<String> get tags => _tags;

  /// Displayed picks in discovery order, capped at 150.
  List<DiscoveryPick> get picks => List<DiscoveryPick>.unmodifiable(_picks);

  /// Current retryable planner failure count.
  int get failedCount => _plan.failedCount;

  /// True while another explicit load can reveal picks or attempt more pages.
  bool get hasMore {
    if (_picks.length >= _wideMaxDisplayed) {
      return false;
    }
    return _plan.canLoadMore || _pool.isNotEmpty;
  }

  /// Number of currently visible picks sourced beyond page 1.
  int get deeperCount =>
      _picks.where((pick) => _displayedDeeperIds.contains(pick.comic.id)).length;

  /// Currently visible pick IDs sourced beyond page 1; page position only.
  Set<int> get deeperIds => Set<int>.unmodifiable(<int>{
    for (final pick in _picks)
      if (_displayedDeeperIds.contains(pick.comic.id)) pick.comic.id,
  });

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
    Set<int> priorSeenIds = const <int>{},
    Set<int> explicitlySelectedIds = const <int>{},
  }) async {
    if (_loading || !isCurrent() || _picks.length >= _wideMaxDisplayed) {
      return;
    }
    _loading = true;
    try {
      _updatePreferenceSets(
        priorSeenIds: priorSeenIds,
        explicitlySelectedIds: explicitlySelectedIds,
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
        );
      } else {
        outcomes = const <DiscoveryTagFetchOutcome>[];
      }

      if (!isCurrent()) {
        return;
      }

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

      _reveal(excludedNow);
    } finally {
      _loading = false;
    }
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
    Duration requestDelay = Duration.zero,
    Duration retryAfterCap = maxWideQualityScanRetryAfter,
    bool waitOnRetryAfter = true,
    Set<int> priorSeenIds = const <int>{},
    Set<int> explicitlySelectedIds = const <int>{},
    void Function(WideDiscoveryScanProgress progress)? onProgress,
  }) async {
    final effectiveBudget = maxRequests <= 0
        ? 0
        : (maxRequests > maxWideQualityScanRequestBudget
              ? maxWideQualityScanRequestBudget
              : maxRequests);
    if (_loading ||
        !isCurrent() ||
        effectiveBudget <= 0 ||
        _picks.length >= _wideMaxDisplayed) {
      final reason = !isCurrent()
          ? WideDiscoveryScanStopReason.cancelled
          : (effectiveBudget <= 0
                ? WideDiscoveryScanStopReason.budgetExhausted
                : WideDiscoveryScanStopReason.completed);
      return WideDiscoveryScanProgress(
        requestsUsed: 0,
        maxRequests: effectiveBudget,
        batchCount: 0,
        addedPickCount: 0,
        failedCount: _plan.failedCount,
        cancelled: !isCurrent(),
        budgetExhausted: effectiveBudget <= 0,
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
    Duration? retryAfterApplied;
    String? lastErrorMessage;
    var stopReason = WideDiscoveryScanStopReason.completed;
    final delay = requestDelay.isNegative ? Duration.zero : requestDelay;
    final safeRetryCap = retryAfterCap.isNegative ? Duration.zero : retryAfterCap;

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
        throw StateError('Wide discovery scan cancelled');
      }
      if (rateLimited) {
        throw StateError('Wide discovery scan paused due to rate limit');
      }
      if (requestsUsed >= effectiveBudget) {
        budgetHit = true;
        throw StateError('Wide discovery scan request budget exhausted');
      }
      if (requestsUsed > 0 && delay > Duration.zero) {
        final ok = await cancellableSleep(delay);
        if (!ok) {
          cancelled = true;
          throw StateError('Wide discovery scan cancelled');
        }
      }
      requestsUsed++;
      try {
        return await loader(tag, page);
      } catch (error) {
        lastErrorMessage = _sanitizeScanError(
          error,
          retryAfterCap: safeRetryCap,
        );
        final serverRetryAfter = folderAnalysisRetryAfter(error);
        final isHttp429 =
            error is site.SiteHttpException && error.statusCode == 429;
        if (isHttp429 || serverRetryAfter != null) {
          rateLimited = true;
          final clamped = _clampRetryAfter(serverRetryAfter, safeRetryCap);
          if (clamped != null) {
            retryAfterApplied = clamped;
          }
          // Do not sleep here: runBudgetedScan stops immediately on rate limit
          // and never retries within the same scan.
          if (!isCurrent()) {
            cancelled = true;
          }
        }
        rethrow;
      }
    }

    bool canContinue() => !cancelled && !budgetHit && !rateLimited && isCurrent();

    try {
      _updatePreferenceSets(
        priorSeenIds: priorSeenIds,
        explicitlySelectedIds: explicitlySelectedIds,
      );
      _pruneExcluded(_effectiveExcluded(excludedIds));
      while (hasMore &&
          requestsUsed < effectiveBudget &&
          !cancelled &&
          !rateLimited) {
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

        if (outcomes.isEmpty || anySucceeded) {
          _reveal(excludedNow);
        }

        final addedNow = _picks.length - picksBefore;
        if (addedNow > 0) {
          addedTotal += addedNow;
        }
        batchCount++;

        final batchReason = rateLimited
            ? WideDiscoveryScanStopReason.rateLimited
            : (cancelled
                  ? WideDiscoveryScanStopReason.cancelled
                  : (outcomes.isNotEmpty && !anySucceeded
                        ? WideDiscoveryScanStopReason.allFailed
                        : (outcomes.isEmpty && addedNow <= 0
                              ? WideDiscoveryScanStopReason.noMoreProgress
                              : (!hasMore
                                    ? WideDiscoveryScanStopReason.completed
                                    : WideDiscoveryScanStopReason
                                          .budgetExhausted))));

        final progress = WideDiscoveryScanProgress(
          requestsUsed: requestsUsed,
          maxRequests: effectiveBudget,
          batchCount: batchCount,
          addedPickCount: addedTotal,
          failedCount: _plan.failedCount,
          cancelled: cancelled,
          budgetExhausted: requestsUsed >= effectiveBudget || budgetHit,
          completed: !hasMore,
          rateLimited: rateLimited,
          retryAfterApplied: retryAfterApplied,
          lastErrorMessage: lastErrorMessage,
          stopReason: batchReason,
        );
        onProgress?.call(progress);
        stopReason = batchReason;

        if (rateLimited) {
          break;
        }
        // Stop if a batch made no progress and no more pages remain, or if all
        // requests in the batch failed so we do not hammer a failing endpoint.
        if (outcomes.isNotEmpty && !anySucceeded) {
          break;
        }
        if (outcomes.isEmpty && addedNow <= 0) {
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
  }) {
    if (priorSeenIds.isNotEmpty) {
      for (final id in priorSeenIds) {
        if (id > 0) {
          _priorSeenIds.add(id);
        }
      }
    }
    if (explicitlySelectedIds.isNotEmpty) {
      for (final id in explicitlySelectedIds) {
        if (id > 0) {
          _explicitlySelectedIds.add(id);
          _hiddenIds.remove(id);
        }
      }
    }
  }

  Set<int> _effectiveExcluded(Set<int> excludedIds) {
    final excluded = <int>{};
    for (final id in excludedIds) {
      if (id > 0 && !_explicitlySelectedIds.contains(id)) {
        excluded.add(id);
      }
    }
    for (final id in _profileKnownIds) {
      if (!_explicitlySelectedIds.contains(id)) {
        excluded.add(id);
      }
    }
    for (final id in _hiddenIds) {
      if (!_explicitlySelectedIds.contains(id)) {
        excluded.add(id);
      }
    }
    return excluded;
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
      final comics = result.comics;
      for (var ordinal = 0; ordinal < comics.length; ordinal++) {
        final comic = comics[ordinal];
        final id = comic.id;
        if (id <= 0 || excluded.contains(id) || _displayedIds.contains(id)) {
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
    if (previous == null ||
        page < previous.page ||
        (page == previous.page && ordinal < previous.ordinal)) {
      entry.placements[tag] = _WideTagPlacement(
        comic: comic,
        page: page,
        ordinal: ordinal,
        sequence: _sequence++,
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
    final ranked = rankWidePicks(
      profile: _profile,
      byTag: byTag,
      excludedIds: Set<int>.unmodifiable(excluded),
      seenIds: Set<int>.unmodifiable(_displayedIds),
      deeperIds: Set<int>.unmodifiable(pendingDeeperIds),
      priorSeenIds: Set<int>.unmodifiable(_priorSeenIds),
      explicitlySelectedIds: Set<int>.unmodifiable(_explicitlySelectedIds),
      limit: limit,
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

  Map<String, List<ComicSimple>> _buildByTag() {
    final perTag = <String, List<_WidePlacedComic>>{};
    for (final entry in _pool.values) {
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
      items.sort((a, b) {
        final byPage = a.placement.page.compareTo(b.placement.page);
        if (byPage != 0) {
          return byPage;
        }
        final byOrdinal = a.placement.ordinal.compareTo(b.placement.ordinal);
        if (byOrdinal != 0) {
          return byOrdinal;
        }
        final bySequence = a.placement.sequence.compareTo(
          b.placement.sequence,
        );
        if (bySequence != 0) {
          return bySequence;
        }
        return a.id.compareTo(b.id);
      });
      byTag[tag] = List<ComicSimple>.unmodifiable(
        items.map((item) => item.placement.comic),
      );
    }
    return byTag;
  }
}

List<String> _buildWideTags(TagPreferenceProfile profile) {
  final tags = <String>[];
  final seenKeys = <String>{};
  for (final raw in suggestedDiscoveryTags(profile, limit: _wideMaxTagPool)) {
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

Duration? _clampRetryAfter(Duration? value, Duration cap) {
  if (value == null) {
    return null;
  }
  if (value.isNegative) {
    return Duration.zero;
  }
  return value > cap ? cap : value;
}

String _formatRetryAfterLabel(Duration duration) {
  final ms = duration.inMilliseconds;
  if (ms < 1000) {
    return '不足 1 秒';
  }
  if (ms % 1000 == 0) {
    return '${duration.inSeconds} 秒';
  }
  return '约 ${(ms / 1000).toStringAsFixed(1)} 秒';
}

String _sanitizeScanError(
  Object error, {
  Duration retryAfterCap = maxWideQualityScanRetryAfter,
}) {
  if (error is site.SiteHttpException) {
    final safeCap = retryAfterCap.isNegative ? Duration.zero : retryAfterCap;
    final clampedRetryAfter = _clampRetryAfter(error.retryAfter, safeCap);
    final hasWait =
        clampedRetryAfter != null && clampedRetryAfter > Duration.zero;
    if (error.statusCode == 429) {
      if (hasWait) {
        return '上游限流（HTTP 429，建议等待 ${_formatRetryAfterLabel(clampedRetryAfter)}）';
      }
      return '上游限流（HTTP 429）';
    }
    if (hasWait) {
      return '站点响应异常（HTTP ${error.statusCode}，建议等待 ${_formatRetryAfterLabel(clampedRetryAfter)}）';
    }
    return '站点响应异常（HTTP ${error.statusCode}）';
  }
  if (error is site.SiteChallengeException) {
    return '触发站点验证，已停止深度查找';
  }
  if (error is site.SiteCrossOriginException) {
    return '发生跨站重定向，已停止深度查找';
  }
  if (error is site.SiteParseException || error is FormatException) {
    return '页面格式异常，已保留已获取结果';
  }
  final typeName = error.runtimeType.toString();
  if (typeName == 'TimeoutException') {
    return '请求超时，已保留已获取结果';
  }
  return '请求失败，已保留已获取结果';
}

class _WidePoolEntry {
  final int id;
  final Map<String, _WideTagPlacement> placements =
      <String, _WideTagPlacement>{};
  bool get isDeeper =>
      placements.values.any((placement) => placement.page > 1);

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
