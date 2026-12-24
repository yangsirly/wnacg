// Bounded Stage-2 detail enrichment and reranking for wide discovery.
//
// Boundary:
// - Strictly opt-in and sequential; never runs on open or in background.
// - Calls [ComicDetailTagLoader] only for up to [maxDetailEnrichBudget]
//   uncached coarse candidates with at least [defaultDetailEnrichDelay] spacing.
// - Stops immediately on HTTP 429 / Retry-After without sleeping or retrying.
// - Preserves coarse results on errors, cancellation, or budget exhaustion,
//   reporting explicit status instead of swallowing errors silently.
// - Re-scores enriched candidates with [TagRecommendationEngine.rankCandidates]
//   so hidden excluded tags, negative tags, and true multi-tag matches apply.

import 'dart:async';
import 'dart:math' as math;

import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/lab/discover/creator_watch.dart' show WatchedArtist;
import 'package:wnacg/lab/discover/discover_filter.dart'
    show DiscoverDetailMetadata;

import 'comic_tag_cache.dart';
import 'discover_exclusion_bridge.dart';
import 'discovery_mixer.dart';
import 'folder_analysis_task.dart' show folderAnalysisRetryAfter;
import 'recommend_helpers.dart';
import 'recommend_request_governor.dart';
import 'tag_engine.dart';
import 'wide_discovery_rank.dart' show wideCreatorBoost;
import 'wide_feed_gate.dart';

/// Default uncached detail-request budget for the automatic quality-first
/// first-stage async scan right after a coarse tag-discovery batch loads.
const int defaultAutoFirstStageEnrichBudget = 8;

/// Hard upper bound on uncached detail requests for the automatic quality-first
/// first-stage async scan.
const int maxAutoFirstStageEnrichBudget = 36;

/// Default uncached detail-request budget for manual high-budget rerank.
const int defaultManualHighBudgetEnrichBudget = 36;

/// Hard upper bound on uncached detail requests for manual high-budget rerank.
const int maxManualHighBudgetEnrichBudget = 48;

/// Default sequential uncached detail-request budget per enrichment action
/// (kept for legacy callers and manual Tier 2 compatibility).
const int defaultDetailEnrichBudget = 10;

/// Hard upper bound on uncached detail requests per legacy enrichment action.
const int maxDetailEnrichBudget = 12;

/// Minimum age in days considered an older-stratum candidate during stratified
/// enrichment target selection and ranking.
const int olderStratumMinAgeDays = 90;

/// Default minimum sequential delay between consecutive detail requests.
const Duration defaultDetailEnrichDelay = Duration(milliseconds: 300);

/// Maximum `Retry-After` duration surfaced in sanitized status text.
const Duration maxDetailEnrichRetryAfter = Duration(seconds: 8);

const Duration _enrichSleepPollStep = Duration(milliseconds: 100);
const double _tieDiversityDecay = 0.50;
const int _ubiquitousRerankMinCandidates = 4;

/// Public detail metadata loaded from one comic detail request.
class ComicDetailMetadata {
  final List<String> tags;
  final int? pageCount;
  final int? favoriteCount;

  const ComicDetailMetadata({
    required this.tags,
    this.pageCount,
    this.favoriteCount,
  });
}

/// Loads public detail tags for one comic work ID.
typedef ComicDetailTagLoader = Future<List<String>> Function(int workId);

/// Loads public detail metadata (tags + optional page/favorite counts).
typedef ComicDetailMetadataLoader =
    Future<ComicDetailMetadata> Function(int workId);
const int _favoriteQualityAgeCapDays = 730;
const double _favoriteQualityMinFactor = 0.75;
const double _favoriteQualityMaxFactor = 1.45;

/// Computes an empirically calibrated age-adjusted favorite quality multiplier.
///
/// Calibration based on anonymous proxy sampling of `www.wnacg.buzz` (2026-12-20):
/// - 0–1d: fav 16–56 (missing label on brand-new upload -> `null`)
/// - ~58d (2m): fav 96
/// - ~94d (3m): fav 52–1030
/// - ~196d (6m): fav 529
/// - ~891d (29m): fav 111–703
///
/// Returns `1.0` when [favoriteCount] is absent/null (safe degradation).
/// Caps age growth at 730 days and bounds output to `[0.75, 1.45]` so standout
/// older works earn a calibrated lift without unbounded age penalties.
double computeAgeAdjustedFavoriteQualityFactor({
  required int? favoriteCount,
  required DateTime? listedDate,
  DateTime? nowUtc,
}) {
  if (favoriteCount == null || favoriteCount < 0) {
    return 1.0;
  }
  final hasAge = listedDate != null;
  final double expectedFav;
  if (hasAge) {
    final ref = (nowUtc ?? DateTime.now()).toUtc();
    final refDay = DateTime.utc(ref.year, ref.month, ref.day);
    final itemUtc = listedDate.toUtc();
    final itemDay = DateTime.utc(itemUtc.year, itemUtc.month, itemUtc.day);
    final rawAgeDays = math.max(0, refDay.difference(itemDay).inDays);
    final cappedAgeDays = math.min(rawAgeDays, _favoriteQualityAgeCapDays);
    expectedFav = 20.0 + 13.0 * math.sqrt(cappedAgeDays);
  } else {
    expectedFav = 120.0;
  }
  final ratio = (favoriteCount + 1.0) / (expectedFav + 1.0);
  final log2Ratio = math.log(ratio) / math.ln2;
  final rawFactor = (1.0 + 0.14 * log2Ratio)
      .clamp(_favoriteQualityMinFactor, _favoriteQualityMaxFactor)
      .toDouble();
  return hasAge ? rawFactor : (1.0 + 0.5 * (rawFactor - 1.0));
}

/// Reason why [enrichAndRerankDiscoveryPicks] finished.
enum DetailEnrichStopReason {
  completed,
  budgetZero,
  budgetExhausted,
  rateLimited,
  siteBlocked,
  cancelled,
  allFailed,
  nothingToEnrich,
}

/// Default max automatic retry attempts per work when `retryOnRateLimit` is
/// enabled for full-candidate async enrichment.
const int defaultEnrichMaxRateLimitRetries = 3;

/// Maximum backoff wait duration for a single automatic 429 retry cycle.
const Duration maxFullEnrichRetryBackoff = Duration(seconds: 60);

/// Current phase of the sequential detail enrichment scan.
enum DetailEnrichPhase {
  cacheLookup,
  fetchingDetails,
  waitingRateLimit,
  reranking,
  finished,
}

/// Snapshot of Stage-2 detail enrichment progress and reranked results.
class DetailEnrichProgress {
  final int cacheHits;
  final int fetchedCount;
  final int emptyTagCount;
  final int fetchAttempted;
  final int budget;
  final int totalTargets;
  final int olderCandidateCount;
  final int olderEnrichedCount;
  final int failedCount;
  final int excludedCount;
  final int filteredLowScoreCount;
  final bool rateLimited;
  final bool cancelled;
  final bool cacheCorrupted;
  final String? cacheErrorMessage;
  final Duration? retryAfterApplied;
  final int retryCountdownSeconds;
  final int retryAttempt;
  final int maxRetryAttempts;
  final bool analyzeAll;
  final String? lastErrorMessage;
  final DetailEnrichPhase phase;
  final DetailEnrichStopReason stopReason;
  final bool isProgressOnly;
  final List<DiscoveryPick> picks;
  final Set<int> enrichedIds;
  final Set<int> excludedIds;
  final Set<int> filteredLowScoreIds;
  final Map<int, List<String>> resolvedTagsById;
  final Map<int, int> resolvedPageCountById;
  final Map<int, int> resolvedFavoriteCountById;

