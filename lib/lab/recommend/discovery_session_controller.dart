// Persistent account-scoped controller for `个性发现` session state and
// background Stage-2 detail enrichment tasks.
//
// Boundary:
// - Keeps in-memory discovered picks, filters/mode selection, and active
//   Stage-2 enrichment tasks alive across leaving and re-entering
//   `RecommendDiscoveryScreen` (e.g. opening a comic or switching tabs).
// - Isolates state strictly by account scope key so switching accounts never
//   mixes search candidates, reranked results, or progress.
// - Never starts network requests on construction; only runs explicitly
//   triggered enrichment tasks and respects caller-supplied governor/cache.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/configs/login_state.dart' as login_config;
import 'package:wnacg/lab/discover/creator_watch.dart' show WatchedArtist;
import 'package:wnacg/lab/discover/discover_filter.dart'
    show DiscoverDetailMetadata;

import 'comic_tag_cache.dart';
import 'discover_exclusion_bridge.dart';
import 'discovery_mixer.dart';
import 'discovery_session.dart';
import 'recommend_controller.dart';
import 'recommend_store.dart' show recommendAccountScopeId;
import 'recommend_request_governor.dart';
import 'tag_engine.dart';
import 'wide_detail_enrichment.dart';
import 'wide_discovery_session.dart';

/// Mutable in-memory discovery state for one account scope.
class DiscoveryScopedState {
  final Set<int> sessionSelectedIds = <int>{};
  final Set<int> detailExcludedIds = <int>{};
  final Set<int> expandedReasonIds = <int>{};
  final Map<String, List<String>> manualSelectionsByStyle =
      <String, List<String>>{};

  int manualListGen = 0;
  int wideListGen = 0;
  int requestEpoch = 0;

  String siteOrigin = '';
  String activeStyleId = '';
  int activeStyleEpoch = 0;
  String profileFingerprint = '';
  String profileExcludedKey = '';
  bool profileInitialized = false;

  List<String> candidateTags = const <String>[];
  List<String> selectedTags = const <String>[];
  String selectionStyleId = '';
  bool selectionManuallyEdited = false;

  bool loadingBatch = false;
  bool loadingFreshBatch = false;
  List<String> inFlightTags = const <String>[];
  DiscoverySessionState manualSession = DiscoverySessionState.empty;
  String? resetNotice;

  bool wideMode = false;
  bool userToggledModeInSession = false;
  int wideEpoch = 0;
  bool wideLoading = false;
  bool wideScanning = false;
  WideDiscoveryScanProgress? wideScanProgress;
  bool wideAttempted = false;
  bool wideTagsExpanded = false;
  String wideSessionKey = '';
  String wideSessionExcludedKey = '';
  bool wideProfileStale = false;
  bool wideCreatorWatchStale = false;
  String? wideResetNotice;
  WideDiscoverySession? wideSession;

  bool wideEnriching = false;
  bool wideEnrichIsAuto = false;
  bool wideEnrichFromDeepScan = false;
  bool wideEnrichAnalyzeAll = false;
  bool wideEnrichHasProgress = false;
  int wideEnrichEpoch = 0;
  int wideEnrichTargetCount = 0;
  int wideEnrichRetryCountdownSeconds = 0;
  int wideEnrichRetryAttempt = 0;
  int wideEnrichMaxRetryAttempts = 0;
  String wideEnrichStage = '';
  DetailEnrichProgress? wideEnrichResult;
  DetailEnrichProgress? wideDisplayedEnrichResult;
  DetailEnrichProgress? widePendingRerankResult;
  bool wideHasDeferredRerank = false;
  int wideUnenrichedAppendedCount = 0;

  bool get hasManualWork =>
      loadingBatch || manualSession.hasSearched || manualSession.hasResults;

  bool get hasWideWork =>
      wideLoading ||
      wideScanning ||
      wideEnriching ||
      wideAttempted ||
      (wideSession?.picks.isNotEmpty ?? false) ||
      ((wideSession?.failedCount ?? 0) > 0);

  bool get hasAnyWork => hasManualWork || hasWideWork;

