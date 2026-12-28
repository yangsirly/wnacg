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
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/lab/discover/creator_watch.dart'
    show PreparedCreatorWatchMatcher, WatchedArtist;
import 'package:wnacg/lab/discover/discover_filter.dart'
    show DiscoverDetailMetadata;
import 'package:wnacg/lab/discover/discover_matcher.dart'
    show discoverMatcherProvider;

import 'comic_tag_cache.dart';
import 'discover_exclusion_bridge.dart';
import 'discovery_mixer.dart';
import 'folder_analysis_task.dart' show folderAnalysisRetryAfter;
import 'recommend_helpers.dart';
import 'recommend_request_governor.dart';
import 'tag_engine.dart';
import 'wide_discovery_rank.dart'
    show
        WideDiscoverySessionConfig,
        computeOlderStratumRelevanceFloor,
        meetsOlderStratumRelevanceFloor;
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
const int _favoriteQualityFreshRampDays = 7;
const double _favoriteQualityMinFactor = 0.90;
const double _favoriteQualityMaxFactor = 1.45;
const double _favoriteQualityUpSlope = 0.12;
const double _favoriteQualityDownSlope = 0.04;

/// Computes an empirically calibrated asymmetric age-adjusted favorite quality
/// multiplier.
///
/// Calibration based on anonymous proxy sampling of `www.wnacg.buzz` (2026-12-20):
/// - 0–1d: fav 16–56 (missing label on brand-new upload -> `null`)
/// - ~58d (2m): fav 96
/// - ~94d (3m): fav 52–1030
/// - ~196d (6m): fav 529
/// - ~891d (29m): fav 111–703
///
/// Returns `1.0` when [favoriteCount] is absent/null (safe degradation).
/// Uses a flatter age baseline stabilizing around ~160 favorites at 730 days,
/// dampens early-age noise during the first 7 days, and applies an asymmetric
/// `[0.90, 1.45]` curve so standout older classics earn a bounded upward lift
/// while moderate-favorite older niche works avoid steep penalties.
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
  var ageConfidence = 1.0;
  if (hasAge) {
    final ref = (nowUtc ?? DateTime.now()).toUtc();
    final refDay = DateTime.utc(ref.year, ref.month, ref.day);
    final itemUtc = listedDate.toUtc();
    final itemDay = DateTime.utc(itemUtc.year, itemUtc.month, itemUtc.day);
    final rawAgeDays = math.max(0, refDay.difference(itemDay).inDays);
    final cappedAgeDays = math.min(rawAgeDays, _favoriteQualityAgeCapDays);
    expectedFav = 25.0 + 5.0 * math.sqrt(cappedAgeDays);
    if (rawAgeDays < _favoriteQualityFreshRampDays) {
      ageConfidence =
          0.25 + 0.75 * (rawAgeDays / _favoriteQualityFreshRampDays);
    }
  } else {
    expectedFav = 100.0;
    ageConfidence = 0.5;
  }
  final ratio = (favoriteCount + 1.0) / (expectedFav + 1.0);
  final log2Ratio = math.log(ratio) / math.ln2;
  final slope = log2Ratio >= 0.0
      ? _favoriteQualityUpSlope
      : _favoriteQualityDownSlope;
  final rawFactor = (1.0 + slope * log2Ratio)
      .clamp(_favoriteQualityMinFactor, _favoriteQualityMaxFactor)
      .toDouble();
  return 1.0 + ageConfidence * (rawFactor - 1.0);
}

/// Reason why [enrichAndRerankDiscoveryPicks] finished.
enum DetailEnrichStopReason {
  completed,
  budgetZero,
  budgetExhausted,
  rateLimited,
  siteBlocked,
  transientFailure,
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

  /// Returns a copy preserving all progress, telemetry, and metadata fields
  /// except those explicitly overridden.
  DetailEnrichProgress copyWith({
    int? cacheHits,
    int? fetchedCount,
    int? emptyTagCount,
    int? fetchAttempted,
    int? budget,
    int? totalTargets,
    int? olderCandidateCount,
    int? olderEnrichedCount,
    int? failedCount,
    int? excludedCount,
    int? filteredLowScoreCount,
    bool? rateLimited,
    bool? cancelled,
    bool? cacheCorrupted,
    String? cacheErrorMessage,
    Duration? retryAfterApplied,
    int? retryCountdownSeconds,
    int? retryAttempt,
    int? maxRetryAttempts,
    bool? analyzeAll,
    String? lastErrorMessage,
    DetailEnrichPhase? phase,
    DetailEnrichStopReason? stopReason,
    bool? isProgressOnly,
    List<DiscoveryPick>? picks,
    Set<int>? enrichedIds,
    Set<int>? excludedIds,
    Set<int>? filteredLowScoreIds,
    Map<int, List<String>>? resolvedTagsById,
    Map<int, int>? resolvedPageCountById,
    Map<int, int>? resolvedFavoriteCountById,
  }) {
    return DetailEnrichProgress(
      cacheHits: cacheHits ?? this.cacheHits,
      fetchedCount: fetchedCount ?? this.fetchedCount,
      emptyTagCount: emptyTagCount ?? this.emptyTagCount,
      fetchAttempted: fetchAttempted ?? this.fetchAttempted,
      budget: budget ?? this.budget,
      totalTargets: totalTargets ?? this.totalTargets,
      olderCandidateCount: olderCandidateCount ?? this.olderCandidateCount,
      olderEnrichedCount: olderEnrichedCount ?? this.olderEnrichedCount,
      failedCount: failedCount ?? this.failedCount,
      excludedCount: excludedCount ?? this.excludedCount,
      filteredLowScoreCount:
          filteredLowScoreCount ?? this.filteredLowScoreCount,
      rateLimited: rateLimited ?? this.rateLimited,
      cancelled: cancelled ?? this.cancelled,
      cacheCorrupted: cacheCorrupted ?? this.cacheCorrupted,
      cacheErrorMessage: cacheErrorMessage ?? this.cacheErrorMessage,
      retryAfterApplied: retryAfterApplied ?? this.retryAfterApplied,
      retryCountdownSeconds:
          retryCountdownSeconds ?? this.retryCountdownSeconds,
      retryAttempt: retryAttempt ?? this.retryAttempt,
      maxRetryAttempts: maxRetryAttempts ?? this.maxRetryAttempts,
      analyzeAll: analyzeAll ?? this.analyzeAll,
      lastErrorMessage: lastErrorMessage ?? this.lastErrorMessage,
      phase: phase ?? this.phase,
      stopReason: stopReason ?? this.stopReason,
      isProgressOnly: isProgressOnly ?? this.isProgressOnly,
      picks: picks ?? this.picks,
      enrichedIds: enrichedIds ?? this.enrichedIds,
      excludedIds: excludedIds ?? this.excludedIds,
      filteredLowScoreIds: filteredLowScoreIds ?? this.filteredLowScoreIds,
      resolvedTagsById: resolvedTagsById ?? this.resolvedTagsById,
      resolvedPageCountById:
          resolvedPageCountById ?? this.resolvedPageCountById,
      resolvedFavoriteCountById:
          resolvedFavoriteCountById ?? this.resolvedFavoriteCountById,
    );
  }