  const DetailEnrichProgress({
    required this.cacheHits,
    required this.fetchedCount,
    this.emptyTagCount = 0,
    required this.fetchAttempted,
    required this.budget,
    this.totalTargets = 0,
    this.olderCandidateCount = 0,
    this.olderEnrichedCount = 0,
    required this.failedCount,
    required this.excludedCount,
    this.filteredLowScoreCount = 0,
    required this.rateLimited,
    required this.cancelled,
    this.cacheCorrupted = false,
    this.cacheErrorMessage,
    this.retryAfterApplied,
    this.retryCountdownSeconds = 0,
    this.retryAttempt = 0,
    this.maxRetryAttempts = 0,
    this.analyzeAll = false,
    this.lastErrorMessage,
    this.phase = DetailEnrichPhase.finished,
    required this.stopReason,
    this.isProgressOnly = false,
    required this.picks,
    required this.enrichedIds,
    required this.excludedIds,
    this.filteredLowScoreIds = const <int>{},
    required this.resolvedTagsById,
    this.resolvedPageCountById = const <int, int>{},
    this.resolvedFavoriteCountById = const <int, int>{},
  });

  /// Number of uncached detail requests settled (succeeded, empty, or failed).
  int get completedCount => fetchedCount + emptyTagCount + failedCount;

  /// Human-readable phase label for async progress display.
  String get stageLabel => switch (phase) {
    DetailEnrichPhase.cacheLookup => '读取本地缓存',
    DetailEnrichPhase.fetchingDetails => '补充详情信息',
    DetailEnrichPhase.waitingRateLimit =>
      retryCountdownSeconds > 0
          ? '限流退避中（${retryCountdownSeconds}s 后重试）'
          : '限流退避等待中',
    DetailEnrichPhase.reranking => '整理排序',
    DetailEnrichPhase.finished => switch (stopReason) {
      DetailEnrichStopReason.cancelled => '已停止',
      DetailEnrichStopReason.rateLimited => '已暂停（请求受限）',
      DetailEnrichStopReason.siteBlocked => '已停止（站点限制）',
      DetailEnrichStopReason.allFailed => '全部失败',
      _ => '已完成',
    },
  };

  /// Human-readable one-line status summary for the discovery UI.
  String formatStatusSummary() {
    final parts = <String>[];
    if (cacheHits > 0) {
      parts.add('命中缓存 $cacheHits 本');
    }
    if (fetchedCount > 0) {
      parts.add('补全详情 $fetchedCount/$budget 本');
    } else if (fetchAttempted > 0) {
      parts.add('尝试补全 $fetchAttempted/$budget 本');
    }
    if (emptyTagCount > 0) {
      parts.add('确认无标签 $emptyTagCount 本');
    }
    if (olderEnrichedCount > 0) {
      parts.add('含 ≥90 天老作品 $olderEnrichedCount 本');
    }
    if (excludedCount > 0) {
      parts.add('排除含屏蔽标签 $excludedCount 本');
    }
    if (filteredLowScoreCount > 0) {
      parts.add('已过滤不太符合的 $filteredLowScoreCount 本');
    }
    if (failedCount > 0) {
      parts.add('未获取到详情 $failedCount 本，已保留原结果');
    }
    final prefix = switch (stopReason) {
      DetailEnrichStopReason.rateLimited =>
        lastErrorMessage ?? '触发上游限流（HTTP 429），已停止补全并保留已有结果',
      DetailEnrichStopReason.siteBlocked =>
        lastErrorMessage ?? '触发站点安全限制，已停止详情补全并保留已有结果',
      DetailEnrichStopReason.cancelled => '已取消精准重排，已保留已有结果',
      DetailEnrichStopReason.allFailed =>
        lastErrorMessage ?? '未能获取详情标签，已保留现有结果',
      DetailEnrichStopReason.nothingToEnrich => '暂无需要补充标签的作品',
      DetailEnrichStopReason.budgetZero =>
        cacheHits > 0 ? '当前未开启详情请求，仅使用本地缓存重排' : '当前未开启详情请求，已保留现有结果',
      DetailEnrichStopReason.budgetExhausted => '已完成本轮精准重排',
      DetailEnrichStopReason.completed => '已完成精准重排',
    };
    final base = parts.isEmpty ? prefix : '$prefix（${parts.join('，')}）';
    final notices = <String>[];
    if (stopReason != DetailEnrichStopReason.rateLimited &&
        stopReason != DetailEnrichStopReason.siteBlocked &&
        stopReason != DetailEnrichStopReason.allFailed &&
        lastErrorMessage != null &&
        failedCount > 0) {
      notices.add(lastErrorMessage!);
    }
    if (cacheCorrupted) {
      notices.add('本地标签缓存已损坏，已跳过写入以保留原数据');
    }
    if (cacheErrorMessage != null) {
      notices.add(cacheErrorMessage!);
    }
    if (notices.isEmpty) {
      return base;
    }
    return '$base · ${notices.join('；')}';
  }
}