  void resetWide({
    String? notice,
    bool clearNotice = false,
    bool clearDetailExcluded = true,
  }) {
    final hadWork = hasWideWork;
    wideEpoch++;
    wideListGen++;
    wideSession = null;
    wideSessionKey = '';
    wideSessionExcludedKey = '';
    wideProfileStale = false;
    wideCreatorWatchStale = false;
    if (clearDetailExcluded) {
      detailExcludedIds.clear();
    }
    wideLoading = false;
    wideScanning = false;
    wideScanProgress = null;
    wideAttempted = false;
    wideTagsExpanded = false;
    wideEnrichEpoch++;
    wideEnriching = false;
    wideEnrichIsAuto = false;
    wideEnrichFromDeepScan = false;
    wideEnrichAnalyzeAll = false;
    wideEnrichHasProgress = false;
    wideEnrichTargetCount = 0;
    wideEnrichRetryCountdownSeconds = 0;
    wideEnrichRetryAttempt = 0;
    wideEnrichMaxRetryAttempts = 0;
    wideEnrichStage = '';
    wideEnrichResult = null;
    wideDisplayedEnrichResult = null;
    widePendingRerankResult = null;
    wideHasDeferredRerank = false;
    wideUnenrichedAppendedCount = 0;
    if (clearNotice) {
      wideResetNotice = null;
    } else if (hadWork || notice != null) {
      wideResetNotice = notice ?? '上下文已变化，已清空综合发现结果，请重新查找';
    }
  }
}

/// Coordinates persistent, account-scoped discovery state and background
/// Stage-2 detail enrichment tasks across screen push/pop transitions.
class RecommendDiscoverySessionController extends ChangeNotifier {
  final Map<String, DiscoveryScopedState> _statesByScope =
      <String, DiscoveryScopedState>{};
  final Map<String, int> _scopeRevisions = <String, int>{};
  int _globalRevision = 0;
  final String Function()? _activeAccountScopeProvider;
  final bool _subscribeToLoginEvents;
  bool _lastKnownLoggedIn = false;

  RecommendDiscoverySessionController({
    String Function()? activeAccountScopeProvider,
    bool subscribeToLoginEvents = true,
  }) : _activeAccountScopeProvider = activeAccountScopeProvider,
       _subscribeToLoginEvents = subscribeToLoginEvents {
    _lastKnownLoggedIn = _safeIsLoggedIn();
    if (_subscribeToLoginEvents) {
      login_config.loginEvent.subscribe(_handleLoginEvent);
    }
  }

  bool _safeIsLoggedIn() {
    try {
      return login_config.loginState == login_config.LoginState.success;
    } catch (_) {
      return false;
    }
  }

  String _resolveActiveAccountScopeKey() {
    final override = _activeAccountScopeProvider;
    if (override != null) {
      return recommendAccountScopeId(override());
    }
    try {
      return recommendAccountScopeId(account.activeAccountScope());
    } catch (_) {
      return recommendAccountScopeId(null);
    }
  }

  void _handleLoginEvent(dynamic _) {
    final nowLoggedIn = _safeIsLoggedIn();
    final loggedOut = _lastKnownLoggedIn && !nowLoggedIn;
    _lastKnownLoggedIn = nowLoggedIn;
    final activeScope = _resolveActiveAccountScopeKey();
    onActiveAccountScopeChanged(activeScope, loggedOut: loggedOut);
  }

  @override
  void dispose() {
    if (_subscribeToLoginEvents) {
      login_config.loginEvent.unsubscribe(_handleLoginEvent);
    }
    super.dispose();
  }

  /// Monotonic revision counter for [scopeKey] so listeners mounted for a
  /// different account scope can skip unnecessary rebuilds.
  int revisionForScope(String scopeKey) =>
      _globalRevision + (_scopeRevisions[scopeKey] ?? 0);

  void _notifyScopeChanged(String scopeKey) {
    _scopeRevisions[scopeKey] = (_scopeRevisions[scopeKey] ?? 0) + 1;
    notifyListeners();
  }

  DiscoveryScopedState stateForScope(String scopeKey) =>
      _statesByScope.putIfAbsent(scopeKey, DiscoveryScopedState.new);

  DiscoveryScopedState? existingStateForScope(String scopeKey) =>
      _statesByScope[scopeKey];