  /// Human-readable phase label for async progress display.
  String get stageLabel => switch (phase) {
    DetailEnrichPhase.cacheLookup => '读取已有标签',
    DetailEnrichPhase.fetchingDetails => '补充作品标签',
    DetailEnrichPhase.waitingRateLimit =>
      retryCountdownSeconds > 0
          ? '站点请求较忙，$retryCountdownSeconds 秒后自动继续'
          : '站点请求较忙，请稍候',
    DetailEnrichPhase.reranking => '整理排序',
    DetailEnrichPhase.finished => switch (stopReason) {
      DetailEnrichStopReason.cancelled => '已停止',
      DetailEnrichStopReason.rateLimited => '已暂停（站点较忙）',
      DetailEnrichStopReason.siteBlocked => '已停止（站点限制）',
      DetailEnrichStopReason.transientFailure => '已暂停（分流异常）',
      DetailEnrichStopReason.allFailed => '未能获取标签',
      _ => '已完成',
    },
  };

  /// Human-readable one-line status summary for the discovery UI.
  String formatStatusSummary() {
    final parts = <String>[];
    final updatedCount = cacheHits + fetchedCount;
    if (updatedCount > 0) {
      parts.add('更新了 $updatedCount 本作品标签');
    }
    if (olderEnrichedCount > 0) {
      parts.add('含较早作品 $olderEnrichedCount 本');
    }
    if (excludedCount > 0) {
      parts.add('排除含屏蔽标签 $excludedCount 本');
    }
    if (filteredLowScoreCount > 0) {
      parts.add('已过滤不太符合的 $filteredLowScoreCount 本');
    }
    if (failedCount > 0) {
      parts.add('另有 $failedCount 本暂未获取到标签，已保留原结果');
    }
    final prefix = switch (stopReason) {
      DetailEnrichStopReason.rateLimited => '站点请求较忙，已暂停整理并保留已有结果',
      DetailEnrichStopReason.siteBlocked =>
        lastErrorMessage ?? '触发站点安全限制，已停止详情补全并保留已有结果',
      DetailEnrichStopReason.transientFailure =>
        lastErrorMessage ?? '当前分流响应异常，已暂停详情补全并保留已有结果',
      DetailEnrichStopReason.cancelled => '已停止精准整理，已保留已有结果',
      DetailEnrichStopReason.allFailed => '未能获取作品标签，已保留现有结果',
      DetailEnrichStopReason.nothingToEnrich => '暂无需要补充标签的作品',
      DetailEnrichStopReason.budgetZero =>
        cacheHits > 0 ? '已完成本轮精准整理，已使用已有标签重排' : '当前未开启标签补充，已保留现有结果',
      DetailEnrichStopReason.budgetExhausted =>
        analyzeAll ? '已完成本轮分批分析，再次点击「全量分析」可继续剩余作品' : '已完成本轮精准整理',
      DetailEnrichStopReason.completed => '已完成精准整理',
    };
    final base = parts.isEmpty ? prefix : '$prefix，${parts.join('，')}';
    final notices = <String>[];
    if (cacheCorrupted) {
      notices.add('本地标签数据异常，已跳过保存以保留原数据');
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
  int? minPageCount,
  WideDiscoverySessionConfig sessionConfig =
      WideDiscoverySessionConfig.defaults,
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
      ? ((maxBudget != null && maxBudget > 0)
            ? math.min(coarsePicks.length, maxBudget)
            : coarsePicks.length)
      : ((maxBudget == null || maxBudget <= 0)
            ? maxDetailEnrichBudget
            : maxBudget);
  final effectiveBudget = enrichAllCandidates
      ? ((maxBudget != null && maxBudget > 0)
            ? (maxUncachedRequests <= 0
                  ? 0
                  : math.min(maxUncachedRequests, budgetCeiling))
            : coarsePicks.length)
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
  var transientFailure = false;
  var cancelled = !isCurrent();
  String? cacheErrorMessage;
  Duration? retryAfterApplied;
  String? lastErrorMessage;

  final nowUtc = nowMs != null
      ? DateTime.fromMillisecondsSinceEpoch(nowMs, isUtc: true)
      : DateTime.now().toUtc();

  final effectiveMinPageCount = minPageCount ?? sessionConfig.minPageCount;
  final effectiveOlderMinAgeDays = sessionConfig.olderStratumMinAgeDays;
  final rerankSession = _RerankSessionState(
    ageDays: sessionConfig.olderStratumMinAgeDays,
    profile: profile,
    coarsePicks: coarsePicks,
    priorPicks: priorPicks,
    watchedArtists: watchedArtists,
    nowUtc: nowUtc,
  );

  bool isOlderCandidate(DiscoveryPick pick) =>
      rerankSession.isOlderTier(pick.comic.id, pick);

  final olderCandidateCount = coarsePicks.where(isOlderCandidate).length;
  final clampedBudget = tapBudget != null
      ? math.min(effectiveBudget, tapBudget.remaining)
      : effectiveBudget;
  final effectiveTargetBudget = clampedBudget < 0 ? 0 : clampedBudget;
  final targetsToFetch = stratifyOlderCandidates
      ? selectEnrichTargets(
          uncachedTargets: uncachedTargets,
          budget: effectiveTargetBudget,
          nowUtc: nowUtc,
          minAgeDays: effectiveOlderMinAgeDays,
          olderQuotaRatio: sessionConfig.olderEnrichQuotaRatio,
        )
      : (uncachedTargets.length <= effectiveTargetBudget
            ? uncachedTargets
            : uncachedTargets.sublist(0, effectiveTargetBudget));

  final displayBudget = enrichAllCandidates
      ? targetsToFetch.length
      : effectiveTargetBudget;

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
      minPageCount: effectiveMinPageCount,
      sessionConfig: sessionConfig,
      tagMaxPages: tagMaxPages,
      priorSeenIds: priorSeenIds,
      priorPicks: priorPicks,
      watchedArtists: watchedArtists,
      nowUtc: nowUtc,
      engine: engine,
      discoverExclusions: discoverExclusions,
      discoverMetadataLookup: discoverMetadataLookup,
      sessionState: rerankSession,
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

  var tapBudgetExhausted = false;

  Future<bool> handleRateLimitRetry(
    Duration? serverRetryAfter,
    int currentAttempt,
  ) async {
    if (!retryOnRateLimit ||
        currentAttempt >= safeMaxRateLimitRetries ||
        (tapBudget != null && tapBudget.isExhausted)) {
      return false;
    }
    final governorCooldown = governor?.remainingCooldown(siteOrigin);
    final requiredCooldown = governorCooldown ?? serverRetryAfter;
    if (requiredCooldown != null &&
        requiredCooldown > safeMaxRateLimitBackoff) {
      final label = formatRetryAfterLabel(requiredCooldown);
      lastErrorMessage = '站点请求较忙（需等待约 $label），已暂停整理并保留已有结果';
      return false;
    }
    final nextAttempt = currentAttempt + 1;
    final baseSeconds = 5 * (1 << (nextAttempt - 1));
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
        '站点请求较忙，稍后将自动继续（第 $nextAttempt/$safeMaxRateLimitRetries 次）';
    final ok = await waitRateLimitBackoff(wait, attempt: nextAttempt);
    if (!ok) {
      cancelled = true;
      return false;
    }
    if (governor != null && governor.isCircuitOpen(siteOrigin)) {
      for (var tail = 0; tail < 3; tail++) {
        final stillLeft = governor.remainingCooldown(siteOrigin);
        if (stillLeft == null || stillLeft <= Duration.zero) {
          break;
        }
        if (stillLeft > const Duration(seconds: 2)) {
          break;
        }
        final tailOk = await cancellableSleep(stillLeft);
        if (!tailOk) {
          cancelled = true;
          return false;
        }
        if (!governor.isCircuitOpen(siteOrigin)) {
          break;
        }
      }
      if (governor.isCircuitOpen(siteOrigin)) {
        final rem = governor.remainingCooldown(siteOrigin);
        lastErrorMessage = rem != null && rem > Duration.zero
            ? '站点请求较忙（需等待约 ${formatRetryAfterLabel(rem)}），已暂停整理并保留已有结果'
            : '站点请求较忙，已暂停整理并保留已有结果';
        return false;
      }
    }
    return true;
  }

  for (final target in targetsToFetch) {
    if (!isCurrent()) {
      cancelled = true;
      break;
    }
    if (rateLimited || siteBlocked || transientFailure || tapBudgetExhausted) {
      break;
    }
    if (tapBudget != null && tapBudget.isExhausted) {
      tapBudgetExhausted = true;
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
    var targetDispatched = false;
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
          Duration? rateLimitCooldownOverride;
          if (retryOnRateLimit && workRetryAttempt < safeMaxRateLimitRetries) {
            final baseWait = Duration(seconds: 5 * (1 << workRetryAttempt));
            rateLimitCooldownOverride = baseWait > safeMaxRateLimitBackoff
                ? safeMaxRateLimitBackoff
                : baseWait;
          }
          fetched = await governor.run(
            origin: siteOrigin,
            action: performFetch,
            isCurrent: isCurrent,
            tapBudget: tapBudget,
            minIntervalOverride: delay > governor.minInterval ? delay : null,
            rateLimitCooldownOverride: rateLimitCooldownOverride,
          );
          targetDispatched = true;
        } else {
          if (tapBudget != null && !tapBudget.tryConsume()) {
            if (!targetDispatched) {
              fetchAttempted--;
            } else {
              failedCount++;
            }
            tapBudgetExhausted = true;
            break;
          }
          targetDispatched = true;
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
        if (!targetDispatched) {
          fetchAttempted--;
        }
        cancelled = true;
        break;
      } on RecommendGovernorBudgetExhaustedException {
        if (!targetDispatched) {
          fetchAttempted--;
        } else {
          failedCount++;
        }
        tapBudgetExhausted = true;
        break;
      } on RecommendGovernorCircuitOpenException catch (error) {
        if (error.cause != null) {
          targetDispatched = true;
        }
        if (error.isRateLimited) {
          final clamped = clampRetryAfter(error.retryAfter, safeRetryCap);
          if (clamped != null) {
            retryAfterApplied = clamped;
          }
          if (tapBudget != null && tapBudget.isExhausted) {
            tapBudgetExhausted = true;
            if (targetDispatched) {
              failedCount++;
            } else {
              fetchAttempted--;
            }
            break;
          }
          final shouldRetry = await handleRateLimitRetry(
            error.retryAfter,
            workRetryAttempt,
          );
          if (cancelled) {
            if (!targetDispatched) {
              fetchAttempted--;
            }
            break;
          }
          if (shouldRetry) {
            if (tapBudget != null && tapBudget.isExhausted) {
              tapBudgetExhausted = true;
              if (targetDispatched) {
                failedCount++;
              } else {
                fetchAttempted--;
              }
              break;
            }
            workRetryAttempt++;
            continue;
          }
          rateLimited = true;
          lastErrorMessage ??= '站点请求较忙，已暂停整理并保留已有结果';
        } else if (error.isTransientFailure) {
          transientFailure = true;
          lastErrorMessage = '当前分流响应异常，已暂停详情补全并保留已有结果';
        } else {
          siteBlocked = true;
          lastErrorMessage = '触发站点安全限制，已停止详情补全并保留已有结果';
        }
        if (targetDispatched) {
          failedCount++;
        } else {
          fetchAttempted--;
        }
        break;
      } catch (error) {
        targetDispatched = true;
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
          if (tapBudget != null && tapBudget.isExhausted) {
            tapBudgetExhausted = true;
            failedCount++;
            break;
          }
          final shouldRetry = await handleRateLimitRetry(
            serverRetryAfter,
            workRetryAttempt,
          );
          if (cancelled) {
            break;
          }
          if (shouldRetry) {
            if (tapBudget != null && tapBudget.isExhausted) {
              tapBudgetExhausted = true;
              failedCount++;
              break;
            }
            workRetryAttempt++;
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
        if (governor != null &&
            governor.circuitTripReason(siteOrigin) ==
                RecommendCircuitTripReason.transientFailure) {
          transientFailure = true;
          lastErrorMessage = '当前分流响应异常，已暂停详情补全并保留已有结果';
        }
        break;
      }
    }

    if (cancelled ||
        rateLimited ||
        siteBlocked ||
        transientFailure ||
        tapBudgetExhausted) {
      break;
    }

    final latestTags = resolvedTagsById[workId];
    if (latestTags != null &&
        latestTags.isNotEmpty &&
        profile.excludedTags.isNotEmpty) {
      for (final rawTag in latestTags) {
        if (profile.excludedTags.contains(profile.tagKey(rawTag))) {
          immediateExcludedIds.add(workId);
          break;
        }
      }
    }

    itemsSinceLastRerank++;
    final shouldRerankNow =
        rerankOnEachItem ||
        lastReranked == null ||
        (!enrichAllCandidates && immediateExcludedIds.isNotEmpty) ||
        itemsSinceLastRerank >= effectiveBatchSize;
    if (shouldRerankNow) {
      final snap = buildSnapshot(
        DetailEnrichStopReason.completed,
        phase: DetailEnrichPhase.fetchingDetails,
      );
      lastReranked = snap;
      itemsSinceLastRerank = 0;
      immediateExcludedIds.clear();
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
  } else if (transientFailure) {
    stopReason = DetailEnrichStopReason.transientFailure;
  } else if (tapBudgetExhausted) {
    stopReason = DetailEnrichStopReason.budgetExhausted;
  } else if (fetchAttempted > 0 &&
      fetchedCount == 0 &&
      emptyTagCount == 0 &&
      failedCount == fetchAttempted &&
      cacheHits == 0) {
    stopReason = DetailEnrichStopReason.allFailed;
  } else if (effectiveTargetBudget == 0 && uncachedTargets.isNotEmpty) {
    stopReason = (tapBudget != null && tapBudget.isExhausted)
        ? DetailEnrichStopReason.budgetExhausted
        : DetailEnrichStopReason.budgetZero;
  } else if (uncachedTargets.length > effectiveTargetBudget) {
    stopReason = DetailEnrichStopReason.budgetExhausted;
  } else if (cacheHits == 0 && uncachedTargets.isEmpty) {
    stopReason = DetailEnrichStopReason.nothingToEnrich;
  } else {
    stopReason = DetailEnrichStopReason.completed;
  }

  if (lastReranked != null &&
      itemsSinceLastRerank == 0 &&
      immediateExcludedIds.isEmpty) {
    return DetailEnrichProgress(
      cacheHits: cacheHits,
      fetchedCount: fetchedCount,
      emptyTagCount: emptyTagCount,
      fetchAttempted: fetchAttempted,
      budget: displayBudget,
      totalTargets: targetsToFetch.length,
      olderCandidateCount: olderCandidateCount,
      olderEnrichedCount: lastReranked.olderEnrichedCount,
      failedCount: failedCount,
      excludedCount: lastReranked.excludedCount,
      filteredLowScoreCount: lastReranked.filteredLowScoreCount,
      rateLimited: rateLimited,
      cancelled: cancelled,
      cacheCorrupted: cacheCorrupted,
      cacheErrorMessage: cacheErrorMessage,
      retryAfterApplied: retryAfterApplied,
      retryCountdownSeconds: 0,
      retryAttempt: 0,
      maxRetryAttempts: retryOnRateLimit ? safeMaxRateLimitRetries : 0,
      analyzeAll: enrichAllCandidates,
      lastErrorMessage: lastErrorMessage,
      phase: DetailEnrichPhase.finished,
      stopReason: stopReason,
      isProgressOnly: false,
      picks: lastReranked.picks,
      enrichedIds: lastReranked.enrichedIds,
      excludedIds: lastReranked.excludedIds,
      filteredLowScoreIds: lastReranked.filteredLowScoreIds,
      resolvedTagsById: lastReranked.resolvedTagsById,
      resolvedPageCountById: lastReranked.resolvedPageCountById,
      resolvedFavoriteCountById: lastReranked.resolvedFavoriteCountById,
    );
  }

  return buildSnapshot(stopReason);
}

/// Session-scoped invariant data and lazy creator-watch boost memoization
/// hoisted out of [_rerankWithEngine] for a single
/// [enrichAndRerankDiscoveryPicks] run.
class _RerankSessionState {
  final List<WatchedArtist> _watchedArtists;
  final DateTime _nowUtc;
  final Map<int, DiscoveryPick> pickById;
  final Set<int> coarseIds;
  final Map<int, bool> isOlderTierById;
  final Map<String, int> initialTagExposure;

  PreparedCreatorWatchMatcher? _creatorMatcher;
  final Map<int, ({double boost, List<String> matchedCreators})>
  _creatorBoostByWorkId =
      <int, ({double boost, List<String> matchedCreators})>{};

  final int ageDays;
  _RerankSessionState({
    required this.ageDays,
    required TagPreferenceProfile profile,
    required List<DiscoveryPick> coarsePicks,
    required List<DiscoveryPick> priorPicks,
    required List<WatchedArtist> watchedArtists,
    required DateTime nowUtc,
  }) : _watchedArtists = watchedArtists,
       _nowUtc = nowUtc,
       pickById = <int, DiscoveryPick>{},
       coarseIds = <int>{},
       isOlderTierById = <int, bool>{},
       initialTagExposure = <String, int>{} {
    for (final pick in coarsePicks) {
      final id = pick.comic.id;
      pickById[id] = pick;
      if (id > 0) {
        coarseIds.add(id);
      }
      final listedUtc = pick.comic.listedDate?.toUtc();
      isOlderTierById[id] =
          listedUtc != null && nowUtc.difference(listedUtc).inDays >= ageDays;
    }
    for (final prior in priorPicks) {
      if (prior.score <= 0.0 || coarseIds.contains(prior.comic.id)) {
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
  }

  bool isOlderTier(int workId, DiscoveryPick pick) {
    final cached = isOlderTierById[workId];
    if (cached != null) {
      return cached;
    }
    final listedUtc = pick.comic.listedDate?.toUtc();
    return listedUtc != null && _nowUtc.difference(listedUtc).inDays >= ageDays;
  }

  ({double boost, List<String> matchedCreators}) creatorBoostFor(
    int workId,
    String title,
  ) {
    if (_watchedArtists.isEmpty) {
      return (boost: 0.0, matchedCreators: const <String>[]);
    }
    final cached = _creatorBoostByWorkId[workId];
    if (cached != null) {
      return cached;
    }
    final matcher = _creatorMatcher ??= PreparedCreatorWatchMatcher(
      _watchedArtists,
      zhConverter: discoverMatcherProvider.currentConverter,
    );
    final computed = matcher.scoreBoost(title);
    _creatorBoostByWorkId[workId] = computed;
    return computed;
  }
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
  int feedTargetCount = 20,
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
  var verifiedPositiveCount = 0;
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
    verifiedPositiveCount++;
    kept.add(pick);
  }
  if (deferredUnenriched.isNotEmpty) {
    if (feedTargetCount > 0 && verifiedPositiveCount >= feedTargetCount) {
      for (final pick in deferredUnenriched) {
        filteredCount++;
        if (pick.comic.id > 0) {
          filteredIds.add(pick.comic.id);
        }
      }
    } else {
      kept.addAll(deferredUnenriched);
    }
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
  final targetLimit = math.min(budget, uncachedTargets.length);
  final olderEntries = <({DiscoveryPick pick, int coarseIndex})>[];
  final freshOrUndated = <DiscoveryPick>[];
  for (var i = 0; i < uncachedTargets.length; i++) {
    final pick = uncachedTargets[i];
    final listed = pick.comic.listedDate?.toUtc();
    if (listed != null && nowUtc.difference(listed).inDays >= minAgeDays) {
      olderEntries.add((pick: pick, coarseIndex: i));
    } else {
      freshOrUndated.add(pick);
    }
  }
  if (olderEntries.isEmpty) {
    return uncachedTargets.sublist(0, targetLimit);
  }
  olderEntries.sort((a, b) {
    final byScore = b.pick.score.compareTo(a.pick.score);
    if (byScore != 0) {
      return byScore;
    }
    return a.coarseIndex.compareTo(b.coarseIndex);
  });
  final older = <DiscoveryPick>[for (final entry in olderEntries) entry.pick];
  final olderTargetCount = olderQuotaRatio <= 0
      ? 0
      : math.min(
          older.length,
          math.max(1, (targetLimit * olderQuotaRatio).floor()),
        );
  final freshTargetLimit = targetLimit - olderTargetCount;
  final selected = <DiscoveryPick>[];
  final selectedIds = <int>{};
  var freshIdx = 0;
  var freshSelected = 0;
  var olderIdx = 0;
  // Interleave fresh high-relevance candidates with older-stratum candidates
  // so partial/cancelled runs also surface both fresh and older works while
  // strictly guaranteeing the older-stratum quota.
  while (selected.length < targetLimit &&
      (olderIdx < olderTargetCount ||
          (freshIdx < freshOrUndated.length &&
              freshSelected < freshTargetLimit))) {
    for (
      var i = 0;
      i < 2 &&
          selected.length < targetLimit &&
          freshSelected < freshTargetLimit;
      i++
    ) {
      if (freshIdx < freshOrUndated.length) {
        final pick = freshOrUndated[freshIdx++];
        if (selectedIds.add(pick.comic.id)) {
          selected.add(pick);
          freshSelected++;
        }
      }
    }
    if (selected.length < targetLimit && olderIdx < olderTargetCount) {
      final pick = older[olderIdx++];
      if (selectedIds.add(pick.comic.id)) {
        selected.add(pick);
      }
    }
    if (selected.length < targetLimit &&
        (freshIdx >= freshOrUndated.length ||
            freshSelected >= freshTargetLimit) &&
        olderIdx < older.length &&
        olderIdx >= olderTargetCount) {
      final pick = older[olderIdx++];
      if (selectedIds.add(pick.comic.id)) {
        selected.add(pick);
      }
    }
  }
  // Fill any remaining budget slots with remaining uncached targets in order.
  for (final pick in uncachedTargets) {
    if (selected.length >= targetLimit) {
      break;
    }
    if (selectedIds.add(pick.comic.id)) {
      selected.add(pick);
    }
  }
  return selected;
}

/// Synchronously re-scores and re-diversifies [coarsePicks] locally using
/// already-resolved Stage-2 detail metadata from [previousResult] under
/// [sessionConfig], issuing zero network requests.
DetailEnrichProgress rerankWideDetailEnrichmentLocally({
  required DetailEnrichProgress previousResult,
  required TagPreferenceProfile profile,
  required List<DiscoveryPick> coarsePicks,
  WideDiscoverySessionConfig sessionConfig =
      WideDiscoverySessionConfig.defaults,
  bool applyFavoriteQuality = true,
  bool applyTagRarity = true,
  bool filterLowScore = true,
  int? minPageCount,
  Map<String, int>? tagMaxPages,
  Set<int> priorSeenIds = const <int>{},
  List<DiscoveryPick> priorPicks = const <DiscoveryPick>[],
  List<WatchedArtist> watchedArtists = const <WatchedArtist>[],
  DateTime? nowUtc,
  BridgedDiscoverExclusions? discoverExclusions,
  DiscoverDetailMetadata? Function(int workId)? discoverMetadataLookup,
}) {
  final effectiveNowUtc = nowUtc ?? DateTime.now().toUtc();
  final effectiveMinPageCount = minPageCount ?? sessionConfig.minPageCount;
  final reranked = _rerankWithEngine(
    profile: profile,
    coarsePicks: coarsePicks,
    resolvedTagsById: previousResult.resolvedTagsById,
    resolvedPageCountById: previousResult.resolvedPageCountById,
    resolvedFavoriteCountById: previousResult.resolvedFavoriteCountById,
    applyFavoriteQuality: applyFavoriteQuality,
    applyTagRarity: applyTagRarity,
    filterLowScore: filterLowScore,
    minPageCount: effectiveMinPageCount,
    sessionConfig: sessionConfig,
    tagMaxPages: tagMaxPages,
    priorSeenIds: priorSeenIds,
    priorPicks: priorPicks,
    watchedArtists: watchedArtists,
    nowUtc: effectiveNowUtc,
    engine: const TagRecommendationEngine(),
    discoverExclusions: discoverExclusions,
    discoverMetadataLookup: discoverMetadataLookup,
  );
  final validEnrichedIds = <int>{
    for (final id in previousResult.enrichedIds)
      if (previousResult.resolvedTagsById.containsKey(id)) id,
  };
  final mergedExcludedIds = <int>{
    ...previousResult.excludedIds,
    ...reranked.excludedIds,
  };
  return previousResult.copyWith(
    picks: reranked.picks,
    enrichedIds: Set<int>.unmodifiable(validEnrichedIds),
    excludedIds: Set<int>.unmodifiable(mergedExcludedIds),
    excludedCount: mergedExcludedIds.length,
    filteredLowScoreCount: reranked.filteredLowScoreCount,
    filteredLowScoreIds: reranked.filteredLowScoreIds,
  );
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
  WideDiscoverySessionConfig sessionConfig =
      WideDiscoverySessionConfig.defaults,
  Map<String, int>? tagMaxPages,
  Set<int> priorSeenIds = const <int>{},
  List<DiscoveryPick> priorPicks = const <DiscoveryPick>[],
  List<WatchedArtist> watchedArtists = const <WatchedArtist>[],
  required DateTime nowUtc,
  required TagRecommendationEngine engine,
  BridgedDiscoverExclusions? discoverExclusions,
  DiscoverDetailMetadata? Function(int workId)? discoverMetadataLookup,
  _RerankSessionState? sessionState,
}) {
  final state =
      sessionState ??
      _RerankSessionState(
        ageDays: sessionConfig.olderStratumMinAgeDays,
        profile: profile,
        coarsePicks: coarsePicks,
        priorPicks: priorPicks,
        watchedArtists: watchedArtists,
        nowUtc: nowUtc,
      );
  final pickById = state.pickById;
  final candidates = <TagWorkCandidate>[];
  for (var i = 0; i < coarsePicks.length; i++) {
    final pick = coarsePicks[i];
    final id = pick.comic.id;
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
    applyOrderedTagFallback: true,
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
    final effectiveTags = resolvedTagsById[ranked.workId] ?? matchedTags;
    final canonicalEffectiveTags = <String>{
      for (final raw in effectiveTags)
        if (profile.tagKey(raw).isNotEmpty) profile.tagKey(raw),
    };
    if (sessionConfig.isMutedForTags(canonicalEffectiveTags)) {
      if (ranked.workId > 0) {
        gatedOutIds.add(ranked.workId);
      }
      continue;
    }
    var adjustedScore = ranked.score;
    int? resolvedFavCount;
    double? favQualityFactor;
    if (applyFavoriteQuality && adjustedScore > 0.0) {
      final favCount = resolvedFavoriteCountById[ranked.workId];
      if (favCount != null) {
        final factor = computeAgeAdjustedFavoriteQualityFactor(
          favoriteCount: favCount,
          listedDate: original.comic.listedDate,
          nowUtc: nowUtc,
        );
        resolvedFavCount = favCount;
        favQualityFactor = factor;
        adjustedScore = quantizeRecommendScore(adjustedScore * factor);
      }
    }
    if (adjustedScore > 0.0 && sessionConfig.boostedTagKeys.isNotEmpty) {
      final boostFactor = sessionConfig.sessionBoostFactor(
        canonicalEffectiveTags,
      );
      if (boostFactor != 1.0) {
        adjustedScore = quantizeRecommendScore(adjustedScore * boostFactor);
      }
    }
    var creatorBoost = 0.0;
    var matchedCreators = const <String>[];
    if (adjustedScore > 0.0 &&
        !ranked.isExplicitlyDisliked &&
        !excludedIds.contains(ranked.workId) &&
        watchedArtists.isNotEmpty) {
      final creatorResult = state.creatorBoostFor(
        ranked.workId,
        original.comic.title,
      );
      creatorBoost = creatorResult.boost;
      matchedCreators = creatorResult.matchedCreators;
    }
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
    final listedUtc = original.comic.listedDate?.toUtc();
    final derivedAgeTier = _enrichClassicAgeTier(
      listedUtc,
      nowUtc,
      sessionConfig: sessionConfig,
    );
    final prevMeta = original.rankingMetadata;
    final combinedTier = derivedAgeTier > (prevMeta?.classicAgeTier ?? 0)
        ? derivedAgeTier
        : (prevMeta?.classicAgeTier ?? 0);
    final mergedMeta = DiscoveryRankingMetadata(
      isDeepStratum: prevMeta?.isDeepStratum ?? false,
      promotedAsDeep: prevMeta?.promotedAsDeep ?? false,
      classicAgeTier: combinedTier,
      resolvedFavoriteCount:
          resolvedFavCount ?? prevMeta?.resolvedFavoriteCount,
      favoriteQualityFactor:
          favQualityFactor ?? prevMeta?.favoriteQualityFactor,
    );
    final updatedPick = DiscoveryPick(
      comic: original.comic,
      matchedTags: matchedTags,
      matchedCreators: matchedCreators,
      score: adjustedScore,
      rankingMetadata: mergedMeta.hasAnySignal ? mergedMeta : null,
    );
    final isOlderTier = state.isOlderTier(ranked.workId, original);
    final positiveKeys = <String>{
      for (final contribution in ranked.contributions)
        if (contribution.score > 0.0 && contribution.canonicalTag.isNotEmpty)
          contribution.canonicalTag,
    };
    final entry = _RerankEntry(
      pick: updatedPick,
      baseScore: ranked.score,
      primaryKey: primaryKey,
      positiveKeys: positiveKeys,
      positiveMatchCount: ranked.positiveMatchCount,
      negativeMatchCount: ranked.negativeMatchCount,
      coarseIndex: ranked.inputIndex,
      isEnriched: isEnriched,
      isOlderTier: isOlderTier,
      creatorBoost: creatorBoost,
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

  final initialTagExposure = state.initialTagExposure;

  final ordered = <DiscoveryPick>[
    ..._diversifyTier(
      unseenPositives,
      initialTagExposure: initialTagExposure,
      sessionConfig: sessionConfig,
    ),
    ..._diversifyTier(
      seenPositives,
      initialTagExposure: initialTagExposure,
      sessionConfig: sessionConfig,
    ),
    ..._diversifyTier(neutrals, sessionConfig: sessionConfig),
    ..._diversifyTier(negatives, sessionConfig: sessionConfig),
    ..._diversifyTier(disliked, sessionConfig: sessionConfig),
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

int _enrichClassicAgeTier(
  DateTime? listedUtc,
  DateTime nowUtc, {
  required WideDiscoverySessionConfig sessionConfig,
}) {
  if (listedUtc == null) {
    return 0;
  }
  final monthDelta =
      (nowUtc.year * 12 + (nowUtc.month - 1)) -
      (listedUtc.year * 12 + (listedUtc.month - 1));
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
///
/// Uses precomputed invariants, an inverted route index, and indexed lazy
/// max-heaps to run in `O(N log N)` instead of quadratic linear rescans while
/// preserving exact tie-breaking semantics.
List<DiscoveryPick> _diversifyTier(
  List<_RerankEntry> entries, {
  Map<String, int> initialTagExposure = const <String, int>{},
  WideDiscoverySessionConfig sessionConfig =
      WideDiscoverySessionConfig.defaults,
}) {
  final n = entries.length;
  if (n <= 1) {
    return <DiscoveryPick>[for (final e in entries) e.pick];
  }

  // Fast path for non-positive tiers (neutrals, negatives, disliked) where
  // route exposure, older-cadence slots, and route saturation never apply.
  var hasPositive = false;
  for (var i = 0; i < n; i++) {
    if (entries[i].pick.score > 0.0) {
      hasPositive = true;
      break;
    }
  }
  if (!hasPositive) {
    return _diversifyNonPositiveTier(entries);
  }

  final ubiquitousTags = <String>{};
  if (n >= _ubiquitousRerankMinCandidates) {
    final counts = <String, int>{};
    for (var i = 0; i < n; i++) {
      for (final key in entries[i].positiveKeys) {
        counts[key] = (counts[key] ?? 0) + 1;
      }
    }
    for (final entry in counts.entries) {
      if (entry.value * 5 >= n * 4) {
        ubiquitousTags.add(entry.key);
      }
    }
  }

  final tagExposure = <String, int>{};
  if (initialTagExposure.isNotEmpty) {
    for (final entry in initialTagExposure.entries) {
      if (entry.value > 0 && !ubiquitousTags.contains(entry.key)) {
        tagExposure[entry.key] = entry.value;
      }
    }
  }

  final activeFeedSize = math.min(n, 150);
  final routeExposureLimit = math.max(1, (activeFeedSize / 3).ceil());

  final comparisonScores = Float64List(n);
  final entryRoutes = List<List<String>>.filled(n, const <String>[]);
  final exposureSum = Int32List(n);
  final saturatedCount = Int32List(n);
  final routeToCandidates = <String, List<int>>{};

  for (var i = 0; i < n; i++) {
    final entry = entries[i];
    final rawScore = entry.pick.score;
    final double compScore;
    if (rawScore > 0.0 && entry.creatorBoost > 0.0) {
      compScore = quantizeRecommendScore(rawScore + entry.creatorBoost);
    } else {
      compScore = rawScore;
    }
    comparisonScores[i] = compScore;

    if (rawScore > 0.0) {
      final positive = entry.positiveKeys.toList()..sort();
      final specific = <String>[];
      for (final key in positive) {
        if (!ubiquitousTags.contains(key)) {
          specific.add(key);
        }
      }
      final routes = specific.isNotEmpty
          ? specific
          : (positive.isNotEmpty ? <String>[positive.first] : const <String>[]);
      entryRoutes[i] = routes;
      var sum = 0;
      var sat = 0;
      for (final route in routes) {
        final exp = tagExposure[route] ?? 0;
        sum += exp;
        if (exp >= routeExposureLimit) {
          sat++;
        }
        (routeToCandidates[route] ??= <int>[]).add(i);
      }
      exposureSum[i] = sum;
      saturatedCount[i] = sat;
    }
  }

  final olderFloor = computeOlderStratumRelevanceFloor(
    entries.map(
      (entry) =>
          (score: entry.preFavoriteScore, tagCount: entry.positiveMatchCount),
    ),
  );
  final qualifiesForOlder = List<bool>.filled(n, false);
  for (var i = 0; i < n; i++) {
    final entry = entries[i];
    final baseScore = entry.preFavoriteScore;
    if (!entry.isOlderTier || entry.pick.score <= 0.0 || baseScore <= 0.0) {
      continue;
    }
    final baseComparisonScore = entry.creatorBoost > 0.0
        ? quantizeRecommendScore(baseScore + entry.creatorBoost)
        : baseScore;
    qualifiesForOlder[i] = meetsOlderStratumRelevanceFloor(
      score: baseComparisonScore,
      relevanceFloor: olderFloor,
    );
  }

  double currentEff(int i) {
    final score = comparisonScores[i];
    final routes = entryRoutes[i];
    if (score <= 0.0 || routes.isEmpty) {
      return score;
    }
    final meanExposure = exposureSum[i] / routes.length;
    return score / (1.0 + _tieDiversityDecay * meanExposure);
  }

  final picked = List<bool>.filled(n, false);
  final mainHeap = _TierMaxHeap(
    entries: entries,
    comparisonScores: comparisonScores,
  );
  final olderHeap = _TierMaxHeap(
    entries: entries,
    comparisonScores: comparisonScores,
  );
  final unsaturatedHeap = _TierMaxHeap(
    entries: entries,
    comparisonScores: comparisonScores,
  );

  for (var i = 0; i < n; i++) {
    final eff = currentEff(i);
    mainHeap.push(i, eff);
    if (qualifiesForOlder[i]) {
      olderHeap.push(i, eff);
    }
    if (saturatedCount[i] == 0) {
      unsaturatedHeap.push(i, eff);
    }
  }

  String lastPrimaryKey = '';
  bool? lastWasOlderTier;
  var olderSelectedCount = 0;
  final olderSlotCadence = sessionConfig.olderSlotCadence;
  final maxPeriodicOlderSlot = sessionConfig.maxPeriodicOlderSlot;

  int popBestFromHeap(
    _TierMaxHeap heap, {
    bool skipSaturated = false,
    double? minComparisonScore,
  }) {
    final skippedIdx = <int>[];
    final skippedEff = <double>[];

    int firstIdx = -1;
    double topEff = double.negativeInfinity;

    while (heap.isNotEmpty) {
      final idx = heap.peekIndex;
      final poppedEff = heap.peekEff;
      heap.pop();
      if (picked[idx]) {
        continue;
      }
      if (skipSaturated && saturatedCount[idx] > 0) {
        continue;
      }
      final actualEff = currentEff(idx);
      if (actualEff < poppedEff) {
        heap.push(idx, actualEff);
        continue;
      }
      if (minComparisonScore != null &&
          comparisonScores[idx] < minComparisonScore) {
        skippedIdx.add(idx);
        skippedEff.add(actualEff);
        continue;
      }
      firstIdx = idx;
      topEff = actualEff;
      break;
    }

    if (firstIdx < 0) {
      for (var k = 0; k < skippedIdx.length; k++) {
        heap.push(skippedIdx[k], skippedEff[k]);
      }
      return -1;
    }

    final tied = <int>[firstIdx];
    while (heap.isNotEmpty) {
      final peekIdx = heap.peekIndex;
      final peekEff = heap.peekEff;
      if (heap.compareStatic(peekIdx, peekEff, firstIdx, topEff) < 0) {
        break;
      }
      heap.pop();
      if (picked[peekIdx]) {
        continue;
      }
      if (skipSaturated && saturatedCount[peekIdx] > 0) {
        continue;
      }
      final actualEff = currentEff(peekIdx);
      if (actualEff < peekEff) {
        heap.push(peekIdx, actualEff);
        continue;
      }
      if (minComparisonScore != null &&
          comparisonScores[peekIdx] < minComparisonScore) {
        skippedIdx.add(peekIdx);
        skippedEff.add(actualEff);
        continue;
      }
      if (heap.compareStatic(peekIdx, actualEff, firstIdx, topEff) == 0) {
        tied.add(peekIdx);
      } else {
        heap.push(peekIdx, actualEff);
        break;
      }
    }

    var bestIdx = tied[0];
    for (var k = 1; k < tied.length; k++) {
      final candIdx = tied[k];
      if (_isBetterCandidate(
        entries[candIdx],
        topEff,
        entries[bestIdx],
        topEff,
        lastPrimaryKey,
        lastWasOlderTier,
        candComparisonScore: comparisonScores[candIdx],
        bestComparisonScore: comparisonScores[bestIdx],
      )) {
        bestIdx = candIdx;
      }
    }

    for (var k = 0; k < tied.length; k++) {
      final idx = tied[k];
      if (idx != bestIdx) {
        heap.push(idx, topEff);
      }
    }
    for (var k = 0; k < skippedIdx.length; k++) {
      heap.push(skippedIdx[k], skippedEff[k]);
    }
    return bestIdx;
  }

  final selected = <DiscoveryPick>[];
  for (var slotIndex = 0; slotIndex < n; slotIndex++) {
    final isOlderCadenceSlot =
        olderSlotCadence > 0 &&
        slotIndex < maxPeriodicOlderSlot &&
        (slotIndex + 1) % olderSlotCadence == 0;
    final expectedOlderCount = olderSlotCadence > 0
        ? (slotIndex + 1) ~/ olderSlotCadence
        : 0;
    final reserveOlderSlot =
        isOlderCadenceSlot && olderSelectedCount < expectedOlderCount;

    var chosenIdx = -1;
    if (reserveOlderSlot) {
      chosenIdx = popBestFromHeap(olderHeap);
    }
    if (chosenIdx < 0) {
      final mainBestIdx = popBestFromHeap(mainHeap);
      chosenIdx = mainBestIdx;
      final currentBest = entries[mainBestIdx];
      if (currentBest.pick.score > 0.0 && saturatedCount[mainBestIdx] > 0) {
        final qualityFloor = comparisonScores[mainBestIdx] * 0.80;
        final altIdx = popBestFromHeap(
          unsaturatedHeap,
          skipSaturated: true,
          minComparisonScore: qualityFloor,
        );
        if (altIdx >= 0) {
          mainHeap.push(mainBestIdx, currentEff(mainBestIdx));
          chosenIdx = altIdx;
        }
      }
    }

    picked[chosenIdx] = true;
    final chosen = entries[chosenIdx];
    selected.add(chosen.pick);
    if (chosen.isOlderTier && chosen.pick.score > 0.0) {
      olderSelectedCount++;
    }
    // Exposure is occurrence-based: a multi-tag work increments every
    // meaningful positive route, updating only candidates sharing those routes.
    for (final route in entryRoutes[chosenIdx]) {
      final prev = tagExposure[route] ?? 0;
      final next = prev + 1;
      tagExposure[route] = next;
      final justSaturated =
          prev < routeExposureLimit && next >= routeExposureLimit;
      final affected = routeToCandidates[route];
      if (affected != null) {
        for (var k = 0; k < affected.length; k++) {
          final candIdx = affected[k];
          if (picked[candIdx]) {
            continue;
          }
          exposureSum[candIdx] += 1;
          if (justSaturated) {
            saturatedCount[candIdx] += 1;
          }
        }
      }
    }
    lastPrimaryKey = chosen.primaryKey.isNotEmpty ? chosen.primaryKey : '';
    lastWasOlderTier = chosen.isOlderTier;
  }
  return selected;
}

List<DiscoveryPick> _diversifyNonPositiveTier(List<_RerankEntry> entries) {
  final n = entries.length;
  final indices = List<int>.generate(n, (i) => i, growable: false);
  int compareStatic(int a, int b) {
    final ea = entries[a];
    final eb = entries[b];
    final byScore = eb.pick.score.compareTo(ea.pick.score);
    if (byScore != 0) {
      return byScore;
    }
    final byPos = eb.positiveMatchCount.compareTo(ea.positiveMatchCount);
    if (byPos != 0) {
      return byPos;
    }
    final byNeg = ea.negativeMatchCount.compareTo(eb.negativeMatchCount);
    if (byNeg != 0) {
      return byNeg;
    }
    if (ea.isEnriched != eb.isEnriched) {
      return ea.isEnriched ? -1 : 1;
    }
    final byCoarse = ea.coarseIndex.compareTo(eb.coarseIndex);
    if (byCoarse != 0) {
      return byCoarse;
    }
    return ea.pick.comic.id.compareTo(eb.pick.comic.id);
  }

  indices.sort(compareStatic);

  final selected = <DiscoveryPick>[];
  String lastPrimaryKey = '';
  bool? lastWasOlderTier;
  var start = 0;
  while (start < n) {
    final first = entries[indices[start]];
    var end = start + 1;
    while (end < n) {
      final next = entries[indices[end]];
      if (next.pick.score != first.pick.score ||
          next.positiveMatchCount != first.positiveMatchCount ||
          next.negativeMatchCount != first.negativeMatchCount) {
        break;
      }
      end++;
    }
    if (end - start == 1) {
      final chosen = first;
      selected.add(chosen.pick);
      lastPrimaryKey = chosen.primaryKey.isNotEmpty ? chosen.primaryKey : '';
      lastWasOlderTier = chosen.isOlderTier;
    } else {
      final group = indices.sublist(start, end);
      final used = List<bool>.filled(group.length, false);
      for (var pickedCount = 0; pickedCount < group.length; pickedCount++) {
        var bestPos = -1;
        for (var j = 0; j < group.length; j++) {
          if (used[j]) {
            continue;
          }
          if (bestPos < 0 ||
              _isBetterCandidate(
                entries[group[j]],
                entries[group[j]].pick.score,
                entries[group[bestPos]],
                entries[group[bestPos]].pick.score,
                lastPrimaryKey,
                lastWasOlderTier,
              )) {
            bestPos = j;
          }
        }
        used[bestPos] = true;
        final chosen = entries[group[bestPos]];
        selected.add(chosen.pick);
        lastPrimaryKey = chosen.primaryKey.isNotEmpty ? chosen.primaryKey : '';
        lastWasOlderTier = chosen.isOlderTier;
      }
    }
    start = end;
  }
  return selected;
}

class _TierMaxHeap {
  final List<_RerankEntry> entries;
  final Float64List comparisonScores;
  final List<int> _indices = <int>[];
  final List<double> _effs = <double>[];

  _TierMaxHeap({required this.entries, required this.comparisonScores});

  bool get isNotEmpty => _indices.isNotEmpty;
  int get peekIndex => _indices[0];
  double get peekEff => _effs[0];

  /// Compares two candidates on the static (order-independent) portion of
  /// [_isBetterCandidate]. Returns > 0 if `(idxA, effA)` is strictly better
  /// than `(idxB, effB)`, 0 if tied on the static tuple, < 0 otherwise.
  int compareStatic(int idxA, double effA, int idxB, double effB) {
    final byEff = effA.compareTo(effB);
    if (byEff != 0) {
      return byEff;
    }
    final byScore = comparisonScores[idxA].compareTo(comparisonScores[idxB]);
    if (byScore != 0) {
      return byScore;
    }
    final a = entries[idxA];
    final b = entries[idxB];
    final byPos = a.positiveMatchCount.compareTo(b.positiveMatchCount);
    if (byPos != 0) {
      return byPos;
    }
    final byNeg = b.negativeMatchCount.compareTo(a.negativeMatchCount);
    if (byNeg != 0) {
      return byNeg;
    }
    return 0;
  }

  bool _isHigherPriority(int idxA, double effA, int idxB, double effB) {
    final cmp = compareStatic(idxA, effA, idxB, effB);
    if (cmp != 0) {
      return cmp > 0;
    }
    final a = entries[idxA];
    final b = entries[idxB];
    if (a.isEnriched != b.isEnriched) {
      return a.isEnriched;
    }
    final byCoarse = a.coarseIndex.compareTo(b.coarseIndex);
    if (byCoarse != 0) {
      return byCoarse < 0;
    }
    return a.pick.comic.id.compareTo(b.pick.comic.id) < 0;
  }

  void push(int index, double eff) {
    _indices.add(index);
    _effs.add(eff);
    _siftUp(_indices.length - 1);
  }

  void pop() {
    final last = _indices.length - 1;
    if (last <= 0) {
      _indices.clear();
      _effs.clear();
      return;
    }
    _indices[0] = _indices[last];
    _effs[0] = _effs[last];
    _indices.removeLast();
    _effs.removeLast();
    _siftDown(0);
  }

  void _siftUp(int pos) {
    while (pos > 0) {
      final parent = (pos - 1) >> 1;
      if (_isHigherPriority(
        _indices[pos],
        _effs[pos],
        _indices[parent],
        _effs[parent],
      )) {
        _swap(pos, parent);
        pos = parent;
      } else {
        break;
      }
    }
  }

  void _siftDown(int pos) {
    final len = _indices.length;
    while (true) {
      final left = (pos << 1) + 1;
      if (left >= len) {
        break;
      }
      var best = left;
      final right = left + 1;
      if (right < len &&
          _isHigherPriority(
            _indices[right],
            _effs[right],
            _indices[left],
            _effs[left],
          )) {
        best = right;
      }
      if (_isHigherPriority(
        _indices[best],
        _effs[best],
        _indices[pos],
        _effs[pos],
      )) {
        _swap(pos, best);
        pos = best;
      } else {
        break;
      }
    }
  }

  void _swap(int a, int b) {
    final tmpIdx = _indices[a];
    _indices[a] = _indices[b];
    _indices[b] = tmpIdx;
    final tmpEff = _effs[a];
    _effs[a] = _effs[b];
    _effs[b] = tmpEff;
  }
}

/// Computes the effective tier score using mean positive-route exposure so
/// multi-tag enriched works do not decay faster than single-tag picks with the
/// same average route exposure.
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
  var totalExposure = 0;
  for (final route in routes) {
    totalExposure += tagExposure[route] ?? 0;
  }
  final meanExposure = totalExposure / routes.length;
  return score / (1.0 + _tieDiversityDecay * meanExposure);
}

/// Test-only entry point for differential equivalence, anchored cohort scaling,
/// and benchmark verification of [_diversifyTier].
@visibleForTesting
List<DiscoveryPick> diversifyTierForTest(
  List<
    ({
      DiscoveryPick pick,
      String primaryKey,
      Set<String> positiveKeys,
      int positiveMatchCount,
      int negativeMatchCount,
      int coarseIndex,
      bool isEnriched,
      bool isOlderTier,
    })
  >
  entries, {
  Map<String, int> initialTagExposure = const <String, int>{},
  Map<int, double> creatorBoostById = const <int, double>{},
  WideDiscoverySessionConfig sessionConfig =
      WideDiscoverySessionConfig.defaults,
}) {
  return _diversifyTier(
    <_RerankEntry>[
      for (final e in entries)
        _RerankEntry(
          pick: e.pick,
          primaryKey: e.primaryKey,
          positiveKeys: e.positiveKeys,
          positiveMatchCount: e.positiveMatchCount,
          negativeMatchCount: e.negativeMatchCount,
          coarseIndex: e.coarseIndex,
          isEnriched: e.isEnriched,
          isOlderTier: e.isOlderTier,
          creatorBoost: creatorBoostById[e.pick.comic.id] ?? 0.0,
        ),
    ],
    initialTagExposure: initialTagExposure,
    sessionConfig: sessionConfig,
  );
}

/// Test-only entry point for verifying [_effectiveTierScore] mean positive-route
/// exposure decay directly.
@visibleForTesting
double effectiveTierScoreForTest({
  required DiscoveryPick pick,
  required Map<String, int> tagExposure,
  required List<String> routes,
  double? baseScoreOverride,
}) {
  return _effectiveTierScore(
    _RerankEntry(
      pick: pick,
      primaryKey: routes.isNotEmpty ? routes.first : '',
      positiveKeys: routes.toSet(),
      positiveMatchCount: routes.length,
      negativeMatchCount: 0,
      coarseIndex: 0,
      isEnriched: true,
    ),
    tagExposure,
    routes,
    baseScoreOverride: baseScoreOverride,
  );
}

bool _isBetterCandidate(
  _RerankEntry candidate,
  double candEff,
  _RerankEntry best,
  double bestEff,
  String lastPrimaryKey,
  bool? lastWasOlderTier, {
  double? candComparisonScore,
  double? bestComparisonScore,
}) {
  final byEff = candEff.compareTo(bestEff);
  if (byEff != 0) {
    return byEff > 0;
  }
  final byScore = (candComparisonScore ?? candidate.pick.score).compareTo(
    bestComparisonScore ?? best.pick.score,
  );
  if (byScore != 0) {
    return byScore > 0;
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
  final double? baseScore;
  final String primaryKey;
  final Set<String> positiveKeys;
  final int positiveMatchCount;
  final int negativeMatchCount;
  final int coarseIndex;
  final bool isEnriched;
  final bool isOlderTier;
  final double creatorBoost;

  const _RerankEntry({
    required this.pick,
    this.baseScore,
    required this.primaryKey,
    required this.positiveKeys,
    required this.positiveMatchCount,
    required this.negativeMatchCount,
    required this.coarseIndex,
    required this.isEnriched,
    this.isOlderTier = false,
    this.creatorBoost = 0.0,
  });

  double get preFavoriteScore => baseScore ?? pick.score;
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