/// Runs bounded sequential detail-tag enrichment on [coarsePicks] and re-scores
/// them with [engine] (default [TagRecommendationEngine]).
Future<DetailEnrichProgress> enrichAndRerankDiscoveryPicks({
  required TagPreferenceProfile profile,
  required List<DiscoveryPick> coarsePicks,
  required String siteOrigin,
  required ComicDetailTagLoader tagLoader,
  ComicDetailMetadataLoader? metadataLoader,
  required bool Function() isCurrent,
  ComicTagCache? cache,
  int maxUncachedRequests = defaultDetailEnrichBudget,
  int? maxBudget,
  bool enrichAllCandidates = false,
  bool retryOnRateLimit = false,
  int maxRateLimitRetries = defaultEnrichMaxRateLimitRetries,
  Duration maxRateLimitBackoff = maxFullEnrichRetryBackoff,
  Duration requestDelay = defaultDetailEnrichDelay,
  bool allowShortDelayForTest = false,
  RecommendRequestGovernor? governor,
  RecommendTapBudget? tapBudget,
  bool applyFavoriteQuality = true,
  bool applyTagRarity = true,
  bool filterLowScore = true,
  int minPageCount = defaultWideMinPageCount,
  bool stratifyOlderCandidates = true,
  Map<String, int>? tagMaxPages,
  Set<int> priorSeenIds = const <int>{},
  List<DiscoveryPick> priorPicks = const <DiscoveryPick>[],
  List<WatchedArtist> watchedArtists = const <WatchedArtist>[],
  Duration retryAfterCap = maxDetailEnrichRetryAfter,
  TagRecommendationEngine engine = const TagRecommendationEngine(),
  int? nowMs,
  int rerankBatchSize = 4,
  bool rerankOnEachItem = false,
  BridgedDiscoverExclusions? discoverExclusions,
  DiscoverDetailMetadata? Function(int workId)? discoverMetadataLookup,
  void Function(DetailEnrichProgress progress)? onProgress,
}) async {
  final budgetCeiling = enrichAllCandidates
      ? coarsePicks.length
      : ((maxBudget == null || maxBudget <= 0)
            ? maxDetailEnrichBudget
            : maxBudget);
  final effectiveBudget = enrichAllCandidates
      ? coarsePicks.length
      : (maxUncachedRequests <= 0
            ? 0
            : (maxUncachedRequests > budgetCeiling
                  ? budgetCeiling
                  : maxUncachedRequests));
  final requestedDelay = requestDelay.isNegative ? Duration.zero : requestDelay;
  final delay = allowShortDelayForTest
      ? requestedDelay
      : (requestedDelay < defaultDetailEnrichDelay
            ? defaultDetailEnrichDelay
            : requestedDelay);
  final safeRetryCap = retryAfterCap.isNegative ? Duration.zero : retryAfterCap;
  final safeMaxRateLimitRetries = maxRateLimitRetries < 0
      ? 0
      : maxRateLimitRetries;
  final safeMaxRateLimitBackoff = maxRateLimitBackoff.isNegative
      ? Duration.zero
      : maxRateLimitBackoff;

  if (coarsePicks.isEmpty) {
    return DetailEnrichProgress(
      cacheHits: 0,
      fetchedCount: 0,
      fetchAttempted: 0,
      budget: effectiveBudget,
      failedCount: 0,
      excludedCount: 0,
      rateLimited: false,
      cancelled: false,
      stopReason: DetailEnrichStopReason.nothingToEnrich,
      picks: const <DiscoveryPick>[],
      enrichedIds: const <int>{},
      excludedIds: const <int>{},
      resolvedTagsById: const <int, List<String>>{},
    );
  }

  if (!isCurrent()) {
    return DetailEnrichProgress(
      cacheHits: 0,
      fetchedCount: 0,
      fetchAttempted: 0,
      budget: effectiveBudget,
      failedCount: 0,
      excludedCount: 0,
      rateLimited: false,
      cancelled: true,
      stopReason: DetailEnrichStopReason.cancelled,
      picks: List<DiscoveryPick>.unmodifiable(coarsePicks),
      enrichedIds: const <int>{},
      excludedIds: const <int>{},
      resolvedTagsById: const <int, List<String>>{},
    );
  }

  final resolvedTagsById = <int, List<String>>{};
  final resolvedPageCountById = <int, int>{};
  final resolvedFavoriteCountById = <int, int>{};
  final newlyFetched =
      <int, ({List<String> tags, int? pageCount, int? favoriteCount})>{};
  var cacheHits = 0;
  var cacheCorrupted = false;

  if (cache != null) {
    final hits = await cache.lookupEntryBatchAsync(
      siteOrigin,
      coarsePicks.map((pick) => pick.comic.id),
      nowMs: nowMs,
    );
    cacheCorrupted = cache.hasCorruption;
    for (final entry in hits.entries) {
      final p = entry.value.pageCount;
      final f = entry.value.favoriteCount;
      if (p != null && p > 0) {
        resolvedPageCountById[entry.key] = p;
      }
      if (f != null && f >= 0) {
        resolvedFavoriteCountById[entry.key] = f;
      }
      if (entry.value.tagsFetched) {
        resolvedTagsById[entry.key] = entry.value.tags;
        cacheHits++;
      }
    }
  }

  final uncachedTargets = <DiscoveryPick>[
    for (final pick in coarsePicks)
      if (pick.comic.id > 0 && !resolvedTagsById.containsKey(pick.comic.id))
        pick,
  ];

  Future<bool> cancellableSleep(Duration duration) async {
    var remaining = duration;
    while (remaining > Duration.zero) {
      if (!isCurrent()) {
        return false;
      }
      final step = remaining < _enrichSleepPollStep
          ? remaining
          : _enrichSleepPollStep;
      await Future<void>.delayed(step);
      remaining -= step;
    }
    return isCurrent();
  }

  var fetchAttempted = 0;
  var fetchedCount = 0;
  var emptyTagCount = 0;
  var failedCount = 0;
  var rateLimited = false;
  var siteBlocked = false;
  var cancelled = !isCurrent();
  String? cacheErrorMessage;
  Duration? retryAfterApplied;
  String? lastErrorMessage;

  final nowUtc = nowMs != null
      ? DateTime.fromMillisecondsSinceEpoch(nowMs, isUtc: true)
      : DateTime.now().toUtc();

  bool isOlderCandidate(DiscoveryPick pick) {
    final listed = pick.comic.listedDate?.toUtc();
    if (listed == null) {
      return false;
    }
    return nowUtc.difference(listed).inDays >= olderStratumMinAgeDays;
  }

  final olderCandidateCount = coarsePicks.where(isOlderCandidate).length;
  final effectiveTargetBudget = enrichAllCandidates
      ? uncachedTargets.length
      : effectiveBudget;
  final targetsToFetch = stratifyOlderCandidates
      ? selectEnrichTargets(
          uncachedTargets: uncachedTargets,
          budget: effectiveTargetBudget,
          nowUtc: nowUtc,
        )
      : (uncachedTargets.length <= effectiveTargetBudget
            ? uncachedTargets
            : uncachedTargets.sublist(0, effectiveTargetBudget));

  final displayBudget = enrichAllCandidates
      ? targetsToFetch.length
      : effectiveBudget;

  DetailEnrichProgress buildSnapshot(
    DetailEnrichStopReason reason, {
    DetailEnrichPhase phase = DetailEnrichPhase.finished,
    int retryCountdownSeconds = 0,
    int retryAttempt = 0,
  }) {
    final reranked = _rerankWithEngine(
      profile: profile,
      coarsePicks: coarsePicks,
      resolvedTagsById: resolvedTagsById,
      resolvedPageCountById: resolvedPageCountById,
      resolvedFavoriteCountById: resolvedFavoriteCountById,
      applyFavoriteQuality: applyFavoriteQuality,
      applyTagRarity: applyTagRarity,
      filterLowScore: filterLowScore,
      minPageCount: minPageCount,
      tagMaxPages: tagMaxPages,
      priorSeenIds: priorSeenIds,
      priorPicks: priorPicks,
      watchedArtists: watchedArtists,
      nowUtc: nowUtc,
      engine: engine,
      discoverExclusions: discoverExclusions,
      discoverMetadataLookup: discoverMetadataLookup,
    );
    var olderEnrichedCount = 0;
    for (final pick in coarsePicks) {
      if (resolvedTagsById.containsKey(pick.comic.id) &&
          isOlderCandidate(pick)) {
        olderEnrichedCount++;
      }
    }
    return DetailEnrichProgress(
      cacheHits: cacheHits,
      fetchedCount: fetchedCount,
      emptyTagCount: emptyTagCount,
      fetchAttempted: fetchAttempted,
      budget: displayBudget,
      totalTargets: targetsToFetch.length,
      olderCandidateCount: olderCandidateCount,
      olderEnrichedCount: olderEnrichedCount,
      failedCount: failedCount,
      excludedCount: reranked.excludedIds.length,
      filteredLowScoreCount: reranked.filteredLowScoreCount,
      rateLimited: rateLimited,
      cancelled: cancelled,
      cacheCorrupted: cacheCorrupted,
      cacheErrorMessage: cacheErrorMessage,
      retryAfterApplied: retryAfterApplied,
      retryCountdownSeconds: retryCountdownSeconds,
      retryAttempt: retryAttempt,
      maxRetryAttempts: retryOnRateLimit ? safeMaxRateLimitRetries : 0,
      analyzeAll: enrichAllCandidates,
      lastErrorMessage: lastErrorMessage,
      phase: phase,
      stopReason: reason,
      picks: reranked.picks,
      enrichedIds: Set<int>.unmodifiable(resolvedTagsById.keys),
      excludedIds: reranked.excludedIds,
      filteredLowScoreIds: reranked.filteredLowScoreIds,
      resolvedTagsById: Map<int, List<String>>.unmodifiable(resolvedTagsById),
      resolvedPageCountById: Map<int, int>.unmodifiable(resolvedPageCountById),
      resolvedFavoriteCountById: Map<int, int>.unmodifiable(
        resolvedFavoriteCountById,
      ),
    );
  }

  DetailEnrichProgress? lastReranked;
  var itemsSinceLastRerank = 0;

  DetailEnrichProgress buildProgressOnlySnapshot(
    DetailEnrichProgress base, {
    required Set<int> extraExcludedIds,
    DetailEnrichPhase phase = DetailEnrichPhase.fetchingDetails,
    int retryCountdownSeconds = 0,
    int retryAttempt = 0,
  }) {
    var olderEnrichedCount = 0;
    for (final pick in coarsePicks) {
      if (resolvedTagsById.containsKey(pick.comic.id) &&
          isOlderCandidate(pick)) {
        olderEnrichedCount++;
      }
    }
    final mergedExcluded = extraExcludedIds.isEmpty
        ? base.excludedIds
        : Set<int>.unmodifiable(<int>{
            ...base.excludedIds,
            ...extraExcludedIds,
          });
    final filteredPicks = extraExcludedIds.isEmpty
        ? base.picks
        : List<DiscoveryPick>.unmodifiable(
            base.picks.where((p) => !mergedExcluded.contains(p.comic.id)),
          );
    return DetailEnrichProgress(
      cacheHits: cacheHits,
      fetchedCount: fetchedCount,
      emptyTagCount: emptyTagCount,
      fetchAttempted: fetchAttempted,
      budget: displayBudget,
      totalTargets: targetsToFetch.length,
      olderCandidateCount: olderCandidateCount,
      olderEnrichedCount: olderEnrichedCount,
      failedCount: failedCount,
      excludedCount: mergedExcluded.length,
      filteredLowScoreCount: base.filteredLowScoreCount,
      rateLimited: rateLimited,
      cancelled: cancelled,
      cacheCorrupted: cacheCorrupted,
      cacheErrorMessage: cacheErrorMessage,
      retryAfterApplied: retryAfterApplied,
      retryCountdownSeconds: retryCountdownSeconds,
      retryAttempt: retryAttempt,
      maxRetryAttempts: retryOnRateLimit ? safeMaxRateLimitRetries : 0,
      analyzeAll: enrichAllCandidates,
      lastErrorMessage: lastErrorMessage,
      phase: phase,
      stopReason: DetailEnrichStopReason.completed,
      isProgressOnly: true,
      picks: filteredPicks,
      enrichedIds: base.enrichedIds,
      excludedIds: mergedExcluded,
      filteredLowScoreIds: base.filteredLowScoreIds,
      resolvedTagsById: base.resolvedTagsById,
      resolvedPageCountById: base.resolvedPageCountById,
      resolvedFavoriteCountById: base.resolvedFavoriteCountById,
    );
  }

  final immediateExcludedIds = <int>{};
  final effectiveBatchSize = rerankBatchSize <= 0 ? 1 : rerankBatchSize;

  Future<bool> waitRateLimitBackoff(
    Duration waitDuration, {
    required int attempt,
  }) async {
    var remaining = waitDuration;
    var lastReportedSeconds = -1;
    while (remaining > Duration.zero) {
      if (!isCurrent()) {
        return false;
      }
      final secs = (remaining.inMilliseconds + 999) ~/ 1000;
      if (secs != lastReportedSeconds) {
        lastReportedSeconds = secs;
        if (lastReranked != null) {
          onProgress?.call(
            buildProgressOnlySnapshot(
              lastReranked,
              extraExcludedIds: immediateExcludedIds,
              phase: DetailEnrichPhase.waitingRateLimit,
              retryCountdownSeconds: secs,
              retryAttempt: attempt,
            ),
          );
        } else {
          onProgress?.call(
            buildSnapshot(
              DetailEnrichStopReason.completed,
              phase: DetailEnrichPhase.waitingRateLimit,
              retryCountdownSeconds: secs,
              retryAttempt: attempt,
            ),
          );
        }
      }
      final step = remaining < _enrichSleepPollStep
          ? remaining
          : _enrichSleepPollStep;
      await Future<void>.delayed(step);
      remaining -= step;
    }
    return isCurrent();
  }

  for (final target in targetsToFetch) {
    if (!isCurrent()) {
      cancelled = true;
      break;
    }
    if (rateLimited || siteBlocked) {
      break;
    }
    if (tapBudget != null && tapBudget.isExhausted) {
      break;
    }
    if (governor == null && fetchAttempted > 0 && delay > Duration.zero) {
      final ok = await cancellableSleep(delay);
      if (!ok) {
        cancelled = true;
        break;
      }
    }
    final workId = target.comic.id;
    fetchAttempted++;
    var workRetryAttempt = 0;
    while (true) {
      try {
        Future<({List<String> tags, int? pageCount, int? favoriteCount})>
        performFetch() async {
          if (metadataLoader != null) {
            final meta = await metadataLoader(workId);
            return (
              tags: meta.tags,
              pageCount: meta.pageCount,
              favoriteCount: meta.favoriteCount,
            );
          }
          return (
            tags: await tagLoader(workId),
            pageCount: null,
            favoriteCount: null,
          );
        }

        final ({List<String> tags, int? pageCount, int? favoriteCount}) fetched;
        if (governor != null) {
          fetched = await governor.run(
            origin: siteOrigin,
            action: performFetch,
            isCurrent: isCurrent,
            tapBudget: tapBudget,
            minIntervalOverride: delay > governor.minInterval ? delay : null,
          );
        } else {
          if (tapBudget != null && !tapBudget.tryConsume()) {
            fetchAttempted--;
            break;
          }
          fetched = await performFetch();
        }
        if (!isCurrent()) {
          cancelled = true;
          break;
        }
        final cleaned = _cleanTagList(fetched.tags);
        final pageCount = fetched.pageCount;
        final favoriteCount = fetched.favoriteCount;
        if (pageCount != null && pageCount > 0) {
          resolvedPageCountById[workId] = pageCount;
        }
        if (favoriteCount != null && favoriteCount >= 0) {
          resolvedFavoriteCountById[workId] = favoriteCount;
        }
        if (cleaned.isNotEmpty) {
          resolvedTagsById[workId] = cleaned;
          newlyFetched[workId] = (
            tags: cleaned,
            pageCount: pageCount,
            favoriteCount: favoriteCount,
          );
          fetchedCount++;
        } else {
          resolvedTagsById[workId] = const <String>[];
          newlyFetched[workId] = (
            tags: const <String>[],
            pageCount: pageCount,
            favoriteCount: favoriteCount,
          );
          emptyTagCount++;
        }
        break;
      } on RecommendGovernorCancelledException {
        fetchAttempted--;
        cancelled = true;
        break;
      } on RecommendGovernorBudgetExhaustedException {
        fetchAttempted--;
        break;
      } on RecommendGovernorCircuitOpenException catch (error) {
        if (error.isRateLimited) {
          final clamped = clampRetryAfter(error.retryAfter, safeRetryCap);
          if (clamped != null) {
            retryAfterApplied = clamped;
          }
          if (retryOnRateLimit && workRetryAttempt < safeMaxRateLimitRetries) {
            workRetryAttempt++;
            final governorCooldown = governor?.remainingCooldown(siteOrigin);
            final baseSeconds = 5 * (1 << (workRetryAttempt - 1));
            var wait = Duration(seconds: baseSeconds);
            if (error.retryAfter != null && error.retryAfter! > wait) {
              wait = error.retryAfter!;
            }
            if (governorCooldown != null && governorCooldown > wait) {
              wait = governorCooldown;
            }
            if (wait > safeMaxRateLimitBackoff) {
              wait = safeMaxRateLimitBackoff;
            }
            lastErrorMessage =
                '触发上游限流（HTTP 429），正在退避等待并自动重试（$workRetryAttempt/$safeMaxRateLimitRetries）';
            final ok = await waitRateLimitBackoff(
              wait,
              attempt: workRetryAttempt,
            );
            if (!ok) {
              cancelled = true;
              break;
            }
            if (governor != null && governor.isCircuitOpen(siteOrigin)) {
              rateLimited = true;
              lastErrorMessage = '触发上游限流（HTTP 429），已停止补全并保留已有结果';
              failedCount++;
              break;
            }
            continue;
          }
          rateLimited = true;
          lastErrorMessage = '触发上游限流（HTTP 429），已停止补全并保留已有结果';
        } else {
          siteBlocked = true;
          lastErrorMessage = '触发站点安全限制，已停止详情补全并保留已有结果';
        }
        failedCount++;
        break;
      } catch (error) {
        lastErrorMessage = sanitizeWideSiteError(
          error,
          retryAfterCap: safeRetryCap,
          challengeMessage: '触发站点验证，已停止详情补全',
          crossOriginMessage: '发生跨站重定向，已停止详情补全',
          parseMessage: '详情页格式异常，已保留现有结果',
          timeoutMessage: '详情请求超时，已保留现有结果',
          fallbackMessage: '详情请求失败，已保留现有结果',
        );
        final serverRetryAfter = folderAnalysisRetryAfter(error);
        final isHttp429 =
            error is site.SiteHttpException && error.statusCode == 429;
        if (isHttp429 || serverRetryAfter != null) {
          final clamped = clampRetryAfter(serverRetryAfter, safeRetryCap);
          if (clamped != null) {
            retryAfterApplied = clamped;
          }
          if (retryOnRateLimit && workRetryAttempt < safeMaxRateLimitRetries) {
            workRetryAttempt++;
            final governorCooldown = governor?.remainingCooldown(siteOrigin);
            final baseSeconds = 5 * (1 << (workRetryAttempt - 1));
            var wait = Duration(seconds: baseSeconds);
            if (serverRetryAfter != null && serverRetryAfter > wait) {
              wait = serverRetryAfter;
            }
            if (governorCooldown != null && governorCooldown > wait) {
              wait = governorCooldown;
            }
            if (wait > safeMaxRateLimitBackoff) {
              wait = safeMaxRateLimitBackoff;
            }
            lastErrorMessage =
                '触发上游限流（HTTP 429），正在退避等待并自动重试（$workRetryAttempt/$safeMaxRateLimitRetries）';
            final ok = await waitRateLimitBackoff(
              wait,
              attempt: workRetryAttempt,
            );
            if (!ok) {
              cancelled = true;
              break;
            }
            if (governor != null && governor.isCircuitOpen(siteOrigin)) {
              rateLimited = true;
              lastErrorMessage = '触发上游限流（HTTP 429），已停止补全并保留已有结果';
              failedCount++;
              break;
            }
            continue;
          }
          rateLimited = true;
          failedCount++;
          // Stop immediately on 429 / Retry-After when retry is disabled or exhausted.
          break;
        }
        if (error is site.SiteChallengeException ||
            error is site.SiteCrossOriginException) {
          siteBlocked = true;
          failedCount++;
          // Stop immediately on anti-bot challenge or cross-origin redirect.
          break;
        }
        failedCount++;
        break;
      }
    }

    if (cancelled || rateLimited || siteBlocked) {
      break;
    }

    var hitsExcludedTag = false;
    final latestTags = resolvedTagsById[workId];
    if (latestTags != null &&
        latestTags.isNotEmpty &&
        profile.excludedTags.isNotEmpty) {
      for (final rawTag in latestTags) {
        if (profile.excludedTags.contains(profile.tagKey(rawTag))) {
          hitsExcludedTag = true;
          immediateExcludedIds.add(workId);
          break;
        }
      }
    }

    itemsSinceLastRerank++;
    final shouldRerankNow =
        rerankOnEachItem ||
        lastReranked == null ||
        hitsExcludedTag ||
        itemsSinceLastRerank >= effectiveBatchSize;
    if (shouldRerankNow) {
      final snap = buildSnapshot(
        DetailEnrichStopReason.completed,
        phase: DetailEnrichPhase.fetchingDetails,
      );
      lastReranked = snap;
      itemsSinceLastRerank = 0;
      onProgress?.call(snap);
    } else {
      onProgress?.call(
        buildProgressOnlySnapshot(
          lastReranked,
          extraExcludedIds: immediateExcludedIds,
          phase: DetailEnrichPhase.fetchingDetails,
        ),
      );
    }
  }

  if (cache != null && newlyFetched.isNotEmpty) {
    try {
      await cache.putMetadataBatch(siteOrigin, newlyFetched, nowMs: nowMs);
      cacheCorrupted = cache.hasCorruption;
    } catch (_) {
      cacheErrorMessage = '本地标签缓存写入失败，本次重排结果仍已保留';
    }
  }

  if (!isCurrent()) {
    cancelled = true;
  }

  final DetailEnrichStopReason stopReason;
  if (cancelled) {
    stopReason = DetailEnrichStopReason.cancelled;
  } else if (rateLimited) {
    stopReason = DetailEnrichStopReason.rateLimited;
  } else if (siteBlocked) {
    stopReason = DetailEnrichStopReason.siteBlocked;
  } else if (fetchAttempted > 0 &&
      fetchedCount == 0 &&
      emptyTagCount == 0 &&
      failedCount == fetchAttempted &&
      cacheHits == 0) {
    stopReason = DetailEnrichStopReason.allFailed;
  } else if (effectiveBudget == 0 && uncachedTargets.isNotEmpty) {
    stopReason = DetailEnrichStopReason.budgetZero;
  } else if (uncachedTargets.length > effectiveBudget) {
    stopReason = DetailEnrichStopReason.budgetExhausted;
  } else if (cacheHits == 0 && uncachedTargets.isEmpty) {
    stopReason = DetailEnrichStopReason.nothingToEnrich;
  } else {
    stopReason = DetailEnrichStopReason.completed;
  }

  return buildSnapshot(stopReason);
}