  void notifyStateChanged({String? scopeKey}) {
    if (scopeKey != null) {
      _notifyScopeChanged(scopeKey);
      return;
    }
    _globalRevision++;
    notifyListeners();
  }

  /// Applies a deferred wide rerank snapshot for [scopeKey], clearing the
  /// deferred banner state in the persistent controller so future notifications
  /// or screen re-entry never restore the dismissed banner.
  bool applyDeferredWideRerank(String scopeKey) {
    final state = _statesByScope[scopeKey];
    final pending = state?.widePendingRerankResult;
    if (state == null || pending == null) {
      return false;
    }
    state.wideDisplayedEnrichResult = pending;
    state.widePendingRerankResult = null;
    state.wideHasDeferredRerank = false;
    _notifyScopeChanged(scopeKey);
    return true;
  }

  /// Increments the unenriched appended counter for [scopeKey] when new coarse
  /// picks are appended after an enrichment pass already exists.
  void recordWideUnenrichedAppended(String scopeKey, int addedCount) {
    if (addedCount <= 0) {
      return;
    }
    final state = stateForScope(scopeKey);
    if (state.wideEnrichResult == null) {
      return;
    }
    state.wideUnenrichedAppendedCount += addedCount;
    _notifyScopeChanged(scopeKey);
  }

  /// Resets the unenriched appended counter for [scopeKey] to zero.
  void resetWideUnenrichedAppendedCount(String scopeKey) {
    final state = _statesByScope[scopeKey];
    if (state == null || state.wideUnenrichedAppendedCount == 0) {
      return;
    }
    state.wideUnenrichedAppendedCount = 0;
    _notifyScopeChanged(scopeKey);
  }

  /// Validates that stored state for [scopeKey] still matches [siteOrigin],
  /// [activeStyleId], and [activeStyleEpoch].
  ///
  /// When the context does not match, cancels any active enrichment for that
  /// scope, resets stale manual and wide session work, updates the stored
  /// context metadata, and returns `false` so callers do not restore stale
  /// results.
  bool validateOrResetContext({
    required String scopeKey,
    required String siteOrigin,
    required String activeStyleId,
    required int activeStyleEpoch,
    String? notice,
  }) {
    final stored = _statesByScope[scopeKey];
    if (stored == null) {
      return false;
    }
    final sameContext =
        (stored.siteOrigin.isEmpty || stored.siteOrigin == siteOrigin) &&
        (stored.activeStyleId.isEmpty ||
            stored.activeStyleId == activeStyleId) &&
        (stored.activeStyleEpoch == 0 ||
            stored.activeStyleEpoch == activeStyleEpoch);
    if (sameContext) {
      return true;
    }
    if (stored.hasAnyWork || stored.wideEnriching) {
      clearAndResetScope(scopeKey, notice: notice, clearNotice: notice == null);
    }
    final updated = stateForScope(scopeKey);
    updated.siteOrigin = siteOrigin;
    updated.activeStyleId = activeStyleId;
    updated.activeStyleEpoch = activeStyleEpoch;
    updated.profileInitialized = false;
    updated.profileFingerprint = '';
    updated.profileExcludedKey = '';
    return false;
  }

  /// Cancels active background enrichment for all scopes other than
  /// [activeScopeKey].
  void cancelNonActiveScopes(String activeScopeKey, {String? notice}) {
    final keys = _statesByScope.keys.toList(growable: false);
    for (final key in keys) {
      if (key == activeScopeKey) {
        continue;
      }
      cancelWideEnrichment(key, notice: notice);
    }
  }

  /// Handles an active account-scope change or logout even when
  /// `RecommendDiscoveryScreen` is disposed, ensuring background enrichment for
  /// prior accounts stops immediately.
  void onActiveAccountScopeChanged(
    String activeScopeKey, {
    bool loggedOut = false,
    String? notice,
  }) {
    if (loggedOut) {
      final keys = _statesByScope.keys.toList(growable: false);
      for (final key in keys) {
        cancelWideEnrichment(key, notice: notice);
      }
      return;
    }
    cancelNonActiveScopes(activeScopeKey, notice: notice);
  }