class _RerankOutput {
  final List<DiscoveryPick> picks;
  final Set<int> excludedIds;
  final int filteredLowScoreCount;
  final Set<int> filteredLowScoreIds;

  const _RerankOutput({
    required this.picks,
    required this.excludedIds,
    this.filteredLowScoreCount = 0,
    this.filteredLowScoreIds = const <int>{},
  });
}

/// Filters out bottom-tail low-weight enriched picks using an explainable
/// batch-relative threshold (`min(Q25, 0.25 * maxPositiveScore)`), while
/// preserving unenriched coarse fallback picks so failed/stopped fetches remain
/// visible.
({List<DiscoveryPick> kept, int filteredCount, Set<int> filteredIds})
filterLowWeightDiscoveryPicks({
  required List<DiscoveryPick> picks,
  required Set<int> enrichedIds,
}) {
  if (picks.isEmpty || enrichedIds.isEmpty) {
    return (kept: picks, filteredCount: 0, filteredIds: const <int>{});
  }
  final enrichedPositiveScores = <double>[
    for (final pick in picks)
      if (enrichedIds.contains(pick.comic.id) && pick.score > 0.0) pick.score,
  ]..sort();
  final unenrichedPositiveScores = <double>[
    for (final pick in picks)
      if (!enrichedIds.contains(pick.comic.id) && pick.score > 0.0) pick.score,
  ]..sort();

  double? positiveFloor;
  if (enrichedPositiveScores.length >= 4) {
    final maxScore = enrichedPositiveScores.last;
    final q25Index = (enrichedPositiveScores.length * 0.25).floor();
    final q25 = enrichedPositiveScores[q25Index];
    final ratioFloor = maxScore * 0.25;
    positiveFloor = math.min(q25, ratioFloor);
  }

  double? unenrichedPositiveFloor;
  if (unenrichedPositiveScores.length >= 4) {
    final maxScore = unenrichedPositiveScores.last;
    final q25Index = (unenrichedPositiveScores.length * 0.25).floor();
    final q25 = unenrichedPositiveScores[q25Index];
    final ratioFloor = maxScore * 0.25;
    unenrichedPositiveFloor = math.min(q25, ratioFloor);
  } else if (unenrichedPositiveScores.length >= 2) {
    unenrichedPositiveFloor = unenrichedPositiveScores.last * 0.25;
  }

  final kept = <DiscoveryPick>[];
  final deferredUnenriched = <DiscoveryPick>[];
  final filteredIds = <int>{};
  var filteredCount = 0;
  for (final pick in picks) {
    final id = pick.comic.id;
    final isEnriched = enrichedIds.contains(id);
    if (!isEnriched) {
      final belowFloor =
          pick.score <= 0.0 ||
          (unenrichedPositiveFloor != null &&
              pick.score < unenrichedPositiveFloor);
      if (belowFloor) {
        deferredUnenriched.add(pick);
      } else {
        kept.add(pick);
      }
      continue;
    }
    if (pick.score <= 0.0) {
      filteredCount++;
      if (id > 0) {
        filteredIds.add(id);
      }
      continue;
    }
    if (positiveFloor != null &&
        pick.score > 0.0 &&
        pick.score < positiveFloor) {
      filteredCount++;
      if (id > 0) {
        filteredIds.add(id);
      }
      continue;
    }
    kept.add(pick);
  }
  if (deferredUnenriched.isNotEmpty) {
    kept.addAll(deferredUnenriched);
  }
  return (
    kept: kept,
    filteredCount: filteredCount,
    filteredIds: Set<int>.unmodifiable(filteredIds),
  );
}

/// Selects up to [budget] uncached targets to enrich while guaranteeing fair
/// coverage of older-stratum candidates (`age >= [minAgeDays]`) when present,
/// so newer works at the head of coarse results cannot starve older works.
List<DiscoveryPick> selectEnrichTargets({
  required List<DiscoveryPick> uncachedTargets,
  required int budget,
  required DateTime nowUtc,
  int minAgeDays = olderStratumMinAgeDays,
  double olderQuotaRatio = 0.35,
}) {
  if (budget <= 0 || uncachedTargets.isEmpty) {
    return const <DiscoveryPick>[];
  }
  if (uncachedTargets.length <= budget) {
    return List<DiscoveryPick>.of(uncachedTargets);
  }
  final older = <DiscoveryPick>[];
  final freshOrUndated = <DiscoveryPick>[];
  for (final pick in uncachedTargets) {
    final listed = pick.comic.listedDate?.toUtc();
    if (listed != null && nowUtc.difference(listed).inDays >= minAgeDays) {
      older.add(pick);
    } else {
      freshOrUndated.add(pick);
    }
  }
  if (older.isEmpty) {
    return uncachedTargets.sublist(0, budget);
  }
  final olderTargetCount = math.min(
    older.length,
    math.max(1, (budget * olderQuotaRatio).floor()),
  );
  final selected = <DiscoveryPick>[];
  final selectedIds = <int>{};
  var freshIdx = 0;
  var olderIdx = 0;
  // Interleave fresh high-relevance candidates with older-stratum candidates
  // so partial/cancelled runs also surface both fresh and older works.
  while (selected.length < budget &&
      (olderIdx < olderTargetCount || freshIdx < freshOrUndated.length)) {
    for (var i = 0; i < 2 && selected.length < budget; i++) {
      if (freshIdx < freshOrUndated.length) {
        final pick = freshOrUndated[freshIdx++];
        if (selectedIds.add(pick.comic.id)) {
          selected.add(pick);
        }
      }
    }
    if (selected.length < budget && olderIdx < olderTargetCount) {
      final pick = older[olderIdx++];
      if (selectedIds.add(pick.comic.id)) {
        selected.add(pick);
      }
    }
    if (freshIdx >= freshOrUndated.length && olderIdx < older.length) {
      final pick = older[olderIdx++];
      if (selectedIds.add(pick.comic.id)) {
        selected.add(pick);
      }
    }
  }
  // Fill any remaining budget slots with remaining uncached targets in order.
  for (final pick in uncachedTargets) {
    if (selected.length >= budget) {
      break;
    }
    if (selectedIds.add(pick.comic.id)) {
      selected.add(pick);
    }
  }
  return selected;
}