  /// Cancels any active Stage-2 enrichment task for [scopeKey], preserving all
  /// already-fetched results and picks.
  void cancelWideEnrichment(String scopeKey, {String? notice}) {
    final state = _statesByScope[scopeKey];
    if (state == null || !state.wideEnriching) {
      return;
    }
    state.wideEnrichEpoch++;
    final prev = state.wideEnrichResult;
    state.wideEnriching = false;
    state.wideEnrichRetryCountdownSeconds = 0;
    state.wideEnrichStage = '已停止';
    if (prev != null) {
      state.wideEnrichResult = DetailEnrichProgress(
        cacheHits: prev.cacheHits,
        fetchedCount: prev.fetchedCount,
        emptyTagCount: prev.emptyTagCount,
        fetchAttempted: prev.fetchAttempted,
        budget: prev.budget,
        totalTargets: prev.totalTargets,
        olderCandidateCount: prev.olderCandidateCount,
        olderEnrichedCount: prev.olderEnrichedCount,
        failedCount: prev.failedCount,
        excludedCount: prev.excludedCount,
        filteredLowScoreCount: prev.filteredLowScoreCount,
        rateLimited: prev.rateLimited,
        cancelled: true,
        cacheCorrupted: prev.cacheCorrupted,
        cacheErrorMessage: prev.cacheErrorMessage,
        retryAfterApplied: prev.retryAfterApplied,
        retryCountdownSeconds: 0,
        retryAttempt: prev.retryAttempt,
        maxRetryAttempts: prev.maxRetryAttempts,
        analyzeAll: prev.analyzeAll,
        lastErrorMessage: prev.lastErrorMessage,
        phase: DetailEnrichPhase.finished,
        stopReason: DetailEnrichStopReason.cancelled,
        picks: prev.picks,
        enrichedIds: prev.enrichedIds,
        excludedIds: prev.excludedIds,
        filteredLowScoreIds: prev.filteredLowScoreIds,
        resolvedTagsById: prev.resolvedTagsById,
        resolvedPageCountById: prev.resolvedPageCountById,
        resolvedFavoriteCountById: prev.resolvedFavoriteCountById,
      );
    } else if (notice != null) {
      state.wideResetNotice = notice;
    }
    _notifyScopeChanged(scopeKey);
  }

  /// Explicitly cancels all in-flight tasks and wipes current search/rerank
  /// results for [scopeKey], allowing the user to start a fresh search.
  void clearAndResetScope(
    String scopeKey, {
    String? notice,
    bool clearNotice = false,
  }) {
    final state = stateForScope(scopeKey);
    final hadManual = state.hasManualWork;
    state.requestEpoch++;
    state.manualListGen++;
    state.loadingBatch = false;
    state.loadingFreshBatch = false;
    state.inFlightTags = const <String>[];
    state.manualSession = DiscoverySessionState.empty;
    state.sessionSelectedIds.clear();
    state.expandedReasonIds.clear();
    state.detailExcludedIds.clear();
    if (clearNotice) {
      state.resetNotice = null;
    } else if (hadManual || notice != null) {
      state.resetNotice = notice;
    }
    state.resetWide(
      notice: notice,
      clearNotice: clearNotice,
      clearDetailExcluded: true,
    );
    _notifyScopeChanged(scopeKey);
  }

  /// Clears all scopes (useful for deterministic test cleanup).
  void clearAll() {
    for (final state in _statesByScope.values) {
      state.requestEpoch++;
      state.wideEpoch++;
      state.wideEnrichEpoch++;
    }
    _statesByScope.clear();
    _scopeRevisions.clear();
    _globalRevision++;
    notifyListeners();
  }