_RerankOutput _rerankWithEngine({
  required TagPreferenceProfile profile,
  required List<DiscoveryPick> coarsePicks,
  required Map<int, List<String>> resolvedTagsById,
  Map<int, int> resolvedPageCountById = const <int, int>{},
  required Map<int, int> resolvedFavoriteCountById,
  required bool applyFavoriteQuality,
  required bool applyTagRarity,
  required bool filterLowScore,
  int minPageCount = defaultWideMinPageCount,
  Map<String, int>? tagMaxPages,
  Set<int> priorSeenIds = const <int>{},
  List<DiscoveryPick> priorPicks = const <DiscoveryPick>[],
  List<WatchedArtist> watchedArtists = const <WatchedArtist>[],
  required DateTime nowUtc,
  required TagRecommendationEngine engine,
  BridgedDiscoverExclusions? discoverExclusions,
  DiscoverDetailMetadata? Function(int workId)? discoverMetadataLookup,
}) {
  final pickById = <int, DiscoveryPick>{};
  final candidates = <TagWorkCandidate>[];
  for (var i = 0; i < coarsePicks.length; i++) {
    final pick = coarsePicks[i];
    final id = pick.comic.id;
    pickById[id] = pick;
    final resolved = resolvedTagsById[id];
    final tags = (resolved != null && resolved.isNotEmpty)
        ? resolved
        : pick.matchedTags;
    candidates.add(TagWorkCandidate(workId: id, tags: tags));
  }

  final ranking = engine.rankCandidates(
    profile: profile,
    candidates: candidates,
    tagMaxPages: tagMaxPages,
    applyTagRarity: applyTagRarity,
  );
  final excludedIds = Set<int>.unmodifiable(
    ranking.excludedWorkIds.where((id) => id > 0),
  );

  final unseenPositives = <_RerankEntry>[];
  final seenPositives = <_RerankEntry>[];
  final neutrals = <_RerankEntry>[];
  final negatives = <_RerankEntry>[];
  final disliked = <_RerankEntry>[];
  final gatedOutIds = <int>{};

  for (var i = 0; i < ranking.items.length; i++) {
    final ranked = ranking.items[i];
    final original = pickById[ranked.workId];
    if (original == null) {
      continue;
    }
    final isEnriched = resolvedTagsById.containsKey(ranked.workId);
    final matchedTags = _buildMatchedTags(
      ranked: ranked,
      original: original,
      isEnriched: isEnriched,
      resolvedTags: resolvedTagsById[ranked.workId],
    );
    final primaryKey = matchedTags.isNotEmpty
        ? profile.tagKey(matchedTags.first)
        : '';
    var adjustedScore = ranked.score;
    if (applyFavoriteQuality && adjustedScore > 0.0) {
      final favCount = resolvedFavoriteCountById[ranked.workId];
      if (favCount != null) {
        final factor = computeAgeAdjustedFavoriteQualityFactor(
          favoriteCount: favCount,
          listedDate: original.comic.listedDate,
          nowUtc: nowUtc,
        );
        adjustedScore = quantizeRecommendScore(adjustedScore * factor);
      }
    }
    if (adjustedScore > 0.0 &&
        !ranked.isExplicitlyDisliked &&
        !excludedIds.contains(ranked.workId) &&
        watchedArtists.isNotEmpty) {
      final creatorBoost = wideCreatorBoost(
        original.comic.title,
        watchedArtists,
      );
      if (creatorBoost > 0.0) {
        adjustedScore = quantizeRecommendScore(adjustedScore + creatorBoost);
      }
    }
    final effectiveTags = resolvedTagsById[ranked.workId] ?? matchedTags;
    final resolvedPageCount = resolveCandidatePageCount(
      ranked.workId,
      resolvedPageCountById: resolvedPageCountById,
      comicPageCount: original.comic.pageCount,
    );
    if (filterLowScore &&
        !passesStrictWideFeedGate(
          workId: ranked.workId,
          score: adjustedScore,
          tags: effectiveTags,
          profile: profile,
          excludedIds: excludedIds,
          pageCount: resolvedPageCount,
          minPageCount: minPageCount,
          title: original.comic.title,
          discoverExclusions: discoverExclusions,
          discoverMetadata: discoverMetadataLookup?.call(ranked.workId),
        )) {
      if (ranked.workId > 0) {
        gatedOutIds.add(ranked.workId);
      }
      continue;
    }
    final updatedPick = DiscoveryPick(
      comic: original.comic,
      matchedTags: matchedTags,
      matchedCreators: original.matchedCreators,
      score: adjustedScore,
    );
    final listedUtc = original.comic.listedDate?.toUtc();
    final isOlderTier =
        listedUtc != null &&
        nowUtc.difference(listedUtc).inDays >= olderStratumMinAgeDays;
    final positiveKeys = <String>{
      for (final contribution in ranked.contributions)
        if (contribution.score > 0.0 && contribution.canonicalTag.isNotEmpty)
          contribution.canonicalTag,
    };
    final entry = _RerankEntry(
      pick: updatedPick,
      primaryKey: primaryKey,
      positiveKeys: positiveKeys,
      positiveMatchCount: ranked.positiveMatchCount,
      negativeMatchCount: ranked.negativeMatchCount,
      coarseIndex: ranked.inputIndex,
      isEnriched: isEnriched,
      isOlderTier: isOlderTier,
    );
    if (ranked.isExplicitlyDisliked) {
      disliked.add(entry);
    } else if (adjustedScore > 0.0) {
      if (priorSeenIds.contains(ranked.workId)) {
        seenPositives.add(entry);
      } else {
        unseenPositives.add(entry);
      }
    } else if (adjustedScore == 0.0) {
      neutrals.add(entry);
    } else {
      negatives.add(entry);
    }
  }

  final initialTagExposure = <String, int>{};
  for (final prior in priorPicks) {
    if (prior.score <= 0.0) {
      continue;
    }
    final seenPriorKeys = <String>{};
    for (final rawTag in prior.matchedTags) {
      final key = profile.tagKey(rawTag);
      if (key.isNotEmpty && seenPriorKeys.add(key)) {
        initialTagExposure[key] = (initialTagExposure[key] ?? 0) + 1;
      }
    }
  }

  final ordered = <DiscoveryPick>[
    ..._diversifyTier(unseenPositives, initialTagExposure: initialTagExposure),
    ..._diversifyTier(seenPositives, initialTagExposure: initialTagExposure),
    ..._diversifyTier(neutrals),
    ..._diversifyTier(negatives),
    ..._diversifyTier(disliked),
  ];

  if (!filterLowScore) {
    return _RerankOutput(
      picks: List<DiscoveryPick>.unmodifiable(ordered),
      excludedIds: excludedIds,
    );
  }
  final filtered = filterLowWeightDiscoveryPicks(
    picks: ordered,
    enrichedIds: resolvedTagsById.keys.toSet(),
  );
  final combinedFilteredIds = <int>{...gatedOutIds, ...filtered.filteredIds};
  return _RerankOutput(
    picks: List<DiscoveryPick>.unmodifiable(filtered.kept),
    excludedIds: excludedIds,
    filteredLowScoreCount: combinedFilteredIds.length,
    filteredLowScoreIds: Set<int>.unmodifiable(combinedFilteredIds),
  );
}