  /// Runs Stage-2 detail enrichment inside this persistent controller so it
  /// survives leaving and re-entering `RecommendDiscoveryScreen`.
  Future<void> runWideDetailEnrichment({
    required String scopeKey,
    required TagPreferenceProfile profile,
    required List<DiscoveryPick> coarsePicks,
    required String siteOrigin,
    required ComicDetailTagLoader tagLoader,
    ComicDetailMetadataLoader? metadataLoader,
    required ComicTagCache cache,
    required bool Function() isContextStillValid,
    required bool Function() isScrolledAway,
    required int effectiveBudget,
    required int effectiveMaxBudget,
    bool enrichAllCandidates = false,
    bool retryOnRateLimit = false,
    int maxRateLimitRetries = defaultEnrichMaxRateLimitRetries,
    Duration maxRateLimitBackoff = maxFullEnrichRetryBackoff,
    required Duration requestDelay,
    required bool allowShortDelayForTest,
    RecommendRequestGovernor? governor,
    RecommendTapBudget? tapBudget,
    required Map<String, int>? tagMaxPages,
    required Set<int> priorSeenIds,
    required List<DiscoveryPick> priorPicks,
    required List<WatchedArtist> watchedArtists,
    required BridgedDiscoverExclusions discoverExclusions,
    required DiscoverDetailMetadata? Function(int workId)
    discoverMetadataLookup,
    bool automatic = false,
    bool fromDeepScan = false,
  }) async {
    if (coarsePicks.isEmpty) {
      return;
    }
    final state = stateForScope(scopeKey);
    final enrichEpoch = ++state.wideEnrichEpoch;
    final initialTargetCount = enrichAllCandidates
        ? coarsePicks.length
        : effectiveBudget;
    state.wideEnriching = true;
    state.wideEnrichIsAuto = automatic;
    state.wideEnrichFromDeepScan = automatic && fromDeepScan;
    state.wideEnrichAnalyzeAll = enrichAllCandidates;
    state.wideEnrichHasProgress = false;
    state.wideEnrichTargetCount = initialTargetCount;
    state.wideEnrichRetryCountdownSeconds = 0;
    state.wideEnrichRetryAttempt = 0;
    state.wideEnrichMaxRetryAttempts = retryOnRateLimit
        ? maxRateLimitRetries
        : 0;
    state.wideEnrichStage = '读取本地缓存';

    state.wideDisplayedEnrichResult ??= DetailEnrichProgress(
      cacheHits: 0,
      fetchedCount: 0,
      emptyTagCount: 0,
      fetchAttempted: 0,
      budget: initialTargetCount,
      totalTargets: initialTargetCount,
      failedCount: 0,
      excludedCount: 0,
      rateLimited: false,
      cancelled: false,
      analyzeAll: enrichAllCandidates,
      phase: DetailEnrichPhase.fetchingDetails,
      stopReason: DetailEnrichStopReason.completed,
      isProgressOnly: true,
      picks: List<DiscoveryPick>.unmodifiable(coarsePicks),
      enrichedIds: const <int>{},
      excludedIds: const <int>{},
      resolvedTagsById: const <int, List<String>>{},
    );
    _notifyScopeChanged(scopeKey);

    bool isCurrent() =>
        enrichEpoch == state.wideEnrichEpoch && isContextStillValid();

    DetailEnrichProgress? finalResult;
    try {
      finalResult = await enrichAndRerankDiscoveryPicks(
        profile: profile,
        coarsePicks: coarsePicks,
        siteOrigin: siteOrigin,
        tagLoader: tagLoader,
        metadataLoader: metadataLoader,
        cache: cache,
        isCurrent: isCurrent,
        maxUncachedRequests: effectiveBudget,
        maxBudget: effectiveMaxBudget,
        enrichAllCandidates: enrichAllCandidates,
        retryOnRateLimit: retryOnRateLimit,
        maxRateLimitRetries: maxRateLimitRetries,
        maxRateLimitBackoff: maxRateLimitBackoff,
        requestDelay: requestDelay,
        allowShortDelayForTest: allowShortDelayForTest,
        governor: governor,
        tapBudget: tapBudget,
        applyFavoriteQuality: true,
        applyTagRarity: true,
        filterLowScore: true,
        stratifyOlderCandidates: true,
        tagMaxPages: tagMaxPages,
        priorSeenIds: priorSeenIds,
        priorPicks: priorPicks,
        watchedArtists: watchedArtists,
        discoverExclusions: discoverExclusions,
        discoverMetadataLookup: discoverMetadataLookup,
        onProgress: (progress) {
          if (enrichEpoch != state.wideEnrichEpoch || !isCurrent()) {
            return;
          }
          state.detailExcludedIds.addAll(progress.excludedIds);
          state.wideEnrichResult = progress;
          if (!progress.isProgressOnly) {
            if (isScrolledAway() && state.wideDisplayedEnrichResult != null) {
              state.widePendingRerankResult = progress;
              state.wideHasDeferredRerank = true;
            } else {
              state.wideDisplayedEnrichResult = progress;
              state.widePendingRerankResult = null;
              state.wideHasDeferredRerank = false;
            }
          }
          state.wideEnrichHasProgress = true;
          state.wideEnrichTargetCount = progress.totalTargets;
          state.wideEnrichStage = progress.stageLabel;
          state.wideEnrichRetryCountdownSeconds =
              progress.retryCountdownSeconds;
          state.wideEnrichRetryAttempt = progress.retryAttempt;
          state.wideEnrichMaxRetryAttempts = progress.maxRetryAttempts;
          if (!progress.cancelled &&
              (progress.fetchedCount > 0 || progress.emptyTagCount > 0)) {
            state.wideUnenrichedAppendedCount = 0;
          }
          _notifyScopeChanged(scopeKey);
        },
      );
    } catch (_) {
      if (enrichEpoch != state.wideEnrichEpoch) {
        return;
      }
      state.wideEnriching = false;
      state.wideEnrichRetryCountdownSeconds = 0;
      state.wideEnrichStage = '异常中止';
      state.wideResetNotice = '精准重排中断，已保留现有结果';
      _notifyScopeChanged(scopeKey);
      return;
    }

    if (enrichEpoch != state.wideEnrichEpoch) {
      return;
    }
    if (!isCurrent()) {
      state.wideEnriching = false;
      state.wideEnrichRetryCountdownSeconds = 0;
      state.wideEnrichStage = '已停止';
      state.wideResetNotice = '上下文或结果已切换，已停止扫描并保留先前状态';
      _notifyScopeChanged(scopeKey);
      return;
    }
    final completedResult = finalResult;
    state.detailExcludedIds.addAll(completedResult.excludedIds);
    state.wideEnriching = false;
    state.wideEnrichRetryCountdownSeconds = 0;
    state.wideEnrichRetryAttempt = completedResult.retryAttempt;
    state.wideEnrichMaxRetryAttempts = completedResult.maxRetryAttempts;
    state.wideEnrichResult = completedResult;
    if (isScrolledAway() && state.wideDisplayedEnrichResult != null) {
      state.widePendingRerankResult = completedResult;
      state.wideHasDeferredRerank = true;
    } else {
      state.wideDisplayedEnrichResult = completedResult;
      state.widePendingRerankResult = null;
      state.wideHasDeferredRerank = false;
    }
    state.wideEnrichHasProgress = true;
    state.wideEnrichTargetCount = completedResult.totalTargets;
    state.wideEnrichStage = completedResult.stageLabel;
    final completedNewWork =
        completedResult.fetchedCount > 0 || completedResult.emptyTagCount > 0;
    final allCachedWithoutFailure =
        completedResult.cacheHits > 0 && completedResult.failedCount == 0;
    if (!completedResult.cancelled &&
        completedResult.stopReason != DetailEnrichStopReason.allFailed &&
        completedResult.stopReason != DetailEnrichStopReason.rateLimited &&
        completedResult.stopReason != DetailEnrichStopReason.siteBlocked &&
        (completedNewWork || allCachedWithoutFailure)) {
      state.wideUnenrichedAppendedCount = 0;
    }
    _notifyScopeChanged(scopeKey);
  }
}

/// Shared singleton controller used with [labTagRecommendController].
final RecommendDiscoverySessionController labDiscoverySessionController =
    RecommendDiscoverySessionController();

final Expando<RecommendDiscoverySessionController> _scopedControllersByOwner =
    Expando<RecommendDiscoverySessionController>(
      'recommendDiscoverySessionController',
    );

/// Returns the permanent singleton for [labTagRecommendController], or a
/// controller-scoped instance for isolated test controllers.
RecommendDiscoverySessionController discoverySessionControllerFor(
  TagRecommendController controller,
) {
  if (identical(controller, labTagRecommendController)) {
    return labDiscoverySessionController;
  }
  return _scopedControllersByOwner[controller] ??=
      RecommendDiscoverySessionController();
}