List<String> _buildMatchedTags({
  required RankedTagWork ranked,
  required DiscoveryPick original,
  required bool isEnriched,
  required List<String>? resolvedTags,
}) {
  if (!isEnriched) {
    return original.matchedTags;
  }
  final result = <String>[];
  final seen = <String>{};
  for (final c in ranked.contributions) {
    if (c.score <= 0.0) {
      continue;
    }
    final label = c.displayTag.trim().isNotEmpty
        ? c.displayTag.trim()
        : c.canonicalTag.trim();
    if (label.isNotEmpty && seen.add(label)) {
      result.add(label);
    }
  }
  return result;
}

/// Diversifies same-tier entries so tied scores never collapse into a pure
/// newest-first listing run of one dominant tag or one age stratum.
List<DiscoveryPick> _diversifyTier(
  List<_RerankEntry> entries, {
  Map<String, int> initialTagExposure = const <String, int>{},
}) {
  if (entries.length <= 1) {
    return <DiscoveryPick>[for (final e in entries) e.pick];
  }
  final remaining = List<_RerankEntry>.of(entries);
  final selected = <DiscoveryPick>[];
  final tagExposure = <String, int>{};
  final ubiquitousTags = <String>{};
  if (entries.length >= _ubiquitousRerankMinCandidates) {
    final counts = <String, int>{};
    for (final entry in entries) {
      for (final key in entry.positiveKeys) {
        counts[key] = (counts[key] ?? 0) + 1;
      }
    }
    for (final entry in counts.entries) {
      if (entry.value * 5 >= entries.length * 4) {
        ubiquitousTags.add(entry.key);
      }
    }
  }
  if (initialTagExposure.isNotEmpty) {
    for (final entry in initialTagExposure.entries) {
      if (entry.value > 0 && !ubiquitousTags.contains(entry.key)) {
        tagExposure[entry.key] = entry.value;
      }
    }
  }
  final routesByEntry = <_RerankEntry, List<String>>{};
  for (final entry in entries) {
    if (entry.pick.score <= 0.0) {
      routesByEntry[entry] = const <String>[];
      continue;
    }
    final positive = entry.positiveKeys.toList()..sort();
    final specific = <String>[];
    for (final key in positive) {
      if (!ubiquitousTags.contains(key)) {
        specific.add(key);
      }
    }
    routesByEntry[entry] = specific.isNotEmpty
        ? specific
        : (positive.isNotEmpty ? <String>[positive.first] : const <String>[]);
  }
  final activeFeedSize = math.min(entries.length, 150);
  final routeExposureLimit = math.max(1, (activeFeedSize / 3).ceil());

  var maxEnrichedPositive = 0.0;
  var maxUnenrichedPositive = 0.0;
  for (final entry in entries) {
    final score = entry.pick.score;
    if (score <= 0.0) {
      continue;
    }
    if (entry.isEnriched) {
      if (score > maxEnrichedPositive) {
        maxEnrichedPositive = score;
      }
    } else {
      if (score > maxUnenrichedPositive) {
        maxUnenrichedPositive = score;
      }
    }
  }
  final normalizeCohorts =
      maxEnrichedPositive > 0.0 && maxUnenrichedPositive > 0.0;

  double comparisonScore(_RerankEntry entry) {
    final score = entry.pick.score;
    if (!normalizeCohorts || score <= 0.0) {
      return score;
    }
    final cohortMax = entry.isEnriched
        ? maxEnrichedPositive
        : maxUnenrichedPositive;
    return cohortMax > 0.0 ? score / cohortMax : score;
  }

  var strongestPositiveScore = 0.0;
  var strongestSingleTagScore = 0.0;
  for (final entry in entries) {
    final score = comparisonScore(entry);
    if (score <= 0.0) {
      continue;
    }
    if (score > strongestPositiveScore) {
      strongestPositiveScore = score;
    }
    final tagCount = entry.positiveMatchCount > 1
        ? entry.positiveMatchCount
        : 1;
    final singleEquiv = normalizeCohorts ? score : (score / tagCount);
    if (singleEquiv > strongestSingleTagScore) {
      strongestSingleTagScore = singleEquiv;
    }
  }
  final multiTagOlderFloor = strongestPositiveScore * 0.5;
  final singleTagOlderFloor = strongestSingleTagScore * 0.5;
  bool qualifiesForOlderSlot(_RerankEntry entry) {
    if (!entry.isOlderTier || entry.pick.score <= 0.0) {
      return false;
    }
    final floor = entry.positiveMatchCount <= 1
        ? singleTagOlderFloor
        : multiTagOlderFloor;
    return comparisonScore(entry) >= floor;
  }

  String lastPrimaryKey = '';
  bool? lastWasOlderTier;
  var olderSelectedCount = 0;
  const olderSlotCadence = 6;
  const maxPeriodicOlderSlot = 150;

  while (remaining.isNotEmpty) {
    final slotIndex = selected.length;
    final isOlderCadenceSlot =
        slotIndex < maxPeriodicOlderSlot &&
        (slotIndex + 1) % olderSlotCadence == 0;
    final expectedOlderCount = (slotIndex + 1) ~/ olderSlotCadence;
    final reserveOlderSlot =
        isOlderCadenceSlot && olderSelectedCount < expectedOlderCount;
    var bestIdx = -1;
    var bestEff = double.negativeInfinity;
    if (reserveOlderSlot) {
      for (var i = 0; i < remaining.length; i++) {
        final candidate = remaining[i];
        if (!qualifiesForOlderSlot(candidate)) {
          continue;
        }
        final eff = _effectiveTierScore(
          candidate,
          tagExposure,
          routesByEntry[candidate]!,
          baseScoreOverride: comparisonScore(candidate),
        );
        if (bestIdx < 0 ||
            _isBetterCandidate(
              candidate,
              eff,
              remaining[bestIdx],
              bestEff,
              lastPrimaryKey,
              lastWasOlderTier,
              normalizeCohorts: normalizeCohorts,
              candComparisonScore: comparisonScore(candidate),
              bestComparisonScore: comparisonScore(remaining[bestIdx]),
            )) {
          bestIdx = i;
          bestEff = eff;
        }
      }
    }
    if (bestIdx < 0) {
      bestIdx = 0;
      bestEff = _effectiveTierScore(
        remaining[0],
        tagExposure,
        routesByEntry[remaining[0]]!,
        baseScoreOverride: comparisonScore(remaining[0]),
      );
      for (var i = 1; i < remaining.length; i++) {
        final candidate = remaining[i];
        final eff = _effectiveTierScore(
          candidate,
          tagExposure,
          routesByEntry[candidate]!,
          baseScoreOverride: comparisonScore(candidate),
        );
        if (_isBetterCandidate(
          candidate,
          eff,
          remaining[bestIdx],
          bestEff,
          lastPrimaryKey,
          lastWasOlderTier,
          normalizeCohorts: normalizeCohorts,
          candComparisonScore: comparisonScore(candidate),
          bestComparisonScore: comparisonScore(remaining[bestIdx]),
        )) {
          bestIdx = i;
          bestEff = eff;
        }
      }

      final currentBest = remaining[bestIdx];
      final bestRoutes = routesByEntry[currentBest]!;
      if (currentBest.pick.score > 0.0 &&
          _hasSaturatedRoute(bestRoutes, tagExposure, routeExposureLimit)) {
        final qualityFloor = comparisonScore(currentBest) * 0.80;
        var alternativeIdx = -1;
        var alternativeEff = double.negativeInfinity;
        for (var i = 0; i < remaining.length; i++) {
          final candidate = remaining[i];
          final routes = routesByEntry[candidate]!;
          if (comparisonScore(candidate) < qualityFloor ||
              _hasSaturatedRoute(routes, tagExposure, routeExposureLimit)) {
            continue;
          }
          final eff = _effectiveTierScore(
            candidate,
            tagExposure,
            routes,
            baseScoreOverride: comparisonScore(candidate),
          );
          if (alternativeIdx < 0 ||
              _isBetterCandidate(
                candidate,
                eff,
                remaining[alternativeIdx],
                alternativeEff,
                lastPrimaryKey,
                lastWasOlderTier,
                normalizeCohorts: normalizeCohorts,
                candComparisonScore: comparisonScore(candidate),
                bestComparisonScore: comparisonScore(remaining[alternativeIdx]),
              )) {
            alternativeIdx = i;
            alternativeEff = eff;
          }
        }
        if (alternativeIdx >= 0) {
          bestIdx = alternativeIdx;
        }
      }
    }
    final picked = remaining.removeAt(bestIdx);
    selected.add(picked.pick);
    if (picked.isOlderTier && picked.pick.score > 0.0) {
      olderSelectedCount++;
    }
    // Exposure is occurrence-based: a multi-tag work increments every
    // meaningful positive route, not an arbitrarily assigned quota route.
    for (final route in routesByEntry[picked]!) {
      tagExposure[route] = (tagExposure[route] ?? 0) + 1;
    }
    if (picked.primaryKey.isNotEmpty) {
      lastPrimaryKey = picked.primaryKey;
    } else {
      lastPrimaryKey = '';
    }
    lastWasOlderTier = picked.isOlderTier;
  }
  return selected;
}

bool _hasSaturatedRoute(
  List<String> routes,
  Map<String, int> tagExposure,
  int limit,
) {
  for (final route in routes) {
    if ((tagExposure[route] ?? 0) >= limit) {
      return true;
    }
  }
  return false;
}

double _effectiveTierScore(
  _RerankEntry entry,
  Map<String, int> tagExposure,
  List<String> routes, {
  double? baseScoreOverride,
}) {
  final score = baseScoreOverride ?? entry.pick.score;
  if (score <= 0.0 || routes.isEmpty) {
    return score;
  }
  var exposure = 0;
  for (final route in routes) {
    final candidateExposure = tagExposure[route] ?? 0;
    if (candidateExposure > exposure) {
      exposure = candidateExposure;
    }
  }
  return score / (1.0 + _tieDiversityDecay * exposure);
}

bool _isBetterCandidate(
  _RerankEntry candidate,
  double candEff,
  _RerankEntry best,
  double bestEff,
  String lastPrimaryKey,
  bool? lastWasOlderTier, {
  bool normalizeCohorts = false,
  double? candComparisonScore,
  double? bestComparisonScore,
}) {
  final byEff = candEff.compareTo(bestEff);
  if (byEff != 0) {
    return byEff > 0;
  }
  if (normalizeCohorts) {
    final byNormalized = (candComparisonScore ?? candidate.pick.score)
        .compareTo(bestComparisonScore ?? best.pick.score);
    if (byNormalized != 0) {
      return byNormalized > 0;
    }
    if (candidate.isEnriched != best.isEnriched) {
      return candidate.isEnriched;
    }
  } else {
    final byRawScore = candidate.pick.score.compareTo(best.pick.score);
    if (byRawScore != 0) {
      return byRawScore > 0;
    }
  }
  final byPosCount = candidate.positiveMatchCount.compareTo(
    best.positiveMatchCount,
  );
  if (byPosCount != 0) {
    return byPosCount > 0;
  }
  final byNegCount = candidate.negativeMatchCount.compareTo(
    best.negativeMatchCount,
  );
  if (byNegCount != 0) {
    return byNegCount < 0;
  }
  if (lastPrimaryKey.isNotEmpty && candidate.primaryKey != best.primaryKey) {
    final candRepeats = candidate.primaryKey == lastPrimaryKey;
    final bestRepeats = best.primaryKey == lastPrimaryKey;
    if (candRepeats != bestRepeats) {
      return !candRepeats;
    }
  }
  if (lastWasOlderTier != null && candidate.isOlderTier != best.isOlderTier) {
    // Alternate age strata on ties so both fresh and older works surface.
    return candidate.isOlderTier != lastWasOlderTier;
  }
  if (candidate.isEnriched != best.isEnriched) {
    return candidate.isEnriched;
  }
  final byCoarse = candidate.coarseIndex.compareTo(best.coarseIndex);
  if (byCoarse != 0) {
    return byCoarse < 0;
  }
  return candidate.pick.comic.id.compareTo(best.pick.comic.id) < 0;
}

class _RerankEntry {
  final DiscoveryPick pick;
  final String primaryKey;
  final Set<String> positiveKeys;
  final int positiveMatchCount;
  final int negativeMatchCount;
  final int coarseIndex;
  final bool isEnriched;
  final bool isOlderTier;

  const _RerankEntry({
    required this.pick,
    required this.primaryKey,
    required this.positiveKeys,
    required this.positiveMatchCount,
    required this.negativeMatchCount,
    required this.coarseIndex,
    required this.isEnriched,
    this.isOlderTier = false,
  });
}

List<String> _cleanTagList(Iterable<String> raw) {
  final result = <String>[];
  final seen = <String>{};
  for (final item in raw) {
    final cleaned = item.trim();
    if (cleaned.isNotEmpty && seen.add(cleaned)) {
      result.add(cleaned);
    }
  }
  return result;
}
