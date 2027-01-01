// Opt-in tag discovery screen for wnacg Lab (`个性发现`).
//
// Attribution:
// - Original independent Dart implementation with zero new dependencies.
// - Conceptual inspiration for personalized tag-page discovery acknowledges
//   HongShi2333/jmcomic-next @ 50428f13efd23e359897972442afb0ebdd0c7dfd
//   (GPL-3.0) as read-only reference; no upstream source code was copied.
// - Strictly opt-in: zero network requests on open or chip edits; requests
//   only explicit WNACG tag pages via `methods.fetchComic("tag", tag, page)`
//   on explicit user tap. Never uploads preference profiles, work IDs, reading
//   logs, or account data, and never fetches per-work details for scoring.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/login_state.dart' as login_config;
import 'package:wnacg/screens/comic_info_screen.dart';
import 'package:wnacg/screens/components/comic_quick_action_sheet.dart'
    show resolveLocalQuickActionTagsSync, showComicQuickActionSheet;
import 'package:wnacg/screens/components/images.dart';

import '../discover/creator_watch.dart'
    show WatchedArtist, creatorWatchController;
import '../discover/discover_access.dart' show discoverEnabled;
import '../discover/discover_filter.dart'
    show
        DiscoverDetailMetadata,
        DiscoverFilterMetadataIndex,
        discoverFilterMetadata;
import '../discover/discover_store.dart' show normalizeDiscoverOrigin;
import '../share/reading_list_codec.dart';
import '../share/reading_list_store.dart';
import '../share/reading_lists_screen.dart';
import 'comic_tag_cache.dart';
import 'discover_exclusion_bridge.dart';
import 'discovery_mixer.dart';
import 'discovery_session.dart';
import 'discovery_session_controller.dart';
import 'discovery_state_store.dart';
import 'preference_insights.dart';
import 'recommend_controller.dart';
import 'recommend_models.dart' show normalizeRecommendTagList;
import 'recommend_request_governor.dart';
import 'recommend_screen.dart' show RecommendScreen;
import 'recommend_store.dart' show recommendAccountScopeId;
import 'tag_engine.dart';
import 'wide_detail_enrichment.dart';
import 'wide_discovery_rank.dart'
    show
        WideDiscoveryEraPreset,
        WideDiscoveryMinPagePreset,
        WideDiscoverySessionConfig;
import 'wide_discovery_session.dart';
import 'recommend_stats.dart';

const Key discoveryStatsMenuKey = Key('RECOMMEND_DISCOVERY_STATS_MENU');
const Key discoveryStatsEnabledKey = Key('RECOMMEND_DISCOVERY_STATS_ENABLED');
const Key discoveryStatsDialogKey = Key('RECOMMEND_DISCOVERY_STATS_DIALOG');
const Key discoveryEnableRecommendButtonKey = Key(
  'RECOMMEND_DISCOVERY_ENABLE_RECOMMEND',
);
const Key discoveryOpenRecommendButtonKey = Key(
  'RECOMMEND_DISCOVERY_OPEN_RECOMMEND',
);
const Key discoveryAppBarOpenPreferencesButtonKey = Key(
  'RECOMMEND_DISCOVERY_APPBAR_OPEN_PREFERENCES',
);
const Key discoveryAppBarOpenInsightsButtonKey = Key(
  'RECOMMEND_DISCOVERY_APPBAR_OPEN_INSIGHTS',
);

enum _RecommendStatsMenuAction { enable, view, reset, disable }

enum _WideMoreAction { qualityScan, enrich, enrichAll }

const Key discoveryScreenControlCardKey = Key(
  'RECOMMEND_DISCOVERY_CONTROL_CARD',
);
const Key discoveryModeManualChipKey = Key('RECOMMEND_DISCOVERY_MODE_MANUAL');
const Key discoveryModeWideChipKey = Key('RECOMMEND_DISCOVERY_MODE_WIDE');
const Key wideDiscoveryControlCardKey = Key(
  'RECOMMEND_WIDE_DISCOVERY_CONTROL_CARD',
);
const Key wideDiscoveryDisclosureTextKey = Key(
  'RECOMMEND_WIDE_DISCOVERY_DISCLOSURE',
);
const Key wideDiscoveryInfoButtonKey = Key(
  'RECOMMEND_WIDE_DISCOVERY_INFO_BUTTON',
);
const Key wideDiscoveryPoolCountKey = Key(
  'RECOMMEND_WIDE_DISCOVERY_POOL_COUNT',
);
const Key wideDiscoveryPoolToggleKey = Key(
  'RECOMMEND_WIDE_DISCOVERY_POOL_TOGGLE',
);
const Key wideDiscoveryPoolListKey = Key('RECOMMEND_WIDE_DISCOVERY_POOL_LIST');
Key wideDiscoveryEraPresetKey(WideDiscoveryEraPreset preset) =>
    Key('RECOMMEND_WIDE_DISCOVERY_ERA_${preset.name}');
Key wideDiscoveryMinPagePresetKey(WideDiscoveryMinPagePreset preset) =>
    Key('RECOMMEND_WIDE_DISCOVERY_MIN_PAGE_${preset.name}');
Key wideDiscoveryTagSteeringChipKey(String tag) =>
    Key('RECOMMEND_WIDE_DISCOVERY_TAG_STEERING_$tag');
const Key wideDiscoveryResetPresetsButtonKey = Key(
  'RECOMMEND_WIDE_DISCOVERY_RESET_PRESETS',
);
const Key wideDiscoveryActiveSteeringBarKey = Key(
  'RECOMMEND_WIDE_DISCOVERY_ACTIVE_STEERING_BAR',
);
const Key wideDiscoveryEmptyFilterSummaryKey = Key(
  'RECOMMEND_WIDE_DISCOVERY_EMPTY_FILTER_SUMMARY',
);
const Key wideDiscoveryEmptyResetButtonKey = Key(
  'RECOMMEND_WIDE_DISCOVERY_EMPTY_RESET',
);
const Key discoveryNegativeFeedbackSheetKey = Key(
  'RECOMMEND_DISCOVERY_NEGATIVE_FEEDBACK_SHEET',
);
const Key discoveryNegativeFeedbackHideOnlyKey = Key(
  'RECOMMEND_DISCOVERY_NEGATIVE_FEEDBACK_HIDE_ONLY',
);
Key discoveryNegativeFeedbackBlockTagKey(String tag) =>
    Key('RECOMMEND_DISCOVERY_NEGATIVE_FEEDBACK_BLOCK_TAG_$tag');
const Key wideDiscoverySearchButtonKey = Key(
  'RECOMMEND_WIDE_DISCOVERY_SEARCH_BUTTON',
);
const Key wideDiscoveryNextButtonKey = Key(
  'RECOMMEND_WIDE_DISCOVERY_NEXT_BUTTON',
);
const Key wideDiscoveryQualityScanButtonKey = Key(
  'RECOMMEND_WIDE_DISCOVERY_QUALITY_SCAN',
);
const Key wideDiscoveryStopScanButtonKey = Key(
  'RECOMMEND_WIDE_DISCOVERY_STOP_SCAN',
);
const Key wideDiscoveryEnrichButtonKey = Key(
  'RECOMMEND_WIDE_DISCOVERY_ENRICH_BUTTON',
);
const Key wideDiscoveryEnrichAllButtonKey = Key(
  'RECOMMEND_WIDE_DISCOVERY_ENRICH_ALL_BUTTON',
);
const Key discoveryClearAndResetButtonKey = Key(
  'RECOMMEND_DISCOVERY_CLEAR_RESET_BUTTON',
);
const Key discoveryClearResetDialogKey = Key(
  'RECOMMEND_DISCOVERY_CLEAR_RESET_DIALOG',
);
const Key discoveryClearResetCancelButtonKey = Key(
  'RECOMMEND_DISCOVERY_CLEAR_RESET_CANCEL',
);
const Key discoveryClearResetConfirmButtonKey = Key(
  'RECOMMEND_DISCOVERY_CLEAR_RESET_CONFIRM',
);
const Key wideDiscoveryMoreActionsButtonKey = Key(
  'RECOMMEND_WIDE_DISCOVERY_MORE_ACTIONS',
);
const Key wideDiscoveryStatusStripKey = Key(
  'RECOMMEND_WIDE_DISCOVERY_STATUS_STRIP',
);
const Key discoveryClearAfterSaveActionKey = Key(
  'RECOMMEND_DISCOVERY_CLEAR_AFTER_SAVE',
);
const Key wideDiscoveryStopEnrichButtonKey = Key(
  'RECOMMEND_WIDE_DISCOVERY_STOP_ENRICH',
);
const Key wideDiscoveryEnrichStatusKey = Key(
  'RECOMMEND_WIDE_DISCOVERY_ENRICH_STATUS',
);
const Key wideDiscoveryEnrichProgressKey = Key(
  'RECOMMEND_WIDE_DISCOVERY_ENRICH_PROGRESS',
);
const Key wideDiscoveryScanProgressKey = Key(
  'RECOMMEND_WIDE_DISCOVERY_SCAN_PROGRESS',
);
const Key wideDiscoveryRetryButtonKey = Key(
  'RECOMMEND_WIDE_DISCOVERY_RETRY_BUTTON',
);
const Key wideDiscoveryNoticeBannerKey = Key(
  'RECOMMEND_WIDE_DISCOVERY_NOTICE_BANNER',
);
const Key wideDiscoveryFailureBannerKey = Key(
  'RECOMMEND_WIDE_DISCOVERY_FAILURE_BANNER',
);
const Key wideDiscoveryDeeperNoticeKey = Key(
  'RECOMMEND_WIDE_DISCOVERY_DEEPER_NOTICE',
);
const Key wideDiscoveryEmptyResultKey = Key(
  'RECOMMEND_WIDE_DISCOVERY_EMPTY_RESULT',
);
const Key wideDiscoveryResultsHeaderKey = Key(
  'RECOMMEND_WIDE_DISCOVERY_RESULTS_HEADER',
);
const Key wideDiscoveryStaleBannerKey = Key(
  'RECOMMEND_WIDE_DISCOVERY_STALE_BANNER',
);
const Key wideDiscoveryRerankStaleButtonKey = Key(
  'RECOMMEND_WIDE_DISCOVERY_RERANK_STALE_BUTTON',
);
const Key wideDiscoveryApplyRerankBannerKey = Key(
  'RECOMMEND_WIDE_DISCOVERY_APPLY_RERANK_BANNER',
);
const Key wideDiscoveryApplyRerankButtonKey = Key(
  'RECOMMEND_WIDE_DISCOVERY_APPLY_RERANK_BUTTON',
);
const Key discoveryEmptyOpenPreferencesButtonKey = Key(
  'RECOMMEND_DISCOVERY_EMPTY_OPEN_PREFERENCES',
);
const Key discoveryEmptyViewInsightsButtonKey = Key(
  'RECOMMEND_DISCOVERY_EMPTY_VIEW_INSIGHTS',
);
const Key discoveryDisclosureTextKey = Key('RECOMMEND_DISCOVERY_DISCLOSURE');
const Key discoverySearchButtonKey = Key('RECOMMEND_DISCOVERY_SEARCH_BUTTON');
const Key discoveryLoadMoreButtonKey = Key('RECOMMEND_DISCOVERY_LOAD_MORE');
const Key discoveryRetryAllButtonKey = Key('RECOMMEND_DISCOVERY_RETRY_ALL');
const Key discoveryDisabledCardKey = Key('RECOMMEND_DISCOVERY_DISABLED_CARD');
const Key discoveryEmptyProfileCardKey = Key(
  'RECOMMEND_DISCOVERY_EMPTY_PROFILE',
);
const Key discoveryEmptyResultCardKey = Key('RECOMMEND_DISCOVERY_EMPTY_RESULT');
const Key discoveryFailureBannerKey = Key('RECOMMEND_DISCOVERY_FAILURE_BANNER');
const Key discoveryNoticeBannerKey = Key('RECOMMEND_DISCOVERY_NOTICE_BANNER');
const Key discoveryListKey = Key('RECOMMEND_DISCOVERY_LIST');
const Key discoveryShareCopyButtonKey = Key(
  'RECOMMEND_DISCOVERY_SHARE_COPY_BUTTON',
);
const Key wideDiscoveryShareCopyButtonKey = Key(
  'RECOMMEND_WIDE_DISCOVERY_SHARE_COPY_BUTTON',
);
const Key discoverySaveToListButtonKey = Key(
  'RECOMMEND_DISCOVERY_SAVE_TO_LIST',
);
const Key wideDiscoverySaveToListButtonKey = Key(
  'RECOMMEND_WIDE_DISCOVERY_SAVE_TO_LIST',
);
const Key discoverySavedListWarningBannerKey = Key(
  'RECOMMEND_DISCOVERY_SAVED_LIST_WARNING',
);

Key discoveryTagChipKey(String tag) => Key('RECOMMEND_DISCOVERY_CHIP_$tag');

Key discoveryRetryTagKey(String tag) =>
    Key('RECOMMEND_DISCOVERY_RETRY_TAG_$tag');

Key discoveryItemKey(int comicId) => Key('RECOMMEND_DISCOVERY_ITEM_$comicId');

Key discoveryReasonKey(int comicId) =>
    Key('RECOMMEND_DISCOVERY_REASON_$comicId');

Key discoveryReasonDetailKey(int comicId) =>
    Key('RECOMMEND_DISCOVERY_REASON_DETAIL_$comicId');

Key discoveryListedDateKey(int comicId) =>
    Key('RECOMMEND_DISCOVERY_LISTED_DATE_$comicId');

Key discoveryPageCountKey(int comicId) =>
    Key('RECOMMEND_DISCOVERY_PAGE_COUNT_$comicId');

Key discoveryDismissKey(int comicId) =>
    Key('RECOMMEND_DISCOVERY_DISMISS_$comicId');

Key discoveryDislikeDismissKey(int comicId) =>
    Key('RECOMMEND_DISCOVERY_DISLIKE_DISMISS_$comicId');

String? _formatListedYearMonth(DateTime? listedDate) {
  if (listedDate == null) {
    return null;
  }
  final year = listedDate.year;
  final month = listedDate.month;
  if (year < 1 || year > 9999 || month < 1 || month > 12) {
    return null;
  }
  final yearText = year >= 1000 ? '$year' : year.toString().padLeft(4, '0');
  final monthText = month < 10 ? '0$month' : '$month';
  return '$yearText-$monthText';
}

Future<FetchComicResult> _defaultDiscoveryTagPageLoader(String tag, int page) {
  return methods.fetchComic('tag', tag, page);
}

Future<List<String>> _defaultComicDetailTagLoader(int workId) async {
  final result = await methods.comicInfo(workId);
  return result.comicInfo.tags;
}

Future<ComicDetailMetadata> _defaultComicDetailMetadataLoader(
  int workId,
) async {
  final result = await methods.comicInfo(workId);
  return ComicDetailMetadata(
    tags: result.comicInfo.tags,
    pageCount: result.comicInfo.pageCount,
    favoriteCount: result.comicInfo.favoriteCount,
  );
}

/// Optional on-demand discovery flow that queries explicit site tag pages for a
/// user-edited subset (up to 3) of positive local preference tags.
class RecommendDiscoveryScreen extends StatefulWidget {
  final TagRecommendController controller;
  final bool openedFromRecommendScreen;
  final List<String> initialSeedTags;
  final DiscoveryTagPageLoader? _tagPageLoaderForTest;
  final void Function(BuildContext context, ComicSimple comic)?
  _onOpenComicForTest;
  final String Function()? _currentSiteOriginForTest;
  final DiscoveryStateStore? _stateStoreForTest;
  final DiscoveryModePreferenceStore? _modePreferenceStoreForTest;
  final ComicDetailTagLoader? _comicTagLoaderForTest;
  final ComicTagCache? _tagCacheForTest;
  final Duration? _detailEnrichDelayForTest;
  final bool? _autoFirstStageEnrichForTest;
  final int? _manualEnrichBudgetForTest;
  final ReadingListStore? _readingListStoreForTest;
  final RecommendRequestGovernor? _requestGovernorForTest;
  final List<WatchedArtist> Function()? _watchedArtistsForTest;
  final DiscoverExclusionBridge? _discoverExclusionBridgeForTest;
  final DiscoverFilterMetadataIndex? _discoverMetadataIndexForTest;
  final RecommendDiscoverySessionController? _sessionControllerForTest;
  final String Function()? _accountScopeForTest;

  const RecommendDiscoveryScreen({
    super.key,
    required this.controller,
    this.openedFromRecommendScreen = false,
    this.initialSeedTags = const <String>[],
    @visibleForTesting DiscoveryTagPageLoader? tagPageLoaderForTest,
    @visibleForTesting
    void Function(BuildContext context, ComicSimple comic)? onOpenComicForTest,
    @visibleForTesting String Function()? currentSiteOriginForTest,
    @visibleForTesting DiscoveryStateStore? stateStoreForTest,
    @visibleForTesting DiscoveryModePreferenceStore? modePreferenceStoreForTest,
    @visibleForTesting ComicDetailTagLoader? comicTagLoaderForTest,
    @visibleForTesting ComicTagCache? tagCacheForTest,
    @visibleForTesting Duration? detailEnrichDelayForTest,
    @visibleForTesting bool? autoFirstStageEnrichForTest,
    @visibleForTesting int? manualEnrichBudgetForTest,
    @visibleForTesting ReadingListStore? readingListStoreForTest,
    @visibleForTesting RecommendRequestGovernor? requestGovernorForTest,
    @visibleForTesting List<WatchedArtist> Function()? watchedArtistsForTest,
    @visibleForTesting DiscoverExclusionBridge? discoverExclusionBridgeForTest,
    @visibleForTesting
    DiscoverFilterMetadataIndex? discoverMetadataIndexForTest,
    @visibleForTesting
    RecommendDiscoverySessionController? sessionControllerForTest,
    @visibleForTesting String Function()? accountScopeForTest,
  }) : _tagPageLoaderForTest = tagPageLoaderForTest,
       _onOpenComicForTest = onOpenComicForTest,
       _currentSiteOriginForTest = currentSiteOriginForTest,
       _stateStoreForTest = stateStoreForTest,
       _modePreferenceStoreForTest = modePreferenceStoreForTest,
       _comicTagLoaderForTest = comicTagLoaderForTest,
       _tagCacheForTest = tagCacheForTest,
       _detailEnrichDelayForTest = detailEnrichDelayForTest,
       _autoFirstStageEnrichForTest = autoFirstStageEnrichForTest,
       _manualEnrichBudgetForTest = manualEnrichBudgetForTest,
       _readingListStoreForTest = readingListStoreForTest,
       _requestGovernorForTest = requestGovernorForTest,
       _watchedArtistsForTest = watchedArtistsForTest,
       _discoverExclusionBridgeForTest = discoverExclusionBridgeForTest,
       _discoverMetadataIndexForTest = discoverMetadataIndexForTest,
       _sessionControllerForTest = sessionControllerForTest,
       _accountScopeForTest = accountScopeForTest;

  @override
  State<RecommendDiscoveryScreen> createState() =>
      _RecommendDiscoveryScreenState();
}

class _PendingDismissSnapshot {
  final int id;
  final int? manualIndex;
  final DiscoveryPick? manualPick;
  final int manualListGen;
  final int? wideIndex;
  final DiscoveryPick? widePick;
  final int wideListGen;
  final bool wideDeeper;
  final bool wasSelected;

  const _PendingDismissSnapshot({
    required this.id,
    this.manualIndex,
    this.manualPick,
    required this.manualListGen,
    this.wideIndex,
    this.widePick,
    required this.wideListGen,
    this.wideDeeper = false,
    this.wasSelected = false,
  });
}

class _WideOperationContext {
  final TagRecommendController controller;
  final RecommendViewSnapshot snapBefore;
  final TagPreferenceProfile profile;
  final String originBefore;
  final String styleBefore;
  final int styleEpochBefore;
  final String fpBefore;
  final WideDiscoverySession session;
  final bool Function(bool Function() epochMatches) _isCurrentFor;

  const _WideOperationContext({
    required this.controller,
    required this.snapBefore,
    required this.profile,
    required this.originBefore,
    required this.styleBefore,
    required this.styleEpochBefore,
    required this.fpBefore,
    required this.session,
    required bool Function(bool Function() epochMatches) isCurrentFor,
  }) : _isCurrentFor = isCurrentFor;

  bool isCurrent(bool Function() epochMatches) => _isCurrentFor(epochMatches);
}

class _WideLoadInputs {
  final int statsGeneration;
  final Set<int> previousPickIds;
  final int epoch;
  final Set<int> hardExcludedIds;
  final Set<int> excludedIds;
  final Set<int> priorSeenIds;
  final Set<int> explicitlySelectedIds;

  const _WideLoadInputs({
    required this.statsGeneration,
    required this.previousPickIds,
    required this.epoch,
    required this.hardExcludedIds,
    required this.excludedIds,
    required this.priorSeenIds,
    required this.explicitlySelectedIds,
  });
}

class _RecommendDiscoveryScreenState extends State<RecommendDiscoveryScreen> {
  late final RecommendStats _stats;
  late final DiscoveryStateStore _stateStore;
  late final DiscoveryModePreferenceStore _modePreferenceStore;
  late final ComicTagCache _tagCache;
  late final RecommendDiscoverySessionController _sessionController;
  bool _restoringFromSession = false;
  bool _enablingRecommend = false;
  BridgedDiscoverExclusions _discoverExclusions =
      BridgedDiscoverExclusions.empty;
  int _discoverExclusionsLoadSeq = 0;
  DiscoveryPersistentState _discoveryState = DiscoveryPersistentState.empty;
  final Set<int> _sessionSelectedIds = <int>{};
  final Set<int> _detailExcludedIds = <int>{};
  final Set<int> _expandedReasonIds = <int>{};
  int _manualListGen = 0;
  int _wideListGen = 0;
  int _dismissOpSeq = 0;
  final Map<int, int> _latestDismissOpById = <int, int>{};
  final Map<int, _PendingDismissSnapshot> _pendingDismissals =
      <int, _PendingDismissSnapshot>{};
  Set<int> _savedListIds = const <int>{};
  String? _savedListReadError;
  bool _savingToList = false;
  Future<void>? _saveListLock;
  String _statsScope = '';
  int _requestEpoch = 0;
  int _profileLoadSeq = 0;
  bool _loadingLocalProfile = false;
  bool _loadingBatch = false;
  bool _loadingFreshBatch = false;
  bool _openingComic = false;
  List<String> _inFlightTags = const <String>[];
  String _currentSiteOrigin = '';
  String _profileFingerprint = '';
  String _profileExcludedKey = '';
  bool _profileInitialized = false;
  bool _lastLoggedIn = false;
  String _lastAccountScope = '';
  List<String> _candidateTags = const <String>[];
  List<String> _selectedTags = const <String>[];
  bool _initialSeedApplied = false;
  String _selectionStyleId = '';
  bool _selectionManuallyEdited = false;
  final Map<String, List<String>> _manualSelectionsByStyle =
      <String, List<String>>{};
  DiscoverySessionState _session = DiscoverySessionState.empty;
  String? _resetNotice;

  // 综合发现 mode state. Defaults to Wide mode when an active Recommend
  // preference profile exists unless the user persisted Manual mode.
  // The session instance is recreated per site/style/profile and is only
  // advanced by explicit user actions.
  bool _wideMode = false;
  bool? _persistedWideMode;
  bool _userToggledModeInSession = false;
  int _wideEpoch = 0;
  bool _wideLoading = false;
  bool _wideScanning = false;
  WideDiscoveryScanProgress? _wideScanProgress;
  bool _wideAttempted = false;
  bool _wideTagsExpanded = false;
  WideDiscoverySessionConfig _wideSessionConfig =
      WideDiscoverySessionConfig.defaults;
  String _activeStyleId = '';
  int _activeStyleEpoch = 0;
  String _wideSessionKey = '';
  String _wideSessionExcludedKey = '';
  bool _wideProfileStale = false;
  bool _wideCreatorWatchStale = false;
  String _lastWatchedArtistsSignature = '';
  bool _loadingInitialCreatorWatch = false;
  String? _wideResetNotice;
  WideDiscoverySession? _wideSession;
  final ScrollController _wideScrollController = ScrollController();
  bool _wideEnriching = false;
  bool _wideEnrichIsAuto = false;
  bool _wideEnrichFromDeepScan = false;
  bool _wideEnrichAnalyzeAll = false;
  bool _wideEnrichHasProgress = false;
  int _wideEnrichTargetCount = 0;
  int _wideEnrichRetryCountdownSeconds = 0;
  int _wideEnrichRetryAttempt = 0;
  int _wideEnrichMaxRetryAttempts = 0;
  String _wideEnrichStage = '';
  DetailEnrichProgress? _wideEnrichResult;
  DetailEnrichProgress? _wideDisplayedEnrichResult;
  bool _wideHasDeferredRerank = false;
  int _wideUnenrichedAppendedCount = 0;
  late DiscoverExclusionBridge _subscribedDiscoverBridge;
  int _lastSeenScopeRevision = -1;

  bool get _wideIsScrolledAway =>
      _wideScrollController.hasClients && _wideScrollController.offset > 24.0;

  RecommendStats get _recommendStats => _stats;

  String _recommendStatsScope() {
    final sessionVersion = login_config.loginSessionVersion;
    return '$_currentSiteOrigin\u0000$sessionVersion\u0000${widget.controller.activeStyleId}';
  }

  void _syncRecommendStatsScope() {
    final next = _recommendStatsScope();
    if (next == _statsScope) return;
    _statsScope = next;
    _recommendStats.setScope(next);
  }

  void _clearStatsForOptOut() {
    if (_recommendStats.snapshot.enabled) {
      _recommendStats.setEnabled(false);
    } else {
      _recommendStats.reset();
    }
  }

  @override
  void initState() {
    super.initState();
    _stats = RecommendStats();
    _stateStore = widget._stateStoreForTest ?? DiscoveryStateStore();
    _modePreferenceStore =
        widget._modePreferenceStoreForTest ?? discoveryModePreferenceStore;
    _persistedWideMode = _modePreferenceStore.cachedWideMode;
    _tagCache = widget._tagCacheForTest ?? sharedComicTagCache;
    _sessionController =
        widget._sessionControllerForTest ??
        discoverySessionControllerFor(widget.controller);
    _currentSiteOrigin = _safeReadSiteOrigin();
    _syncRecommendStatsScope();
    _lastLoggedIn = _safeIsLoggedIn();
    _lastAccountScope = _safeAccountScopeKey();
    _activeStyleId = widget.controller.activeStyleId;
    _activeStyleEpoch = widget.controller.styleEpoch;
    final hasRestoredSession =
        _initialSeedTagsNormalized.isEmpty && _restoreFromSessionState();
    _sessionController.addListener(_onSessionControllerChanged);
    DiscoveryStateStore.changes.addListener(_onDiscoveryStateStoreChanged);
    widget.controller.addListener(_onControllerChanged);
    discoverEnabled.addListener(_onDiscoverEnabledChanged);
    _subscribedDiscoverBridge = _discoverBridge;
    _subscribedDiscoverBridge.addListener(_onDiscoverBridgeChanged);
    DiscoveryStateStore.changes.addListener(_onDiscoveryStateChanged);
    host_config.hostEvent.addListener(_onHostChanged);
    login_config.loginEvent.addListener(_onLoginChanged);
    if (!hasRestoredSession) {
      _syncFromController(initial: true);
      _applyResolvedDiscoveryMode();
    } else {
      _syncFromController(initial: false);
    }
    unawaited(_loadDiscoveryModePreference());
    unawaited(_loadDiscoveryState());
    unawaited(_loadSavedListIds());
    _lastWatchedArtistsSignature = _watchedArtistsSignature(
      creatorWatchController.state?.authors,
    );
    creatorWatchController.addListener(_onCreatorWatchChanged);
    if (widget.controller.isEnabled) {
      unawaited(_loadDiscoverExclusions());
    }
    if (widget._watchedArtistsForTest == null) {
      _loadingInitialCreatorWatch = true;
      unawaited(() async {
        try {
          await creatorWatchController.load();
        } catch (_) {
        } finally {
          _loadingInitialCreatorWatch = false;
          _lastWatchedArtistsSignature = _watchedArtistsSignature(
            creatorWatchController.state?.authors,
          );
        }
      }());
    }
    if (!widget.controller.isOptInLoaded ||
        (widget.controller.isEnabled &&
            widget.controller.snapshot.ranking == null)) {
      unawaited(_ensureLocalProfileReady());
    }
  }

  void _onSessionControllerChanged() {
    if (!mounted || _restoringFromSession) {
      return;
    }
    final nextRev = _sessionController.revisionForScope(_lastAccountScope);
    if (nextRev == _lastSeenScopeRevision) {
      return;
    }
    _lastSeenScopeRevision = nextRev;
    setState(() {
      _restoreFromSessionState(includeEnrichOnly: true);
    });
  }

  bool _restoreFromSessionState({bool includeEnrichOnly = false}) {
    final stored = _sessionController.existingStateForScope(_lastAccountScope);
    if (stored == null) {
      _lastSeenScopeRevision = _sessionController.revisionForScope(
        _lastAccountScope,
      );
      return false;
    }
    _restoringFromSession = true;
    try {
      if (!includeEnrichOnly) {
        // On initial mount or account switch, validate stored context against
        // current mirror/style BEFORE copying any cached enrichment or session
        // fields. Mismatched contexts are cancelled and reset by the controller.
        final validContext = _sessionController.validateOrResetContext(
          scopeKey: _lastAccountScope,
          siteOrigin: _currentSiteOrigin,
          activeStyleId: _activeStyleId,
          activeStyleEpoch: _activeStyleEpoch,
        );
        if (!validContext) {
          _wideEnriching = false;
          _wideEnrichIsAuto = false;
          _wideEnrichFromDeepScan = false;
          _wideEnrichAnalyzeAll = false;
          _wideEnrichHasProgress = false;
          _wideEnrichTargetCount = 0;
          _wideEnrichRetryCountdownSeconds = 0;
          _wideEnrichRetryAttempt = 0;
          _wideEnrichMaxRetryAttempts = 0;
          _wideEnrichStage = '';
          _wideEnrichResult = null;
          _wideDisplayedEnrichResult = null;
          _wideHasDeferredRerank = false;
          _wideUnenrichedAppendedCount = 0;
          _lastSeenScopeRevision = _sessionController.revisionForScope(
            _lastAccountScope,
          );
          return false;
        }
      }
      // Always sync live enrichment state from the persistent controller.
      _wideEnriching = stored.wideEnriching;
      _wideEnrichIsAuto = stored.wideEnrichIsAuto;
      _wideEnrichFromDeepScan = stored.wideEnrichFromDeepScan;
      _wideEnrichAnalyzeAll = stored.wideEnrichAnalyzeAll;
      _wideEnrichHasProgress = stored.wideEnrichHasProgress;
      _wideEnrichTargetCount = stored.wideEnrichTargetCount;
      _wideEnrichRetryCountdownSeconds = stored.wideEnrichRetryCountdownSeconds;
      _wideEnrichRetryAttempt = stored.wideEnrichRetryAttempt;
      _wideEnrichMaxRetryAttempts = stored.wideEnrichMaxRetryAttempts;
      _wideEnrichStage = stored.wideEnrichStage;
      _wideEnrichResult = stored.wideEnrichResult;
      _wideDisplayedEnrichResult = stored.wideDisplayedEnrichResult;
      _wideHasDeferredRerank = stored.wideHasDeferredRerank;
      _wideUnenrichedAppendedCount = stored.wideUnenrichedAppendedCount;
      _detailExcludedIds.clear();
      if (stored.detailExcludedIds.isNotEmpty) {
        _recordDetailExcludedIds(stored.detailExcludedIds);
      }
      if (stored.wideResetNotice != null && includeEnrichOnly) {
        _wideResetNotice = stored.wideResetNotice;
      }
      _lastSeenScopeRevision = _sessionController.revisionForScope(
        _lastAccountScope,
      );
      if (includeEnrichOnly) {
        return stored.hasAnyWork;
      }
      _wideMode = stored.wideMode;
      _userToggledModeInSession = stored.userToggledModeInSession;
      _wideTagsExpanded = stored.wideTagsExpanded;
      _wideSessionConfig = stored.wideSessionConfig;
      _wideSession = stored.wideSession;
      _wideSessionKey = stored.wideSessionKey;
      _wideSessionExcludedKey = stored.wideSessionExcludedKey;
      _wideProfileStale = stored.wideProfileStale;
      _wideCreatorWatchStale = stored.wideCreatorWatchStale;
      _wideAttempted = stored.wideAttempted;
      _wideScanProgress = stored.wideScanProgress;
      _wideResetNotice = stored.wideResetNotice;
      _wideListGen = stored.wideListGen;
      _session = stored.manualSession;
      _resetNotice = stored.resetNotice;
      _selectedTags = stored.selectedTags;
      _selectionStyleId = stored.selectionStyleId;
      _selectionManuallyEdited = stored.selectionManuallyEdited;
      _manualSelectionsByStyle
        ..clear()
        ..addAll(stored.manualSelectionsByStyle);
      _expandedReasonIds
        ..clear()
        ..addAll(stored.expandedReasonIds);
      _sessionSelectedIds
        ..clear()
        ..addAll(stored.sessionSelectedIds);
      if (stored.candidateTags.isNotEmpty) {
        _candidateTags = stored.candidateTags;
      }
      if (stored.profileFingerprint.isNotEmpty) {
        _profileFingerprint = stored.profileFingerprint;
        _profileExcludedKey = stored.profileExcludedKey;
        _profileInitialized = stored.profileInitialized;
      }
      return stored.hasAnyWork || stored.userToggledModeInSession;
    } finally {
      _restoringFromSession = false;
    }
  }

  void _saveToSessionState({String? scopeOverride}) {
    final targetScope = scopeOverride ?? _lastAccountScope;
    final stored = _sessionController.stateForScope(targetScope);
    stored.siteOrigin = _currentSiteOrigin;
    stored.activeStyleId = _activeStyleId;
    stored.activeStyleEpoch = _activeStyleEpoch;
    stored.profileFingerprint = _profileFingerprint;
    stored.profileExcludedKey = _profileExcludedKey;
    stored.profileInitialized = _profileInitialized;
    stored.candidateTags = _candidateTags;
    stored.selectedTags = _selectedTags;
    stored.selectionStyleId = _selectionStyleId;
    stored.selectionManuallyEdited = _selectionManuallyEdited;
    stored.manualSelectionsByStyle
      ..clear()
      ..addAll(_manualSelectionsByStyle);
    stored.manualSession = _session;
    stored.resetNotice = _resetNotice;
    stored.wideMode = _wideMode;
    stored.userToggledModeInSession = _userToggledModeInSession;
    stored.wideTagsExpanded = _wideTagsExpanded;
    stored.wideSessionConfig = _wideSessionConfig;
    stored.wideSession = _wideSession;
    stored.wideSessionKey = _wideSessionKey;
    stored.wideSessionExcludedKey = _wideSessionExcludedKey;
    stored.wideProfileStale = _wideProfileStale;
    stored.wideCreatorWatchStale = _wideCreatorWatchStale;
    stored.wideAttempted = _wideAttempted;
    stored.wideScanProgress = _wideScanProgress;
    stored.wideResetNotice = _wideResetNotice;
    stored.wideListGen = _wideListGen;
    stored.detailExcludedIds
      ..clear()
      ..addAll(_detailExcludedIds);
    stored.expandedReasonIds
      ..clear()
      ..addAll(_expandedReasonIds);
    stored.sessionSelectedIds
      ..clear()
      ..addAll(_sessionSelectedIds);
  }

  bool _hasClearableSessionWork() =>
      _loadingBatch ||
      _session.hasSearched ||
      _session.hasResults ||
      _wideHasWork() ||
      _wideScanning ||
      _wideEnriching;

  void _clearAndResetSession({String? notice}) {
    _wideEpoch++;
    _requestEpoch++;
    _sessionController.clearAndResetScope(
      _lastAccountScope,
      notice: notice ?? '已清空当前结果，可重新搜索',
    );
    if (!mounted) {
      return;
    }
    setState(() {
      _loadingBatch = false;
      _loadingFreshBatch = false;
      _wideLoading = false;
      _wideScanning = false;
      _wideScanProgress = null;
      _inFlightTags = const <String>[];
      _restoreFromSessionState();
    });
  }

  int _currentClearableResultCount() {
    final snap = widget.controller.snapshot;
    final profile = snap.ranking?.profile;
    final wideCount = _wideSession == null
        ? 0
        : (profile != null
              ? _currentWidePicks(_wideSession!, snap).length
              : _wideSession!.picks.length);
    final manualCount =
        _detailExcludedIds.isEmpty && !_discoverExclusions.hasExclusions
        ? _session.picks.length
        : _session.picks
              .where(
                (p) =>
                    !_detailExcludedIds.contains(p.comic.id) &&
                    !_isExcludedByDiscover(p),
              )
              .length;
    return _wideMode && wideCount > 0 ? wideCount : (wideCount + manualCount);
  }

  Future<void> _confirmAndClearSession(BuildContext context) async {
    final resultCount = _currentClearableResultCount();
    final activeParts = <String>[];
    if (_wideScanning) {
      activeParts.add('正在进行的深度查找将立即停止');
    } else if (_wideEnriching) {
      activeParts.add('正在进行的精准整理将立即停止');
    } else if (_wideLoading || _loadingBatch) {
      activeParts.add('正在进行的推荐查找将立即停止');
    }
    if (resultCount > 0) {
      activeParts.add('当前已加载的 $resultCount 本结果将被清空');
    } else if (activeParts.isEmpty) {
      activeParts.add('当前发现进度与结果将被清空');
    }
    final contentText = '${activeParts.join('，')}。确认要清空重搜吗？';

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        key: discoveryClearResetDialogKey,
        title: const Text('清空当前发现结果？'),
        content: Text(contentText),
        actions: [
          TextButton(
            key: discoveryClearResetCancelButtonKey,
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: discoveryClearResetConfirmButtonKey,
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('清空重搜'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      _clearAndResetSession(notice: '已清空当前结果，可重新搜索');
    }
  }

  ReadingListStore get _readingListStore =>
      widget._readingListStoreForTest ?? ReadingListStore.instance;

  DiscoverExclusionBridge get _discoverBridge =>
      widget._discoverExclusionBridgeForTest ?? discoverExclusionBridge;

  DiscoverFilterMetadataIndex get _discoverMetadataIndex =>
      widget._discoverMetadataIndexForTest ?? discoverFilterMetadata;

  DiscoverDetailMetadata? _lookupDiscoverMetadata(int workId) {
    final origin = _currentSiteOrigin.isNotEmpty
        ? _currentSiteOrigin
        : _safeReadSiteOrigin();
    if (origin.isEmpty || workId <= 0) {
      return null;
    }
    final normalizedOrigin = normalizeDiscoverOrigin(origin);
    final indexed =
        _discoverMetadataIndex.forOriginAndId(normalizedOrigin, workId) ??
        (normalizedOrigin != origin
            ? _discoverMetadataIndex.forOriginAndId(origin, workId)
            : null);
    final cached = _tagCache.lookupEntry(origin, workId);
    final cachedTags = cached?.tags ?? const <String>[];
    final cachedPageCount = cached?.pageCount;
    final hydratedCompleted = _discoverBridge.lookupCompleted(origin, workId);
    if (indexed == null) {
      if (cachedTags.isEmpty &&
          cachedPageCount == null &&
          hydratedCompleted == null) {
        return null;
      }
      return DiscoverDetailMetadata(
        tags: cachedTags,
        totalPages: cachedPageCount,
        completed: hydratedCompleted,
      );
    }
    final effectiveCompleted = hydratedCompleted ?? indexed.completed;
    if (cachedTags.isEmpty &&
        (cachedPageCount == null || indexed.totalPages != null) &&
        effectiveCompleted == indexed.completed) {
      return indexed;
    }
    final mergedTags = <String>[
      ...indexed.tags,
      for (final tag in cachedTags)
        if (!indexed.tags.contains(tag)) tag,
    ];
    return DiscoverDetailMetadata(
      tags: mergedTags,
      uploaderName: indexed.uploaderName,
      uploaderUid: indexed.uploaderUid,
      totalPages: indexed.totalPages ?? cachedPageCount,
      completed: effectiveCompleted,
    );
  }

  Future<void> _warmDiscoverTagCache(
    String origin,
    Iterable<int> workIds, {
    BridgedDiscoverExclusions? exclusions,
  }) async {
    if (!(exclusions ?? _discoverExclusions).hasExclusions) {
      return;
    }
    if (origin.isEmpty) {
      return;
    }
    final uniqueIds = <int>[
      for (final id in workIds.toSet())
        if (id > 0) id,
    ];
    if (uniqueIds.isEmpty) {
      return;
    }
    try {
      await _tagCache.lookupEntryBatchAsync(origin, uniqueIds);
    } catch (_) {
      // Persisted tag cache warming is best-effort and strictly local-only.
    }
  }

  DiscoveryTagPageLoader _wrapLoaderWithDiscoverTagWarming(
    DiscoveryTagPageLoader loader,
    String origin,
  ) {
    return (String tag, int page) async {
      final result = await loader(tag, page);
      if (_discoverExclusions.hasExclusions && result.comics.isNotEmpty) {
        await _warmDiscoverTagCache(
          origin,
          result.comics.map((comic) => comic.id),
        );
        if (_discoverExclusions.needsCompletionMetadata) {
          await _discoverBridge.hydrateCompletionForComics(
            origin: origin,
            comics: result.comics,
            exclusions: _discoverExclusions,
            tagCache: _tagCache,
          );
        }
      }
      return result;
    };
  }

  bool _isExcludedByDiscover(
    DiscoveryPick pick, {
    Iterable<String>? resolvedTags,
  }) {
    if (!_discoverExclusions.hasExclusions) {
      return false;
    }
    return _discoverExclusions.isComicExcluded(
      pick.comic,
      knownTags: resolvedTags ?? pick.matchedTags,
      detailMetadata: _lookupDiscoverMetadata(pick.comic.id),
    );
  }

  void _applyDiscoverExclusions(
    BridgedDiscoverExclusions next, {
    bool forceRefresh = false,
  }) {
    final changed = next.fingerprint != _discoverExclusions.fingerprint;
    _discoverExclusions = next;
    _wideSession?.updateDiscoverExclusions(
      next,
      metadataLookup: _lookupDiscoverMetadata,
    );
    if ((changed || forceRefresh) && mounted) {
      setState(() {});
    }
  }

  Future<BridgedDiscoverExclusions> _loadDiscoverExclusions() async {
    final seq = ++_discoverExclusionsLoadSeq;
    BridgedDiscoverExclusions loaded;
    try {
      loaded = await _discoverBridge.load();
    } catch (_) {
      loaded = BridgedDiscoverExclusions.empty;
    }
    if (!mounted || seq != _discoverExclusionsLoadSeq) {
      return _discoverExclusions;
    }
    var hydratedCompletion = false;
    if (loaded.hasExclusions) {
      final origin = _currentSiteOrigin.isNotEmpty
          ? _currentSiteOrigin
          : _safeReadSiteOrigin();
      final existingComics = <ComicSimple>[
        for (final pick in _session.picks) pick.comic,
        for (final pick in _session.pendingPicks) pick.comic,
        if (_wideSession != null)
          for (final pick in _wideSession!.picks) pick.comic,
      ];
      if (existingComics.isNotEmpty) {
        await _warmDiscoverTagCache(
          origin,
          existingComics.map((comic) => comic.id),
          exclusions: loaded,
        );
        if (!mounted || seq != _discoverExclusionsLoadSeq) {
          return _discoverExclusions;
        }
        if (loaded.needsCompletionMetadata) {
          await _discoverBridge.hydrateCompletionForComics(
            origin: origin,
            comics: existingComics,
            exclusions: loaded,
            tagCache: _tagCache,
          );
          if (!mounted || seq != _discoverExclusionsLoadSeq) {
            return _discoverExclusions;
          }
          hydratedCompletion = true;
        }
      }
    }
    _applyDiscoverExclusions(loaded, forceRefresh: hydratedCompletion);
    return loaded;
  }

  void _onDiscoverBridgeChanged() {
    if (!mounted) {
      return;
    }
    if (!discoverEnabled.value) {
      _discoverExclusionsLoadSeq++;
      _discoverMetadataIndex.setDiscoverBridgeNeedsMetadata(false);
      _discoverBridge.clearCompletionCache();
      _applyDiscoverExclusions(BridgedDiscoverExclusions.empty);
      return;
    }
    if (widget.controller.isEnabled) {
      unawaited(_loadDiscoverExclusions());
    }
  }

  void _onDiscoveryStateChanged() {
    if (!mounted) {
      return;
    }
    unawaited(_loadDiscoveryState());
  }

  void _onDiscoverEnabledChanged() {
    if (!mounted) {
      return;
    }
    if (!discoverEnabled.value) {
      _discoverExclusionsLoadSeq++;
      _discoverMetadataIndex.setDiscoverBridgeNeedsMetadata(false);
      _discoverBridge.clearCompletionCache();
      _applyDiscoverExclusions(BridgedDiscoverExclusions.empty);
      return;
    }
    if (widget.controller.isEnabled) {
      unawaited(_loadDiscoverExclusions());
    }
  }

  Future<Set<int>> _loadBatchPreflight() async {
    final savedListIdsFuture = _loadSavedListIds();
    final discoverExclusionsFuture = _loadDiscoverExclusions();
    final results = await Future.wait<Object>(<Future<Object>>[
      savedListIdsFuture,
      discoverExclusionsFuture,
    ]);
    return results[0] as Set<int>;
  }

  Future<Set<int>> _loadSavedListIds() async {
    try {
      final host = canonicalizeReadingListHost(_safeReadSiteOrigin());
      final snapshot = await _readingListStore.loadSavedWorkIds(
        sourceHost: host.isEmpty ? null : host,
      );
      if (!mounted) {
        return snapshot.ids;
      }
      setState(() {
        _savedListIds = snapshot.ids;
        _savedListReadError = snapshot.warning;
      });
      return snapshot.ids;
    } catch (_) {
      if (mounted) {
        setState(() {
          _savedListReadError = '已保存清单读取失败，暂未按清单去重，当前结果已保留';
        });
      }
      // Never clear existing _savedListIds or current displayed results on failure.
      return _savedListIds;
    }
  }

  Future<void> _savePicksToReadingList(
    List<DiscoveryPick> picks, {
    required bool isWide,
  }) async {
    if (picks.isEmpty || !mounted) {
      return;
    }
    if (isWide && (_wideLoading || _wideScanning || _wideEnriching)) {
      _showDiscoveryFeedback('扫描或精准重排进行中，请完成后再保存');
      return;
    }
    if (_savingToList) {
      return;
    }
    final previous = _saveListLock;
    final done = Completer<void>();
    final current = done.future;
    _saveListLock = current;
    setState(() {
      _savingToList = true;
    });
    try {
      if (previous != null) {
        await previous;
      }
      final now = DateTime.now();
      final nowMs = now.millisecondsSinceEpoch;
      final dateText =
          '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
      final batchLabel = '${isWide ? '综合发现' : '标签发现'} · $dateText';
      final sourceHost = canonicalizeReadingListHost(_safeReadSiteOrigin());
      final enriched = _wideEnrichResult;
      final entries = <ReadingListWorkEntry>[
        for (final pick in picks)
          if (pick.comic.id > 0 && pick.comic.title.trim().isNotEmpty)
            ReadingListWorkEntry(
              id: pick.comic.id,
              title: pick.comic.title,
              cover: pick.comic.cover,
              sourceHost: sourceHost,
              savedAtMs: nowMs,
              pageCount:
                  pick.comic.pageCount ??
                  enriched?.resolvedPageCountById[pick.comic.id],
              tags:
                  enriched?.resolvedTagsById[pick.comic.id] ?? pick.matchedTags,
              listedDate: _formatListedYearMonth(pick.comic.listedDate),
              batchLabel: batchLabel,
            ),
      ];
      if (entries.isEmpty) {
        if (mounted) {
          _showDiscoveryFeedback('没有可保存的有效作品');
        }
        return;
      }
      final result = await _readingListStore.saveEntries(
        entries,
        sourceKind: isWide ? 'wide_recommend' : 'recommend',
        batchLabel: batchLabel,
        savedAtMs: nowMs,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _savedListIds = Set<int>.unmodifiable(<int>{
          ..._savedListIds,
          for (final entry in entries) entry.id,
        });
        _savedListReadError = result.metaPersisted ? null : result.metaError;
      });
      final baseMessage =
          '已保存到「${result.list.name}」：新增 ${result.addedCount} 部，已存在 ${result.duplicateCount} 部';
      final fullMessage = (!result.metaPersisted && result.metaError != null)
          ? '$baseMessage（${result.metaError}）'
          : baseMessage;
      _showDiscoveryFeedback(
        fullMessage,
        duration: const Duration(seconds: 6),
        action: SnackBarAction(
          key: discoveryClearAfterSaveActionKey,
          label: '清空结果',
          onPressed: () {
            _clearAndResetSession(notice: '已清空当前结果，可重新搜索');
          },
        ),
      );
    } on FormatException catch (error) {
      if (mounted) {
        final reason = error.message.trim();
        _showDiscoveryFeedback(
          reason.isEmpty ? '保存到我的清单失败，请重试' : '保存失败：$reason',
        );
      }
    } catch (_) {
      if (mounted) {
        _showDiscoveryFeedback('保存到我的清单失败，请重试');
      }
    } finally {
      if (identical(_saveListLock, current)) {
        _saveListLock = null;
      }
      if (!done.isCompleted) {
        done.complete();
      }
      if (mounted) {
        setState(() {
          _savingToList = false;
        });
      }
    }
  }

  void _showDiscoveryFeedback(
    String message, {
    SnackBarAction? action,
    Duration duration = const Duration(seconds: 3),
  }) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null || !messenger.mounted) {
      return;
    }
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(message), duration: duration, action: action),
      );
  }

  bool _hasActiveRecommendProfile(RecommendViewSnapshot snap) {
    return snap.isEnabled &&
        snap.ranking?.profile != null &&
        _candidateTags.isNotEmpty;
  }

  void _applyResolvedDiscoveryMode() {
    if (_userToggledModeInSession) {
      return;
    }
    final persisted = _persistedWideMode;
    if (persisted != null) {
      _wideMode = persisted;
      return;
    }
    _wideMode = _hasActiveRecommendProfile(widget.controller.snapshot);
  }

  Future<void> _loadDiscoveryModePreference() async {
    try {
      final loaded = await _modePreferenceStore.load();
      if (!mounted) {
        return;
      }
      _persistedWideMode = loaded;
      if (_userToggledModeInSession) {
        return;
      }
      final nextWide =
          loaded ?? _hasActiveRecommendProfile(widget.controller.snapshot);
      if (_wideMode != nextWide) {
        setState(() {
          _wideMode = nextWide;
        });
      }
    } catch (_) {
      // Missing/uninitialized local KV stays graceful without blocking UI.
    }
  }

  Future<void> _loadDiscoveryState() async {
    try {
      final loaded = await _stateStore.load();
      if (!mounted) {
        return;
      }
      setState(() {
        final mergedDismissed = <int>{
          ...loaded.dismissedIds,
          ..._pendingDismissals.keys,
        };
        _discoveryState = loaded.withDismissed(mergedDismissed);
        final hard = _hardExcludedIds(widget.controller.snapshot);
        _sessionSelectedIds.removeAll(hard);
        final excludedIds = _effectiveExcludedIds(widget.controller.snapshot);
        _session = _session.withoutExcludedIds(excludedIds);
        _wideSession?.hideKnown(excludedIds);
      });
    } catch (_) {
      // Missing/uninitialized local KV stays graceful without blocking UI.
    }
  }

  /// Work IDs that must unconditionally remain excluded regardless of whether
  /// the user previously opened their detail page during this session.
  /// Temporary dismissed IDs stay out of this set so undo during the snackbar
  /// window can still restore them even if a load happened meanwhile.
  Set<int> _hardExcludedIds(RecommendViewSnapshot snap) {
    final base = collectHardExcludedWorkIds(snap);
    if (_detailExcludedIds.isEmpty) {
      return base;
    }
    return <int>{...base, ..._detailExcludedIds};
  }

  Set<int> _effectiveExcludedIds(RecommendViewSnapshot snap) {
    final base = collectKnownExcludedWorkIds(snap);
    final hard = _hardExcludedIds(snap);
    if (_discoveryState.dismissedIds.isEmpty &&
        _detailExcludedIds.isEmpty &&
        _sessionSelectedIds.isEmpty) {
      return base;
    }
    return <int>{
      for (final id in base)
        if (!_sessionSelectedIds.contains(id) || hard.contains(id)) id,
      ..._discoveryState.dismissedIds,
      ..._detailExcludedIds,
    };
  }

  void _persistSeenIds(Iterable<int> ids) {
    final positive = <int>[
      for (final id in ids)
        if (id > 0) id,
    ];
    if (positive.isEmpty) {
      return;
    }
    unawaited(
      _stateStore
          .recordSeen(positive)
          .then((_) {
            if (!mounted) {
              return;
            }
            // Merge only the seen delta so optimistic dismiss/undo state is
            // never overwritten by a stale recordSeen snapshot.
            _discoveryState = _discoveryState.withSeen(positive);
          })
          .catchError((_) {}),
    );
  }

  void _recordDetailExcludedIds(Set<int> ids) {
    if (ids.isEmpty) {
      return;
    }
    _detailExcludedIds.addAll(ids);
    _sessionSelectedIds.removeAll(ids);
    _session = _session.withoutExcludedIds(ids);
    _wideSession?.hideKnown(ids);
  }

  void _restorePendingDismiss(_PendingDismissSnapshot snapshot) {
    final id = snapshot.id;
    _discoveryState = _discoveryState.withoutDismissed(<int>[id]);
    final hardAfter = _hardExcludedIds(widget.controller.snapshot);
    if (snapshot.wasSelected && !hardAfter.contains(id)) {
      _sessionSelectedIds.add(id);
    }
    if (!hardAfter.contains(id)) {
      if (snapshot.manualListGen == _manualListGen &&
          snapshot.manualPick != null &&
          snapshot.manualIndex != null) {
        _session = _session.restorePickAt(
          snapshot.manualPick!,
          snapshot.manualIndex!,
        );
      }
      if (snapshot.wideListGen == _wideListGen &&
          snapshot.widePick != null &&
          snapshot.wideIndex != null) {
        _wideSession?.unhideAndRestore(
          snapshot.widePick!,
          snapshot.wideIndex!,
          isDeeper: snapshot.wideDeeper,
        );
      }
    }
  }

  void _reapplyPendingDismiss(_PendingDismissSnapshot snapshot) {
    final id = snapshot.id;
    _sessionSelectedIds.remove(id);
    _discoveryState = _discoveryState.withDismissed(<int>[id]);
    _session = _session.withoutExcludedIds(<int>{id});
    _wideSession?.hideKnown(<int>{id});
  }

  List<WatchedArtist> _activeWatchedArtists(RecommendViewSnapshot snap) {
    if (!snap.isEnabled) {
      return const <WatchedArtist>[];
    }
    final testOverride = widget._watchedArtistsForTest;
    if (testOverride != null) {
      return testOverride();
    }
    return creatorWatchController.state?.authors ?? const <WatchedArtist>[];
  }

  void _onDiscoveryStateStoreChanged() {
    if (!mounted) {
      return;
    }
    final latest = _stateStore.current;
    final mergedDismissed = <int>{
      ...latest.dismissedIds,
      ..._pendingDismissals.keys,
    };
    final nextState = latest.withDismissed(mergedDismissed);
    setState(() {
      _discoveryState = nextState;
      final hard = _hardExcludedIds(widget.controller.snapshot);
      _sessionSelectedIds.removeAll(hard);
      final excludedIds = _effectiveExcludedIds(widget.controller.snapshot);
      _session = _session.withoutExcludedIds(excludedIds);
      _wideSession?.hideKnown(excludedIds);
    });
  }

  List<String> _resolveLocalTagsForNegativeFeedback(DiscoveryPick pick) {
    final resolved = <String>[];
    final seen = <String>{};
    void addTag(String raw) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) {
        return;
      }
      final key = _tagKey(trimmed);
      if (seen.add(key)) {
        resolved.add(trimmed);
      }
    }

    final cached = resolveLocalQuickActionTagsSync(
      comicId: pick.comic.id,
      origin: _currentSiteOrigin,
      tagCache: _tagCache,
    );
    for (final tag in cached) {
      addTag(tag);
    }
    for (final tag in pick.matchedTags) {
      addTag(tag);
    }
    return List<String>.unmodifiable(resolved);
  }

  Future<void> _showDiscoveryNegativeFeedbackSheet(
    BuildContext context,
    DiscoveryPick pick,
  ) async {
    if (!mounted || pick.comic.id <= 0) {
      return;
    }
    final localTags = _resolveLocalTagsForNegativeFeedback(pick);
    final canBlockTag = widget.controller.isEnabled;
    final parentContext = context;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) {
        final theme = Theme.of(sheetContext);
        final cs = theme.colorScheme;
        final muted = cs.onSurface.withValues(alpha: 0.72);
        return SafeArea(
          child: Padding(
            key: discoveryNegativeFeedbackSheetKey,
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '减少类似推荐',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  pick.comic.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(color: muted),
                ),
                const SizedBox(height: 10),
                ListTile(
                  key: discoveryNegativeFeedbackHideOnlyKey,
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.visibility_off_outlined),
                  title: const Text('仅隐藏此作品'),
                  subtitle: const Text('不影响标签偏好，可在偏好分析的「已隐藏」中恢复'),
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    _dismissPick(pick.comic);
                  },
                ),
                if (canBlockTag) ...[
                  const Divider(height: 16),
                  Text(
                    '或选择要屏蔽的标签',
                    style: theme.textTheme.labelLarge?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 8),
                  if (localTags.isNotEmpty)
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 160),
                      child: SingleChildScrollView(
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          children: [
                            for (final tag in localTags)
                              ActionChip(
                                key: discoveryNegativeFeedbackBlockTagKey(tag),
                                avatar: Icon(
                                  Icons.block,
                                  size: 16,
                                  color: cs.error,
                                ),
                                label: Text(tag),
                                visualDensity: VisualDensity.compact,
                                onPressed: () {
                                  Navigator.of(sheetContext).pop();
                                  _dismissPick(pick.comic, showSnackBar: false);
                                  if (!mounted) {
                                    return;
                                  }
                                  unawaited(
                                    addExcludedTagToRecommendWithUndo(
                                      parentContext,
                                      tag: tag,
                                      controller: widget.controller,
                                    ),
                                  );
                                },
                              ),
                          ],
                        ),
                      ),
                    )
                  else
                    Text(
                      '暂无本地缓存标签，可先查看详情或仅隐藏此作品。',
                      style: theme.textTheme.bodySmall?.copyWith(color: muted),
                    ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  void _dismissPick(ComicSimple comic, {bool showSnackBar = true}) {
    final id = comic.id;
    if (id <= 0 || !mounted) {
      return;
    }
    final manualIndex = _session.picks.indexWhere((p) => p.comic.id == id);
    final widePicks = _wideSession?.picks ?? const <DiscoveryPick>[];
    final wideIndex = widePicks.indexWhere((p) => p.comic.id == id);
    final snapshot = _PendingDismissSnapshot(
      id: id,
      manualIndex: manualIndex >= 0 ? manualIndex : null,
      manualPick: manualIndex >= 0 ? _session.picks[manualIndex] : null,
      manualListGen: _manualListGen,
      wideIndex: wideIndex >= 0 ? wideIndex : null,
      widePick: wideIndex >= 0 ? widePicks[wideIndex] : null,
      wideListGen: _wideListGen,
      wideDeeper: _wideSession?.deeperIds.contains(id) ?? false,
      wasSelected: _sessionSelectedIds.contains(id),
    );
    final opSeq = ++_dismissOpSeq;
    _latestDismissOpById[id] = opSeq;
    _pendingDismissals[id] = snapshot;
    var dismissPersisted = false;
    var snackBarClosed = !showSnackBar;

    void cleanupIfSettled() {
      if (dismissPersisted &&
          snackBarClosed &&
          _latestDismissOpById[id] == opSeq) {
        _pendingDismissals.remove(id);
        _latestDismissOpById.remove(id);
      }
    }

    setState(() {
      _reapplyPendingDismiss(snapshot);
    });
    unawaited(
      _stateStore
          .dismiss(<int>[id])
          .then((next) {
            if (!mounted || _latestDismissOpById[id] != opSeq) {
              return;
            }
            // Apply incremental single-ID delta so concurrent dismissals of
            // other IDs are never clobbered.
            setState(() {
              _discoveryState = _discoveryState.withDismissed(<int>[id]);
            });
            dismissPersisted = true;
            cleanupIfSettled();
          })
          .catchError((_) {
            if (!mounted || _latestDismissOpById[id] != opSeq) {
              return;
            }
            final saved = _pendingDismissals.remove(id) ?? snapshot;
            _latestDismissOpById.remove(id);
            setState(() {
              _restorePendingDismiss(saved);
            });
            _showDiscoveryFeedback('忽略保存失败，已恢复该作品');
          }),
    );
    if (!showSnackBar) {
      return;
    }
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.hideCurrentSnackBar();
    final snackController = messenger?.showSnackBar(
      SnackBar(
        content: const Text('已忽略该作品，后续发现中将尽量隐藏'),
        action: SnackBarAction(
          label: '撤销',
          onPressed: () {
            if (!mounted) {
              return;
            }
            final undoSeq = ++_dismissOpSeq;
            _latestDismissOpById[id] = undoSeq;
            final saved = _pendingDismissals.remove(id) ?? snapshot;
            setState(() {
              _restorePendingDismiss(saved);
            });
            unawaited(
              _stateStore
                  .undismiss(<int>[id])
                  .then((next) {
                    if (!mounted || _latestDismissOpById[id] != undoSeq) {
                      return;
                    }
                    setState(() {
                      _discoveryState = _discoveryState.withoutDismissed(<int>[
                        id,
                      ]);
                    });
                    _latestDismissOpById.remove(id);
                  })
                  .catchError((_) {
                    if (!mounted || _latestDismissOpById[id] != undoSeq) {
                      return;
                    }
                    setState(() {
                      _reapplyPendingDismiss(saved);
                    });
                    _pendingDismissals.remove(id);
                    _latestDismissOpById.remove(id);
                    _showDiscoveryFeedback('撤销忽略失败，请重试');
                  }),
            );
          },
        ),
      ),
    );
    if (snackController != null) {
      unawaited(
        snackController.closed.whenComplete(() {
          snackBarClosed = true;
          cleanupIfSettled();
        }),
      );
    } else {
      snackBarClosed = true;
    }
  }

  @override
  void didUpdateWidget(covariant RecommendDiscoveryScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextBridge = _discoverBridge;
    if (!identical(_subscribedDiscoverBridge, nextBridge)) {
      _subscribedDiscoverBridge.removeListener(_onDiscoverBridgeChanged);
      _subscribedDiscoverBridge = nextBridge;
      _subscribedDiscoverBridge.addListener(_onDiscoverBridgeChanged);
    }
    if (!identical(oldWidget.controller, widget.controller)) {
      oldWidget.controller.removeListener(_onControllerChanged);
      widget.controller.addListener(_onControllerChanged);
      _profileLoadSeq++;
      _loadingLocalProfile = false;
      _invalidateSession(clearNotice: true);
      _profileInitialized = false;
      _profileExcludedKey = '';
      _selectionStyleId = '';
      _selectionManuallyEdited = false;
      _manualSelectionsByStyle.clear();
      _lastLoggedIn = _safeIsLoggedIn();
      _activeStyleId = widget.controller.activeStyleId;
      _activeStyleEpoch = widget.controller.styleEpoch;
      _syncRecommendStatsScope();
      _syncFromController(initial: true);
      if (!widget.controller.isOptInLoaded ||
          (widget.controller.isEnabled &&
              widget.controller.snapshot.ranking == null)) {
        unawaited(_ensureLocalProfileReady());
      }
    }
  }

  @override
  void dispose() {
    // Persist the current session snapshot so leaving this screen (e.g. to
    // read a comic or switch tabs) keeps discovered picks and any active
    // background enrichment task alive for seamless resume on return.
    _saveToSessionState();
    _sessionController.removeListener(_onSessionControllerChanged);
    DiscoveryStateStore.changes.removeListener(_onDiscoveryStateStoreChanged);
    _requestEpoch++;
    _profileLoadSeq++;
    _wideScrollController.dispose();
    _wideEpoch++;
    widget.controller.removeListener(_onControllerChanged);
    creatorWatchController.removeListener(_onCreatorWatchChanged);
    discoverEnabled.removeListener(_onDiscoverEnabledChanged);
    _subscribedDiscoverBridge.removeListener(_onDiscoverBridgeChanged);
    DiscoveryStateStore.changes.removeListener(_onDiscoveryStateChanged);
    host_config.hostEvent.removeListener(_onHostChanged);
    login_config.loginEvent.removeListener(_onLoginChanged);
    _stats.dispose();
    super.dispose();
  }

  bool _safeIsLoggedIn() {
    try {
      return login_config.loginState == login_config.LoginState.success;
    } catch (_) {
      return false;
    }
  }

  String _excludedTagsKeyOf(TagPreferenceProfile? profile) {
    if (profile == null) {
      return '';
    }
    final sorted = profile.excludedTags.toList()..sort();
    return sorted.join('\u0000');
  }

  String _safeAccountScopeKey() {
    final override = widget._accountScopeForTest;
    if (override != null) {
      return recommendAccountScopeId(override());
    }
    try {
      return recommendAccountScopeId(account.activeAccountScope());
    } catch (_) {
      return recommendAccountScopeId(null);
    }
  }

  void _onLoginChanged() {
    if (!mounted) {
      return;
    }
    _syncRecommendStatsScope();
    final nowLoggedIn = _safeIsLoggedIn();
    final wasLoggedIn = _lastLoggedIn;
    final nextScope = _safeAccountScopeKey();
    final prevScope = _lastAccountScope;
    final scopeChanged = nextScope != prevScope;
    final loggedOut = wasLoggedIn && !nowLoggedIn;
    if (!scopeChanged && !loggedOut) {
      _lastLoggedIn = nowLoggedIn;
      _lastAccountScope = nextScope;
      return;
    }
    // Preserve previous account scope separately before switching, and cancel
    // any active background enrichment for the prior account scope so it never
    // issues upstream requests under the newly active account session.
    _saveToSessionState(scopeOverride: prevScope);
    _sessionController.onActiveAccountScopeChanged(
      nextScope,
      loggedOut: loggedOut,
    );
    _lastLoggedIn = nowLoggedIn;
    _lastAccountScope = nextScope;
    _lastSeenScopeRevision = _sessionController.revisionForScope(nextScope);
    unawaited(_loadDiscoveryState());
    unawaited(_loadDiscoveryModePreference());
    _discoverExclusionsLoadSeq++;
    _discoverExclusions = BridgedDiscoverExclusions.empty;
    _discoverBridge.clearCompletionCache();
    if (widget.controller.isEnabled) {
      unawaited(_loadDiscoverExclusions());
    }
    if (widget._watchedArtistsForTest == null) {
      unawaited(() async {
        try {
          await creatorWatchController.reloadForScopeChange();
        } catch (_) {}
      }());
    }
    final hadWork =
        _loadingBatch || _session.hasSearched || _session.hasResults;
    final hadWideWork = _wideHasWork();
    final noticeText = loggedOut ? '已退出登录，已切换至隔离视图' : '账号已切换，已切换至该账号发现视图';
    setState(() {
      if (loggedOut) {
        _invalidateSession(
          notice: hadWork ? noticeText : null,
          wideNotice: hadWideWork ? noticeText : null,
        );
        _saveToSessionState(scopeOverride: nextScope);
      } else {
        final restored = _restoreFromSessionState();
        if (!restored) {
          _invalidateSession(
            notice: hadWork ? noticeText : null,
            wideNotice: hadWideWork ? noticeText : null,
          );
          _saveToSessionState(scopeOverride: nextScope);
        }
      }
    });
  }

  String _safeReadSiteOrigin() {
    final override = widget._currentSiteOriginForTest;
    if (override != null) {
      return override();
    }
    try {
      return host_config.host;
    } catch (_) {
      return '';
    }
  }

  String _formatSiteLabel(String origin) {
    if (origin.isEmpty) {
      return '当前站点';
    }
    final preset = host_config.presetHostMap[origin];
    if (preset != null) {
      return preset;
    }
    final parsed = Uri.tryParse(origin);
    if (parsed != null && parsed.host.isNotEmpty) {
      return parsed.host;
    }
    return '当前站点';
  }

  bool _wideHasWork() =>
      _wideLoading ||
      _wideAttempted ||
      (_wideSession?.picks.isNotEmpty ?? false) ||
      ((_wideSession?.failedCount ?? 0) > 0);

  String _wideContextKey({
    required String origin,
    required String styleId,
    required int styleEpoch,
    required String fingerprint,
  }) => '$origin\u0000$styleId\u0000$styleEpoch\u0000$fingerprint';

  static String _watchedArtistsSignature(List<WatchedArtist>? authors) {
    if (authors == null || authors.isEmpty) {
      return '';
    }
    final parts = <String>[
      for (final artist in authors)
        '${artist.name.trim().toLowerCase()}=${artist.aliases.map((a) => a.trim().toLowerCase()).join(',')}',
    ];
    return parts.join('\u0000');
  }

  void _onCreatorWatchChanged() {
    if (!mounted) {
      return;
    }
    final nextSignature = _watchedArtistsSignature(
      creatorWatchController.state?.authors,
    );
    if (_loadingInitialCreatorWatch) {
      _lastWatchedArtistsSignature = nextSignature;
      return;
    }
    if (nextSignature == _lastWatchedArtistsSignature) {
      return;
    }
    _lastWatchedArtistsSignature = nextSignature;
    final hasDisplayedPicks = _wideSession?.picks.isNotEmpty ?? false;
    setState(() {
      if (hasDisplayedPicks) {
        _wideCreatorWatchStale = true;
        _wideResetNotice = null;
      } else {
        _wideResetNotice = '关注画师已更新，查找时将按最新画师列表加权';
      }
    });
  }

  void _resetWideSession({
    String? notice,
    bool clearNotice = false,
    bool clearDetailExcluded = true,
  }) {
    final hadWork = _wideHasWork();
    _wideEpoch++;
    _wideListGen++;
    _wideSession = null;
    _wideSessionKey = '';
    _wideSessionExcludedKey = '';
    _wideProfileStale = false;
    _wideCreatorWatchStale = false;
    if (clearDetailExcluded) {
      _detailExcludedIds.clear();
    }
    _wideLoading = false;
    _wideScanning = false;
    _wideScanProgress = null;
    _wideAttempted = false;
    _wideTagsExpanded = false;
    _wideSessionConfig = WideDiscoverySessionConfig.defaults;
    _wideEnriching = false;
    _wideEnrichIsAuto = false;
    _wideEnrichFromDeepScan = false;
    _wideEnrichAnalyzeAll = false;
    _wideEnrichHasProgress = false;
    _wideEnrichTargetCount = 0;
    _wideEnrichRetryCountdownSeconds = 0;
    _wideEnrichRetryAttempt = 0;
    _wideEnrichMaxRetryAttempts = 0;
    _wideEnrichStage = '';
    _wideEnrichResult = null;
    _wideDisplayedEnrichResult = null;
    _wideHasDeferredRerank = false;
    _wideUnenrichedAppendedCount = 0;
    if (clearNotice) {
      _wideResetNotice = null;
    } else if (hadWork) {
      _wideResetNotice = notice ?? '上下文已变化，已清空综合发现结果，请重新查找';
    }
    _sessionController
        .existingStateForScope(_lastAccountScope)
        ?.resetWide(
          notice: _wideResetNotice,
          clearNotice: clearNotice,
          clearDetailExcluded: clearDetailExcluded,
        );
  }

  /// Marks the existing wide list as stale after a non-exclusion profile
  /// update, cancelling in-flight wide work without wiping visible results or
  /// scroll position.
  void _markWideProfileStale(Set<int> excludedIds) {
    final wasLoading = _wideLoading || _wideScanning || _wideEnriching;
    final hasDisplayedPicks = _wideSession?.picks.isNotEmpty ?? false;
    _wideEpoch++;
    _wideLoading = false;
    _wideScanning = false;
    _wideEnriching = false;
    final stored = _sessionController.existingStateForScope(_lastAccountScope);
    if (stored != null) {
      stored.wideEnrichEpoch++;
      stored.wideEnriching = false;
      stored.wideEnrichRetryCountdownSeconds = 0;
    }
    _wideSession?.hideKnown(excludedIds);
    if (hasDisplayedPicks) {
      _wideProfileStale = true;
      _wideResetNotice = null;
    } else if (wasLoading || _wideHasWork()) {
      _wideProfileStale = false;
      _wideResetNotice = '阅读偏好已更新，已取消进行中的旧请求，请重新查找';
    }
  }

  void _rerankWideForNewProfile() {
    final snap = widget.controller.snapshot;
    final profile = snap.ranking?.profile;
    final oldSession = _wideSession;
    if (!snap.isEnabled || profile == null || oldSession == null) {
      return;
    }
    final hard = _hardExcludedIds(snap);
    _sessionSelectedIds.removeAll(hard);
    final excludedIds = _effectiveExcludedIds(snap);
    final previousPicks = _currentWidePicks(oldSession, snap);
    final prevEnrich = _wideEnrichResult;
    final resolvedTags =
        prevEnrich?.resolvedTagsById ?? const <int, List<String>>{};
    final resolvedPageCounts =
        prevEnrich?.resolvedPageCountById ?? const <int, int>{};
    final resolvedFavoriteCounts =
        prevEnrich?.resolvedFavoriteCountById ?? const <int, int>{};
    final newSession = WideDiscoverySession.fromRerankedPicks(
      profile: profile,
      seed: 0,
      previousPicks: previousPicks,
      excludedIds: excludedIds,
      hardExcludedIds: hard,
      resolvedTagsById: resolvedTags,
      resolvedPageCountById: resolvedPageCounts,
      resolvedFavoriteCountById: resolvedFavoriteCounts,
      initialTagMaxPages: oldSession.observedTagMaxPages,
      priorSeenIds: Set<int>.of(_discoveryState.seenIds),
      explicitlySelectedIds: Set<int>.of(_sessionSelectedIds),
      displayedDeeperIds: oldSession.deeperIds,
      watchedArtists: _activeWatchedArtists(snap),
      discoverExclusions: _discoverExclusions,
      discoverMetadataLookup: _lookupDiscoverMetadata,
      sessionConfig: _wideSessionConfig,
    );
    DetailEnrichProgress? retainedEnrichResult;
    if (prevEnrich != null && newSession.picks.isNotEmpty) {
      final survivingIds = <int>{
        for (final pick in newSession.picks) pick.comic.id,
      };
      final retainedTags = <int, List<String>>{
        for (final entry in prevEnrich.resolvedTagsById.entries)
          if (survivingIds.contains(entry.key)) entry.key: entry.value,
      };
      final retainedPageCounts = <int, int>{
        for (final entry in prevEnrich.resolvedPageCountById.entries)
          if (survivingIds.contains(entry.key)) entry.key: entry.value,
      };
      final retainedFavoriteCounts = <int, int>{
        for (final entry in prevEnrich.resolvedFavoriteCountById.entries)
          if (survivingIds.contains(entry.key)) entry.key: entry.value,
      };
      final retainedEnrichedIds = <int>{
        for (final id in prevEnrich.enrichedIds)
          if (survivingIds.contains(id)) id,
      };
      if (retainedTags.isNotEmpty ||
          retainedPageCounts.isNotEmpty ||
          retainedFavoriteCounts.isNotEmpty ||
          retainedEnrichedIds.isNotEmpty) {
        retainedEnrichResult = DetailEnrichProgress(
          cacheHits: retainedEnrichedIds.length,
          fetchedCount: 0,
          fetchAttempted: 0,
          budget: 0,
          failedCount: 0,
          excludedCount: 0,
          rateLimited: false,
          cancelled: false,
          stopReason: DetailEnrichStopReason.completed,
          picks: List<DiscoveryPick>.unmodifiable(newSession.picks),
          enrichedIds: Set<int>.unmodifiable(retainedEnrichedIds),
          excludedIds: const <int>{},
          resolvedTagsById: Map<int, List<String>>.unmodifiable(retainedTags),
          resolvedPageCountById: Map<int, int>.unmodifiable(retainedPageCounts),
          resolvedFavoriteCountById: Map<int, int>.unmodifiable(
            retainedFavoriteCounts,
          ),
        );
      }
    }
    setState(() {
      _wideEpoch++;
      _wideListGen++;
      _wideLoading = false;
      _wideScanning = false;
      _wideEnriching = false;
      _wideSession = newSession;
      _wideDisplayedEnrichResult = retainedEnrichResult;
      _wideHasDeferredRerank = false;
      _wideEnrichResult = retainedEnrichResult;
      _wideProfileStale = false;
      _wideCreatorWatchStale = false;
      final stored = _sessionController.existingStateForScope(
        _lastAccountScope,
      );
      if (stored != null) {
        stored.wideEnrichEpoch++;
        stored.wideEnriching = false;
        stored.wideEnrichRetryCountdownSeconds = 0;
        stored.wideSession = newSession;
        stored.wideEnrichResult = retainedEnrichResult;
        stored.wideDisplayedEnrichResult = retainedEnrichResult;
        stored.widePendingRerankResult = null;
        stored.wideHasDeferredRerank = false;
      }
      _wideSessionKey = _wideContextKey(
        origin: _currentSiteOrigin,
        styleId: widget.controller.activeStyleId,
        styleEpoch: widget.controller.styleEpoch,
        fingerprint: buildDiscoveryProfileFingerprint(snap),
      );
      _wideSessionExcludedKey = _excludedTagsKeyOf(profile);
      _wideResetNotice = '已按最新偏好重新排序';
    });
  }

  void _applyDeferredWideRerank() {
    if (!_sessionController.applyDeferredWideRerank(_lastAccountScope)) {
      return;
    }
    if (mounted) {
      setState(() {
        _restoreFromSessionState(includeEnrichOnly: true);
      });
    }
    if (_wideScrollController.hasClients) {
      unawaited(
        _wideScrollController.animateTo(
          0,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        ),
      );
    }
  }

  void _invalidateSession({
    String? notice,
    String? wideNotice,
    bool clearNotice = false,
  }) {
    _requestEpoch++;
    _manualListGen++;
    _loadingBatch = false;
    _loadingFreshBatch = false;
    _inFlightTags = const <String>[];
    _session = DiscoverySessionState.empty;
    _resetWideSession(notice: wideNotice ?? notice, clearNotice: clearNotice);
    if (clearNotice) {
      _resetNotice = null;
    } else if (notice != null) {
      _resetNotice = notice;
    }
  }

  Future<void> _ensureLocalProfileReady() async {
    final controller = widget.controller;
    final seq = ++_profileLoadSeq;
    _loadingLocalProfile = true;
    try {
      await controller.ensureOptInLoaded();
      if (!mounted ||
          seq != _profileLoadSeq ||
          !identical(widget.controller, controller)) {
        return;
      }
      if (controller.isEnabled && controller.snapshot.ranking == null) {
        await controller.loadView();
      }
    } catch (_) {
      // Local profile load failure stays local; discovery remains disabled.
    } finally {
      if (mounted &&
          seq == _profileLoadSeq &&
          identical(widget.controller, controller)) {
        setState(() {
          _loadingLocalProfile = false;
          _syncFromController(initial: !_profileInitialized);
        });
      }
    }
  }

  void _onHostChanged() {
    if (!mounted) {
      return;
    }
    final nextOrigin = _safeReadSiteOrigin();
    if (nextOrigin == _currentSiteOrigin) {
      return;
    }
    _currentSiteOrigin = nextOrigin;
    _syncRecommendStatsScope();
    _discoverExclusionsLoadSeq++;
    _discoverExclusions = BridgedDiscoverExclusions.empty;
    _discoverBridge.clearCompletionCache();
    if (widget.controller.isEnabled) {
      unawaited(_loadDiscoverExclusions());
    }
    final hadWork =
        _loadingBatch || _session.hasSearched || _session.hasResults;
    final hadWideWork = _wideHasWork();
    setState(() {
      _currentSiteOrigin = nextOrigin;
      _invalidateSession(
        notice: hadWork ? '站点已切换，已清空旧结果，请重新查找' : null,
        wideNotice: hadWideWork ? '站点已切换，已清空旧结果，请重新查找' : null,
      );
    });
  }

  void _onControllerChanged() {
    if (!mounted) {
      return;
    }
    _syncRecommendStatsScope();
    final wasEnabled = _profileInitialized;
    setState(() {
      _syncFromController(initial: false);
    });
    if (!widget.controller.isEnabled) {
      _discoverExclusionsLoadSeq++;
      _applyDiscoverExclusions(BridgedDiscoverExclusions.empty);
    } else if (!wasEnabled) {
      unawaited(_loadDiscoverExclusions());
    }
  }

  List<String> get _initialSeedTagsNormalized {
    final normalized = normalizeRecommendTagList(widget.initialSeedTags);
    if (normalized.isEmpty) {
      return const <String>[];
    }
    return List<String>.unmodifiable(normalized.take(maxDiscoverySelectedTags));
  }

  bool _applyInitialSeedTagsIfNeeded(List<String> baseCandidates) {
    if (_initialSeedApplied) {
      return false;
    }
    final seed = _initialSeedTagsNormalized;
    if (seed.isEmpty) {
      return false;
    }
    _initialSeedApplied = true;
    final seen = <String>{};
    final merged = <String>[];
    for (final tag in seed) {
      if (seen.add(_tagKey(tag))) {
        merged.add(tag);
      }
    }
    for (final tag in baseCandidates) {
      if (seen.add(_tagKey(tag))) {
        merged.add(tag);
      }
    }
    _candidateTags = List<String>.unmodifiable(merged);
    _selectedTags = seed;
    _selectionManuallyEdited = true;
    _wideMode = false;
    _userToggledModeInSession = true;
    return true;
  }

  void _syncFromController({required bool initial}) {
    final snap = widget.controller.snapshot;
    final nextFp = buildDiscoveryProfileFingerprint(snap);
    final nextStyleId = widget.controller.activeStyleId;
    final nextStyleEpoch = widget.controller.styleEpoch;
    var styleContextChanged = false;
    if (nextStyleId != _activeStyleId || nextStyleEpoch != _activeStyleEpoch) {
      final hadWork =
          _loadingBatch || _session.hasSearched || _session.hasResults;
      final hadWideWork = _wideHasWork();
      _activeStyleId = nextStyleId;
      _activeStyleEpoch = nextStyleEpoch;
      styleContextChanged = true;
      _invalidateSession(
        notice: hadWork ? '口味风格已切换，已清空旧结果，请重新查找' : null,
        wideNotice: hadWideWork ? '口味风格已切换，已清空综合发现结果，请重新查找' : null,
      );
    }

    if (!snap.isEnabled) {
      _clearStatsForOptOut();
      _profileFingerprint = nextFp;
      _profileExcludedKey = '';
      _profileInitialized = true;
      _candidateTags = const <String>[];
      _selectedTags = const <String>[];
      _selectionStyleId = '';
      _selectionManuallyEdited = false;
      _manualSelectionsByStyle.clear();
      _invalidateSession(clearNotice: true);
      return;
    }

    final profile = snap.ranking?.profile;
    if (profile == null) {
      // Transient no-profile states (e.g. an in-flight style transition) keep
      // the current candidates and selection; a new style is initialized only
      // once its actual profile loads below.
      if (!styleContextChanged && nextFp != _profileFingerprint) {
        _profileFingerprint = nextFp;
        _profileExcludedKey = '';
        _candidateTags = const <String>[];
        _selectedTags = const <String>[];
        _selectionStyleId = '';
        _selectionManuallyEdited = false;
        _invalidateSession(clearNotice: true);
      }
      return;
    }

    final nextExcludedKey = _excludedTagsKeyOf(profile);
    if (initial || !_profileInitialized || nextStyleId != _selectionStyleId) {
      _rememberManualSelection();
      _profileFingerprint = nextFp;
      _profileExcludedKey = nextExcludedKey;
      _profileInitialized = true;
      final candidates = buildDiscoveryCandidateTags(profile);
      if (_applyInitialSeedTagsIfNeeded(candidates)) {
        _selectionStyleId = nextStyleId;
        return;
      }
      final savedManual = _manualSelectionsByStyle[nextStyleId];
      if (savedManual != null) {
        final reconciled = reconcileDiscoverySelection(
          profile: profile,
          candidates: candidates,
          previousSelected: savedManual,
        );
        _candidateTags = reconciled.candidates;
        _selectedTags = reconciled.selected;
        _selectionManuallyEdited = true;
      } else {
        _candidateTags = candidates;
        _selectedTags = initialSelectedDiscoveryTags(profile, candidates);
        _selectionManuallyEdited = false;
      }
      _selectionStyleId = nextStyleId;
      _applyResolvedDiscoveryMode();
      return;
    }

    if (_candidateTags.isEmpty &&
        !_selectionManuallyEdited &&
        nextFp != _profileFingerprint) {
      _profileFingerprint = nextFp;
      _profileExcludedKey = nextExcludedKey;
      _profileInitialized = true;
      _candidateTags = buildDiscoveryCandidateTags(profile);
      _selectedTags = initialSelectedDiscoveryTags(profile, _candidateTags);
      _applyResolvedDiscoveryMode();
      return;
    }

    if (nextExcludedKey != _profileExcludedKey) {
      final hadWork =
          _loadingBatch || _session.hasSearched || _session.hasResults;
      final hadWideWork = _wideHasWork();
      _profileFingerprint = nextFp;
      _profileExcludedKey = nextExcludedKey;
      _profileInitialized = true;
      final candidates = buildDiscoveryCandidateTags(profile);
      if (_selectionManuallyEdited) {
        final reconciled = reconcileDiscoverySelection(
          profile: profile,
          candidates: candidates,
          previousSelected: _selectedTags,
        );
        _candidateTags = reconciled.candidates;
        _selectedTags = reconciled.selected;
        _rememberManualSelection();
      } else {
        _candidateTags = candidates;
        _selectedTags = initialSelectedDiscoveryTags(profile, candidates);
      }
      _invalidateSession(
        notice: hadWork ? '排除标签已变更，已清空旧结果，请重新查找' : null,
        wideNotice: hadWideWork ? '排除标签已变更，已清空旧结果，请重新查找' : null,
      );
      return;
    }

    if (nextFp != _profileFingerprint) {
      // Safe non-exclusion update (e.g., single-work feedback): keep manual
      // tags, selected chips, both lists, and scroll position; cancel in-flight
      // wide work and prune newly excluded IDs.
      final hard = _hardExcludedIds(snap);
      _sessionSelectedIds.removeAll(hard);
      final excludedForPrune = _effectiveExcludedIds(snap);
      _markWideProfileStale(excludedForPrune);
      _applySafeProfileRefresh(
        profile,
        nextFp: nextFp,
        nextExcludedKey: nextExcludedKey,
      );
    }

    final hard = _hardExcludedIds(snap);
    _sessionSelectedIds.removeAll(hard);
    final excludedIds = _effectiveExcludedIds(snap);
    _session = _session.withoutExcludedIds(excludedIds);
    _wideSession?.hideKnown(excludedIds);
  }

  void _rememberManualSelection() {
    if (!_selectionManuallyEdited || _selectionStyleId.isEmpty) {
      return;
    }
    _manualSelectionsByStyle[_selectionStyleId] = List<String>.unmodifiable(
      _selectedTags,
    );
  }

  void _applySafeProfileRefresh(
    TagPreferenceProfile profile, {
    required String nextFp,
    required String nextExcludedKey,
  }) {
    _profileFingerprint = nextFp;
    _profileExcludedKey = nextExcludedKey;
    _profileInitialized = true;
    final reconciled = reconcileDiscoverySelection(
      profile: profile,
      candidates: buildDiscoveryCandidateTags(profile),
      previousSelected: _selectedTags,
    );
    _candidateTags = reconciled.candidates;
    _selectedTags = reconciled.selected;
    _rememberManualSelection();
  }

  String _tagKey(String tag) =>
      widget.controller.snapshot.ranking?.profile.tagKey(tag) ??
      defaultCanonicalizeTag(tag);

  bool _isTagSelected(String tag) {
    final key = _tagKey(tag);
    return _selectedTags.any((t) => _tagKey(t) == key);
  }

  void _toggleTagSelection(String tag) {
    if (!widget.controller.isEnabled) {
      return;
    }
    final key = _tagKey(tag);
    if (key.isEmpty) {
      return;
    }
    final next = List<String>.of(_selectedTags);
    final existingIdx = next.indexWhere((t) => _tagKey(t) == key);
    if (existingIdx >= 0) {
      next.removeAt(existingIdx);
    } else {
      if (next.length >= maxDiscoverySelectedTags) {
        return;
      }
      next.add(tag);
    }
    final candidateOrder = <String, int>{
      for (var i = 0; i < _candidateTags.length; i++)
        _tagKey(_candidateTags[i]): i,
    };
    next.sort(
      (a, b) => (candidateOrder[_tagKey(a)] ?? 999).compareTo(
        candidateOrder[_tagKey(b)] ?? 999,
      ),
    );
    setState(() {
      _selectedTags = List<String>.unmodifiable(next);
      _selectionManuallyEdited = true;
      _rememberManualSelection();
    });
  }

  bool _sameTagList(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (_tagKey(a[i]) != _tagKey(b[i])) {
        return false;
      }
    }
    return true;
  }

  Future<void> _startFreshSearch({List<String>? tagsOverride}) async {
    final snap = widget.controller.snapshot;
    final profile = snap.ranking?.profile;
    if (!snap.isEnabled || profile == null) {
      return;
    }
    final tags = (tagsOverride ?? _selectedTags)
        .take(maxDiscoverySelectedTags)
        .toList(growable: false);
    if (tags.isEmpty) {
      return;
    }
    if (_loadingBatch &&
        _loadingFreshBatch &&
        _sameTagList(_inFlightTags, tags)) {
      return;
    }
    final requests = <({String tag, int page})>[
      for (final tag in tags) (tag: tag, page: 1),
    ];
    await _executeBatch(
      requests: requests,
      requestedTags: tags,
      isFreshSearch: true,
    );
  }

  Future<void> _loadNextBatch() async {
    if (_loadingBatch || !_session.canLoadNextBatch) {
      return;
    }
    if (_session.hasBufferedPicks) {
      final snap = widget.controller.snapshot;
      final excludedIds = _effectiveExcludedIds(snap);
      setState(() {
        _resetNotice = null;
        _session = revealBufferedDiscoveryPicks(
          current: _session,
          excludedIds: excludedIds,
          discoverExclusions: _discoverExclusions,
          discoverMetadataLookup: _lookupDiscoverMetadata,
        );
      });
      return;
    }
    final tags = _session.nextBatchTags;
    final requests = <({String tag, int page})>[
      for (final tag in tags)
        (tag: tag, page: _session.tagCursors[tag]!.nextPage),
    ];
    await _executeBatch(
      requests: requests,
      requestedTags: tags,
      isFreshSearch: false,
    );
  }

  Future<void> _retryFailed({String? singleTag}) async {
    if (_loadingBatch) {
      return;
    }
    if (_session.failedFreshTags.isNotEmpty) {
      if (singleTag == null || _session.failedFreshTags.contains(singleTag)) {
        await _startFreshSearch(tagsOverride: _session.failedFreshTags);
        return;
      }
    }
    final targets = singleTag != null
        ? <String>[
            if (_session.tagCursors[singleTag]?.canRetry ?? false) singleTag,
          ]
        : _session.failedActiveTags;
    if (targets.isEmpty) {
      return;
    }
    final requests = <({String tag, int page})>[
      for (final tag in targets)
        (tag: tag, page: _session.tagCursors[tag]!.retryPage),
    ];
    await _executeBatch(
      requests: requests,
      requestedTags: targets,
      isFreshSearch: false,
    );
  }

  Future<void> _executeBatch({
    required List<({String tag, int page})> requests,
    required List<String> requestedTags,
    required bool isFreshSearch,
  }) async {
    final snapBefore = widget.controller.snapshot;
    final profileBefore = snapBefore.ranking?.profile;
    if (!snapBefore.isEnabled || profileBefore == null || requests.isEmpty) {
      return;
    }

    final originBefore = _safeReadSiteOrigin();
    final styleEpochBefore = widget.controller.styleEpoch;
    final fpBefore = buildDiscoveryProfileFingerprint(snapBefore);
    final epoch = ++_requestEpoch;
    final statsGeneration = _recommendStats.generation;

    setState(() {
      _currentSiteOrigin = originBefore;
      _loadingBatch = true;
      _loadingFreshBatch = isFreshSearch;
      _inFlightTags = List<String>.unmodifiable(requestedTags);
      _resetNotice = null;
    });

    final savedListIdsNow = await _loadBatchPreflight();
    if (!mounted || epoch != _requestEpoch) {
      return;
    }

    final isProductionTagLoader = widget._tagPageLoaderForTest == null;
    final loader =
        widget._tagPageLoaderForTest ?? _defaultDiscoveryTagPageLoader;
    final governor =
        widget._requestGovernorForTest ??
        (isProductionTagLoader ? recommendRequestGovernor : null);
    final outcomes = await fetchDiscoveryTagBatch(
      requests,
      loader,
      governor: governor,
      origin: originBefore,
      isCurrent: () => mounted && epoch == _requestEpoch,
    );

    if (!mounted || epoch != _requestEpoch) {
      return;
    }
    final snapAfter = widget.controller.snapshot;
    final profileAfter = snapAfter.ranking?.profile;
    final originAfter = _safeReadSiteOrigin();
    final fpAfter = buildDiscoveryProfileFingerprint(snapAfter);
    final excludedBefore = _excludedTagsKeyOf(profileBefore);
    final excludedAfter = _excludedTagsKeyOf(profileAfter);
    final styleEpochAfter = widget.controller.styleEpoch;
    final contextChanged =
        !snapAfter.isEnabled ||
        profileAfter == null ||
        originAfter != originBefore ||
        excludedAfter != excludedBefore ||
        styleEpochAfter != styleEpochBefore;
    if (contextChanged) {
      final String notice;
      if (!snapAfter.isEnabled) {
        notice = '阅读偏好已关闭或本地数据已重置，已清空旧结果，请重新查找';
      } else if (profileAfter == null) {
        notice = '阅读偏好已更新，已清空旧结果，请重新查找';
      } else if (styleEpochAfter != styleEpochBefore) {
        notice = '口味风格已切换，已清空旧结果，请重新查找';
      } else if (originAfter != originBefore) {
        notice = '站点已切换，已清空旧结果，请重新查找';
      } else {
        notice = '排除标签已变更，已清空旧结果，请重新查找';
      }
      setState(() {
        _currentSiteOrigin = originAfter;
        if (!snapAfter.isEnabled || profileAfter == null) {
          _profileFingerprint = fpAfter;
          _profileExcludedKey = '';
          _profileInitialized = true;
          _candidateTags = const <String>[];
          _selectedTags = const <String>[];
        } else {
          _profileFingerprint = fpAfter;
          _profileExcludedKey = excludedAfter;
          _profileInitialized = true;
          _candidateTags = buildDiscoveryCandidateTags(profileAfter);
          _selectedTags = initialSelectedDiscoveryTags(
            profileAfter,
            _candidateTags,
          );
        }
        final hadWideWork = _wideHasWork();
        _invalidateSession(
          notice: snapAfter.isEnabled ? notice : null,
          wideNotice: snapAfter.isEnabled && hadWideWork ? notice : null,
        );
        if (!snapAfter.isEnabled || profileAfter == null) {
          _wideResetNotice = null;
        }
      });
      return;
    }
    if (fpAfter != fpBefore) {
      // Safe non-exclusion profile update while in flight: keep prior manual
      // results and apply this batch with the freshest profile. Preserve the
      // wide list on non-exclusion updates instead of wiping it.
      final hardBefore = _hardExcludedIds(snapAfter);
      _sessionSelectedIds.removeAll(hardBefore);
      _markWideProfileStale(_effectiveExcludedIds(snapAfter));
      _applySafeProfileRefresh(
        profileAfter,
        nextFp: fpAfter,
        nextExcludedKey: excludedAfter,
      );
    }

    final hardExcludedIds = _hardExcludedIds(snapAfter);
    _sessionSelectedIds.removeAll(hardExcludedIds);
    final excludedIds = _effectiveExcludedIds(snapAfter);
    final savedForRecall = <int>{
      ...excludedIds,
      for (final id in savedListIdsNow)
        if (!_sessionSelectedIds.contains(id) || hardExcludedIds.contains(id))
          id,
    };
    final baseSession = _session.withoutExcludedIds(excludedIds);
    if (_discoverExclusions.hasExclusions) {
      final candidateComics = <ComicSimple>[
        for (final outcome in outcomes)
          if (outcome.result != null) ...outcome.result!.comics,
      ];
      if (candidateComics.isNotEmpty) {
        await _warmDiscoverTagCache(
          originAfter,
          candidateComics.map((comic) => comic.id),
        );
        if (!mounted || epoch != _requestEpoch) {
          return;
        }
        if (_discoverExclusions.needsCompletionMetadata) {
          await _discoverBridge.hydrateCompletionForComics(
            origin: originAfter,
            comics: candidateComics,
            exclusions: _discoverExclusions,
            tagCache: _tagCache,
          );
          if (!mounted || epoch != _requestEpoch) {
            return;
          }
        }
      }
    }
    final nextSession = applyDiscoveryBatchOutcomes(
      current: baseSession,
      profile: profileAfter,
      excludedIds: savedForRecall,
      requestedTags: requestedTags,
      outcomes: outcomes,
      isFreshSearch: isFreshSearch,
      priorSeenIds: Set<int>.of(_discoveryState.seenIds),
      explicitlySelectedIds: Set<int>.of(_sessionSelectedIds),
      hardExcludedIds: hardExcludedIds,
      discoverExclusions: _discoverExclusions,
      discoverMetadataLookup: _lookupDiscoverMetadata,
    );
    final previousPickIds = <int>{
      for (final pick in baseSession.picks) pick.comic.id,
    };
    final newlyAddedPicks = nextSession.picks
        .where((pick) => !previousPickIds.contains(pick.comic.id))
        .toList(growable: false);
    _recordStatsExposure(newlyAddedPicks, generation: statsGeneration);
    _persistSeenIds(newlyAddedPicks.map((pick) => pick.comic.id));

    RecommendGovernorCircuitOpenException? circuitOpenError;
    for (final outcome in outcomes) {
      if (outcome.error is RecommendGovernorCircuitOpenException) {
        circuitOpenError =
            outcome.error as RecommendGovernorCircuitOpenException;
        break;
      }
    }
    final circuitPauseNotice = circuitOpenError != null
        ? _formatCircuitOpenNotice(circuitOpenError)
        : null;

    setState(() {
      _loadingBatch = false;
      _loadingFreshBatch = false;
      _inFlightTags = const <String>[];
      if (isFreshSearch) {
        _manualListGen++;
      }
      if (circuitPauseNotice != null) {
        _resetNotice = circuitPauseNotice;
      }
      _session = nextSession;
    });
  }

  void _setWideMode(bool wide) {
    _userToggledModeInSession = true;
    _persistedWideMode = wide;
    unawaited(_modePreferenceStore.save(wide));
    if (_wideMode == wide) {
      return;
    }
    if (!wide && (_wideLoading || _wideEnriching)) {
      // Switching away cancels the in-flight wide load/enrichment; preserve
      // already-confirmed detail exclusions for manual mode until exclusion
      // rules themselves change.
      _resetWideSession(clearNotice: true, clearDetailExcluded: false);
    }
    setState(() {
      _wideMode = wide;
    });
  }

  WideDiscoverySession _wideSessionFor(
    TagPreferenceProfile profile,
    RecommendViewSnapshot snap,
  ) {
    final origin = _currentSiteOrigin;
    final styleId = widget.controller.activeStyleId;
    final styleEpoch = widget.controller.styleEpoch;
    final fingerprint = buildDiscoveryProfileFingerprint(snap);
    final excludedKey = _excludedTagsKeyOf(profile);
    final key = _wideContextKey(
      origin: origin,
      styleId: styleId,
      styleEpoch: styleEpoch,
      fingerprint: fingerprint,
    );
    final existing = _wideSession;
    if (existing != null &&
        (_wideSessionKey == key ||
            (_wideProfileStale && _wideSessionExcludedKey == excludedKey))) {
      return existing;
    }
    final hadWork =
        existing != null &&
        (_wideLoading ||
            _wideAttempted ||
            existing.picks.isNotEmpty ||
            existing.failedCount > 0);
    _wideEpoch++;
    _wideListGen++;
    _wideLoading = false;
    _wideAttempted = false;
    _wideTagsExpanded = false;
    _wideProfileStale = false;
    _wideEnriching = false;
    _wideEnrichIsAuto = false;
    _wideEnrichFromDeepScan = false;
    _wideEnrichAnalyzeAll = false;
    _wideEnrichHasProgress = false;
    _wideEnrichTargetCount = 0;
    _wideEnrichRetryCountdownSeconds = 0;
    _wideEnrichRetryAttempt = 0;
    _wideEnrichMaxRetryAttempts = 0;
    _wideEnrichStage = '';
    _wideEnrichResult = null;
    _wideDisplayedEnrichResult = null;
    _wideHasDeferredRerank = false;
    _wideUnenrichedAppendedCount = 0;
    _sessionController
        .existingStateForScope(_lastAccountScope)
        ?.resetWide(clearNotice: true);
    final session = WideDiscoverySession(
      profile: profile,
      seed: 0,
      watchedArtists: _activeWatchedArtists(snap),
      discoverExclusions: _discoverExclusions,
      discoverMetadataLookup: _lookupDiscoverMetadata,
      sessionConfig: _wideSessionConfig,
    );
    _wideSession = session;
    _wideSessionKey = key;
    _wideSessionExcludedKey = excludedKey;
    if (hadWork) {
      _wideResetNotice ??= '上下文已变化，已清空综合发现结果，请重新查找';
    }
    return session;
  }

  _WideOperationContext? _captureWideOperationContext() {
    if (_wideLoading || _wideEnriching) {
      return null;
    }
    final controller = widget.controller;
    final snapBefore = controller.snapshot;
    final profile = snapBefore.ranking?.profile;
    if (!snapBefore.isEnabled || profile == null) {
      return null;
    }
    final originBefore = _safeReadSiteOrigin();
    final styleBefore = controller.activeStyleId;
    final styleEpochBefore = controller.styleEpoch;
    final fpBefore = buildDiscoveryProfileFingerprint(snapBefore);
    _currentSiteOrigin = originBefore;
    final session = _wideSessionFor(profile, snapBefore);
    return _WideOperationContext(
      controller: controller,
      snapBefore: snapBefore,
      profile: profile,
      originBefore: originBefore,
      styleBefore: styleBefore,
      styleEpochBefore: styleEpochBefore,
      fpBefore: fpBefore,
      session: session,
      isCurrentFor: (bool Function() epochMatches) {
        if (!mounted ||
            !epochMatches() ||
            !_wideMode ||
            !identical(widget.controller, controller) ||
            !identical(_wideSession, session)) {
          return false;
        }
        if (!controller.isEnabled) {
          return false;
        }
        final snapNow = controller.snapshot;
        if (snapNow.ranking?.profile == null) {
          return false;
        }
        if (_safeReadSiteOrigin() != originBefore) {
          return false;
        }
        if (controller.activeStyleId != styleBefore ||
            controller.styleEpoch != styleEpochBefore) {
          return false;
        }
        if (buildDiscoveryProfileFingerprint(snapNow) != fpBefore) {
          return false;
        }
        return true;
      },
    );
  }

  _WideLoadInputs _prepareWideLoadInputs(
    RecommendViewSnapshot snapBefore,
    WideDiscoverySession session,
  ) {
    final statsGeneration = _recommendStats.generation;
    final previousPickIds = <int>{
      for (final pick in session.picks) pick.comic.id,
    };
    final epoch = ++_wideEpoch;
    final hardExcludedIds = _hardExcludedIds(snapBefore);
    _sessionSelectedIds.removeAll(hardExcludedIds);
    final excludedIds = _effectiveExcludedIds(snapBefore);
    final priorSeenIds = Set<int>.of(_discoveryState.seenIds);
    final explicitlySelectedIds = Set<int>.of(_sessionSelectedIds);
    return _WideLoadInputs(
      statsGeneration: statsGeneration,
      previousPickIds: previousPickIds,
      epoch: epoch,
      hardExcludedIds: hardExcludedIds,
      excludedIds: excludedIds,
      priorSeenIds: priorSeenIds,
      explicitlySelectedIds: explicitlySelectedIds,
    );
  }

  void _resetStaleWideOperation({
    required bool clearScanning,
    required bool resetSessionIfWideMode,
  }) {
    setState(() {
      if (resetSessionIfWideMode && _wideMode) {
        _resetWideSession(clearNotice: true);
        _wideResetNotice = '上下文已变化，已清空综合发现结果，请重新查找';
      } else {
        _wideLoading = false;
        if (clearScanning) {
          _wideScanning = false;
        }
      }
    });
  }

  Future<void> _loadWide({required bool retryOnly}) async {
    final ctx = _captureWideOperationContext();
    if (ctx == null) {
      return;
    }
    final session = ctx.session;
    if (session.tags.isEmpty) {
      return;
    }
    if (retryOnly) {
      if (session.failedCount == 0 || !session.hasMore) {
        return;
      }
    } else if (_wideAttempted && !session.hasMore) {
      return;
    }
    final inputs = _prepareWideLoadInputs(ctx.snapBefore, session);
    final epoch = inputs.epoch;
    setState(() {
      _wideLoading = true;
      _wideResetNotice = null;
    });

    bool isCurrent() => ctx.isCurrent(() => epoch == _wideEpoch);

    final loader =
        widget._tagPageLoaderForTest ?? _defaultDiscoveryTagPageLoader;
    final isProductionTagLoader = widget._tagPageLoaderForTest == null;
    final savedListIdsNow = await _loadBatchPreflight();
    if (!mounted || epoch != _wideEpoch) {
      return;
    }
    if (!isCurrent()) {
      _resetStaleWideOperation(
        clearScanning: false,
        resetSessionIfWideMode: false,
      );
      return;
    }
    final governor =
        widget._requestGovernorForTest ??
        (isProductionTagLoader ? recommendRequestGovernor : null);
    final tapBudget =
        (isProductionTagLoader || widget._requestGovernorForTest != null)
        ? RecommendTapBudget(limit: defaultAutoWideTapRequestBudget)
        : null;
    final effectiveLoader = _wrapLoaderWithDiscoverTagWarming(
      loader,
      ctx.originBefore,
    );
    try {
      await session.load(
        effectiveLoader,
        excludedIds: inputs.excludedIds,
        isCurrent: isCurrent,
        retryOnly: retryOnly,
        ensureOlderStratum: isProductionTagLoader && !retryOnly,
        olderStratumDelay: isProductionTagLoader
            ? defaultWideQualityScanRequestDelay
            : Duration.zero,
        governor: governor,
        siteOrigin: ctx.originBefore,
        tapBudget: tapBudget,
        priorSeenIds: inputs.priorSeenIds,
        explicitlySelectedIds: inputs.explicitlySelectedIds,
        hardExcludedIds: inputs.hardExcludedIds,
        savedListIds: savedListIdsNow,
      );
    } catch (_) {
      // Loader/session failures stay in the local session state; retry stays
      // explicit and no automatic request is issued.
    }
    if (!mounted || epoch != _wideEpoch) {
      return;
    }
    if (!isCurrent()) {
      _resetStaleWideOperation(
        clearScanning: false,
        resetSessionIfWideMode: true,
      );
      return;
    }
    final newlyAddedPicks = session.picks
        .where((pick) => !inputs.previousPickIds.contains(pick.comic.id))
        .toList(growable: false);
    _recordStatsExposure(newlyAddedPicks, generation: inputs.statsGeneration);
    _persistSeenIds(newlyAddedPicks.map((pick) => pick.comic.id));
    if (newlyAddedPicks.isNotEmpty) {
      _sessionController.recordWideUnenrichedAppended(
        _lastAccountScope,
        newlyAddedPicks.length,
      );
    }
    final circuitOpenError = session.lastCircuitOpenError;
    final circuitPauseNotice = circuitOpenError != null
        ? _formatCircuitOpenNotice(circuitOpenError)
        : null;
    setState(() {
      _wideLoading = false;
      _wideScanning = false;
      _wideAttempted = true;
      _wideResetNotice = circuitPauseNotice;
      _wideUnenrichedAppendedCount =
          _sessionController
              .existingStateForScope(_lastAccountScope)
              ?.wideUnenrichedAppendedCount ??
          0;
    });
    final autoEnrichEnabled =
        widget._autoFirstStageEnrichForTest ??
        (widget._tagPageLoaderForTest == null);
    final autoEnrichBudget = tapBudget != null
        ? math.min(defaultAutoFirstStageEnrichBudget, tapBudget.remaining)
        : defaultAutoFirstStageEnrichBudget;
    final shouldAutoEnrich =
        !retryOnly &&
        newlyAddedPicks.isNotEmpty &&
        autoEnrichEnabled &&
        autoEnrichBudget > 0 &&
        !_isEnrichCircuitOpen();
    if (shouldAutoEnrich) {
      unawaited(
        _runWideDetailEnrichment(
          budget: autoEnrichBudget,
          maxBudget: maxAutoFirstStageEnrichBudget,
          automatic: true,
          tapBudget: tapBudget,
        ),
      );
    }
  }

  List<DiscoveryPick> _currentWidePicks(
    WideDiscoverySession session,
    RecommendViewSnapshot snap,
  ) {
    final latestEnriched = _wideEnrichResult;
    final displayed = _wideDisplayedEnrichResult ?? latestEnriched;
    if (displayed == null) {
      if (_detailExcludedIds.isEmpty && !_discoverExclusions.hasExclusions) {
        return session.picks;
      }
      return session.picks
          .where(
            (p) =>
                !_detailExcludedIds.contains(p.comic.id) &&
                !_isExcludedByDiscover(p),
          )
          .toList(growable: false);
    }
    final excluded = _effectiveExcludedIds(snap);
    final immediateExcluded = latestEnriched?.excludedIds ?? const <int>{};
    final result = <DiscoveryPick>[];
    final included = <int>{};
    for (final pick in displayed.picks) {
      final id = pick.comic.id;
      if (included.contains(id) ||
          excluded.contains(id) ||
          _detailExcludedIds.contains(id) ||
          displayed.excludedIds.contains(id) ||
          immediateExcluded.contains(id) ||
          displayed.filteredLowScoreIds.contains(id)) {
        continue;
      }
      final resolvedTags =
          latestEnriched?.resolvedTagsById[id] ??
          displayed.resolvedTagsById[id];
      if (!_isExcludedByDiscover(pick, resolvedTags: resolvedTags) &&
          included.add(id)) {
        result.add(pick);
      }
    }
    for (final pick in session.picks) {
      final id = pick.comic.id;
      if (included.contains(id) ||
          excluded.contains(id) ||
          _detailExcludedIds.contains(id) ||
          displayed.excludedIds.contains(id) ||
          immediateExcluded.contains(id) ||
          displayed.filteredLowScoreIds.contains(id)) {
        continue;
      }
      final resolvedTags =
          latestEnriched?.resolvedTagsById[id] ??
          displayed.resolvedTagsById[id];
      if (!_isExcludedByDiscover(pick, resolvedTags: resolvedTags) &&
          included.add(id)) {
        result.add(pick);
      }
    }
    return result;
  }

  void _cancelWideEnrich() {
    if (!_wideEnriching) {
      return;
    }
    _sessionController.cancelWideEnrichment(
      _lastAccountScope,
      notice: '已停止深度查找，已保留现有结果',
    );
    if (!mounted) {
      return;
    }
    setState(() {
      _restoreFromSessionState(includeEnrichOnly: true);
    });
  }

  bool _isEnrichCircuitOpen() {
    final isFakeLoader = widget._comicTagLoaderForTest != null;
    final governor =
        widget._requestGovernorForTest ??
        (isFakeLoader ? null : recommendRequestGovernor);
    if (governor != null && _currentSiteOrigin.isNotEmpty) {
      return governor.isCircuitOpen(_currentSiteOrigin);
    }
    if (governor != null) {
      return false;
    }
    final prevEnrich = _wideEnrichResult;
    return prevEnrich != null &&
        (prevEnrich.rateLimited ||
            prevEnrich.stopReason == DetailEnrichStopReason.rateLimited ||
            prevEnrich.stopReason == DetailEnrichStopReason.siteBlocked ||
            prevEnrich.stopReason == DetailEnrichStopReason.transientFailure);
  }

  Future<void> _runWideDetailEnrichment({
    int? budget,
    int? maxBudget,
    bool automatic = false,
    bool fromDeepScan = false,
    bool enrichAllCandidates = false,
    bool retryOnRateLimit = false,
    RecommendTapBudget? tapBudget,
  }) async {
    final ctx = _captureWideOperationContext();
    if (ctx == null) {
      return;
    }
    final snapBefore = ctx.snapBefore;
    final profile = ctx.profile;
    final originBefore = ctx.originBefore;
    final session = ctx.session;
    final coarsePicks = _currentWidePicks(session, snapBefore);
    if (coarsePicks.isEmpty) {
      return;
    }

    final manualTargetedBudget =
        budget ??
        widget._manualEnrichBudgetForTest ??
        defaultManualTargetedRerankTapBudget;
    final effectiveTapBudget =
        tapBudget ??
        (enrichAllCandidates
            ? RecommendTapBudget.manual(limit: defaultManualFullRerankTapBudget)
            : (!automatic
                  ? RecommendTapBudget.manual(limit: manualTargetedBudget)
                  : null));
    final effectiveBudget = enrichAllCandidates
        ? math.min(
            coarsePicks.length,
            effectiveTapBudget?.remaining ?? defaultManualFullRerankTapBudget,
          )
        : (automatic
              ? (budget ?? defaultAutoFirstStageEnrichBudget)
              : math.min(
                  manualTargetedBudget,
                  effectiveTapBudget?.remaining ?? manualTargetedBudget,
                ));
    final effectiveMaxBudget = enrichAllCandidates
        ? (effectiveTapBudget?.limit ?? maxManualFullRerankTapBudget)
        : (maxBudget ??
              (automatic
                  ? maxAutoFirstStageEnrichBudget
                  : (effectiveTapBudget?.limit ??
                        defaultManualTargetedRerankTapBudget)));

    final scopeKey = _lastAccountScope;
    final expectedStyleId = ctx.styleBefore;
    final expectedStyleEpoch = ctx.styleEpochBefore;
    final expectedWideSession = session;
    final isFakeLoader = widget._comicTagLoaderForTest != null;
    final tagLoader =
        widget._comicTagLoaderForTest ?? _defaultComicDetailTagLoader;
    final metadataLoader = isFakeLoader
        ? null
        : _defaultComicDetailMetadataLoader;
    final delay =
        widget._detailEnrichDelayForTest ??
        (isFakeLoader ? Duration.zero : defaultDetailEnrichDelay);

    final coarseIds = <int>{
      for (final pick in coarsePicks)
        if (pick.comic.id > 0) pick.comic.id,
    };
    final priorPicks =
        (_wideDisplayedEnrichResult?.picks ?? const <DiscoveryPick>[])
            .where((pick) => !coarseIds.contains(pick.comic.id))
            .toList(growable: false);
    final watchedArtists = _activeWatchedArtists(snapBefore);
    final governor =
        widget._requestGovernorForTest ??
        (isFakeLoader ? null : recommendRequestGovernor);

    _saveToSessionState(scopeOverride: scopeKey);

    bool isContextStillValid() {
      if (_safeAccountScopeKey() != scopeKey) {
        return false;
      }
      if (!widget.controller.isEnabled) {
        return false;
      }
      if (widget.controller.activeStyleId != expectedStyleId ||
          widget.controller.styleEpoch != expectedStyleEpoch) {
        return false;
      }
      final stored = _sessionController.existingStateForScope(scopeKey);
      if (stored != null &&
          !identical(stored.wideSession, expectedWideSession)) {
        return false;
      }
      if (_safeReadSiteOrigin() != originBefore) {
        return false;
      }
      return true;
    }

    await _sessionController.runWideDetailEnrichment(
      scopeKey: scopeKey,
      profile: profile,
      coarsePicks: coarsePicks,
      siteOrigin: originBefore,
      tagLoader: tagLoader,
      metadataLoader: metadataLoader,
      cache: _tagCache,
      isContextStillValid: isContextStillValid,
      isScrolledAway: () => mounted && _wideIsScrolledAway,
      effectiveBudget: effectiveBudget,
      effectiveMaxBudget: effectiveMaxBudget,
      enrichAllCandidates: enrichAllCandidates,
      retryOnRateLimit: retryOnRateLimit,
      requestDelay: delay,
      allowShortDelayForTest: isFakeLoader,
      governor: governor,
      tapBudget: effectiveTapBudget,
      tagMaxPages: session.observedTagMaxPages,
      priorSeenIds: session.priorSeenIds,
      priorPicks: priorPicks,
      watchedArtists: watchedArtists,
      discoverExclusions: _discoverExclusions,
      discoverMetadataLookup: _lookupDiscoverMetadata,
      sessionConfig: _wideSessionConfig,
      automatic: automatic,
      fromDeepScan: fromDeepScan,
    );
  }

  void _applyWideSessionConfig(WideDiscoverySessionConfig nextConfig) {
    if (_wideSessionConfig == nextConfig) {
      return;
    }
    setState(() {
      _wideSessionConfig = nextConfig;
      _wideEnriching = false;
      _wideHasDeferredRerank = false;
      final session = _wideSession;
      if (session != null) {
        final enriched = _wideEnrichResult;
        session.applySessionConfig(
          nextConfig,
          resolvedPageCountById:
              enriched?.resolvedPageCountById ?? const <int, int>{},
          resolvedFavoriteCountById:
              enriched?.resolvedFavoriteCountById ?? const <int, int>{},
        );
        if (enriched != null) {
          final snap = widget.controller.snapshot;
          final profile = snap.ranking?.profile;
          final watchedArtists = _activeWatchedArtists(snap);
          final rerankedEnrich = profile != null
              ? rerankWideDetailEnrichmentLocally(
                  previousResult: enriched,
                  profile: profile,
                  coarsePicks: session.picks,
                  sessionConfig: nextConfig,
                  tagMaxPages: session.observedTagMaxPages,
                  priorSeenIds: session.priorSeenIds,
                  watchedArtists: watchedArtists,
                  discoverExclusions: _discoverExclusions,
                  discoverMetadataLookup: _lookupDiscoverMetadata,
                )
              : enriched.copyWith(
                  picks: List<DiscoveryPick>.unmodifiable(session.picks),
                );
          _wideEnrichResult = rerankedEnrich;
          final displayed = _wideDisplayedEnrichResult;
          if (displayed != null) {
            _wideDisplayedEnrichResult = identical(displayed, enriched)
                ? rerankedEnrich
                : (profile != null
                      ? rerankWideDetailEnrichmentLocally(
                          previousResult: displayed,
                          profile: profile,
                          coarsePicks: session.picks,
                          sessionConfig: nextConfig,
                          tagMaxPages: session.observedTagMaxPages,
                          priorSeenIds: session.priorSeenIds,
                          watchedArtists: watchedArtists,
                          discoverExclusions: _discoverExclusions,
                          discoverMetadataLookup: _lookupDiscoverMetadata,
                        )
                      : displayed.copyWith(
                          picks: List<DiscoveryPick>.unmodifiable(
                            session.picks,
                          ),
                        ));
          }
        } else if (_wideDisplayedEnrichResult != null) {
          _wideDisplayedEnrichResult = _wideDisplayedEnrichResult!.copyWith(
            picks: List<DiscoveryPick>.unmodifiable(session.picks),
          );
        }
      }
      final stored = _sessionController.existingStateForScope(
        _lastAccountScope,
      );
      if (stored != null) {
        stored.wideEnrichEpoch++;
        stored.wideEnriching = false;
        stored.wideEnrichRetryCountdownSeconds = 0;
        stored.wideSessionConfig = nextConfig;
        stored.widePendingRerankResult = null;
        stored.wideHasDeferredRerank = false;
        if (_wideEnrichResult != null) {
          stored.wideEnrichResult = _wideEnrichResult;
        }
        if (_wideDisplayedEnrichResult != null) {
          stored.wideDisplayedEnrichResult = _wideDisplayedEnrichResult;
        }
      }
    });
  }

  void _cancelWideScan() {
    if (!_wideScanning && !_wideLoading) {
      return;
    }
    _wideEpoch++;
    setState(() {
      _wideLoading = false;
      _wideScanning = false;
      _wideAttempted = true;
      _wideResetNotice = '已停止深度查找，已获取的结果已保留';
    });
  }

  Future<void> _runWideQualityScan() async {
    final ctx = _captureWideOperationContext();
    if (ctx == null) {
      return;
    }
    final session = ctx.session;
    if (session.tags.isEmpty || !session.hasMore) {
      return;
    }
    final inputs = _prepareWideLoadInputs(ctx.snapBefore, session);
    var previousPickIds = inputs.previousPickIds;
    final epoch = inputs.epoch;
    setState(() {
      _wideLoading = true;
      _wideScanning = true;
      _wideScanProgress = null;
      _wideResetNotice = null;
    });

    bool isCurrent() => ctx.isCurrent(() => epoch == _wideEpoch);

    final isProductionTagLoader = widget._tagPageLoaderForTest == null;
    final loader =
        widget._tagPageLoaderForTest ?? _defaultDiscoveryTagPageLoader;
    final delay = isProductionTagLoader
        ? defaultWideQualityScanRequestDelay
        : Duration.zero;
    final governor =
        widget._requestGovernorForTest ??
        (isProductionTagLoader ? recommendRequestGovernor : null);
    final tapBudget =
        (isProductionTagLoader || widget._requestGovernorForTest != null)
        ? RecommendTapBudget(limit: defaultAutoWideTapRequestBudget)
        : null;
    final autoEnrichEnabled =
        widget._autoFirstStageEnrichForTest ??
        (widget._tagPageLoaderForTest == null);
    // Reserve a dedicated Stage-2 enrichment quota inside the Deep Scan tap
    // budget so a full Stage-1 scan leaves tokens for automatic detail
    // enrichment instead of exhausting the shared budget at 0.
    const reservedStage2Quota = 4;
    final stage1MaxRequests = tapBudget != null
        ? math.min(
            defaultWideQualityScanRequestBudget,
            math.max(
              1,
              tapBudget.limit - (autoEnrichEnabled ? reservedStage2Quota : 0),
            ),
          )
        : defaultWideQualityScanRequestBudget;
    final savedListIdsNow = await _loadBatchPreflight();
    if (!mounted || epoch != _wideEpoch) {
      return;
    }
    if (!isCurrent()) {
      _resetStaleWideOperation(
        clearScanning: true,
        resetSessionIfWideMode: false,
      );
      return;
    }
    WideDiscoveryScanProgress? finalProgress;
    String? scanFailureNotice;
    final effectiveLoader = _wrapLoaderWithDiscoverTagWarming(
      loader,
      ctx.originBefore,
    );
    try {
      finalProgress = await session.runBudgetedScan(
        effectiveLoader,
        excludedIds: inputs.excludedIds,
        isCurrent: isCurrent,
        maxRequests: stage1MaxRequests,
        requestDelay: delay,
        governor: governor,
        tapBudget: tapBudget,
        siteOrigin: ctx.originBefore,
        priorSeenIds: inputs.priorSeenIds,
        explicitlySelectedIds: inputs.explicitlySelectedIds,
        hardExcludedIds: inputs.hardExcludedIds,
        savedListIds: savedListIdsNow,
        onProgress: (progress) {
          if (!mounted || epoch != _wideEpoch || !isCurrent()) {
            return;
          }
          final newlyAdded = session.picks
              .where((pick) => !previousPickIds.contains(pick.comic.id))
              .toList(growable: false);
          _recordStatsExposure(newlyAdded, generation: inputs.statsGeneration);
          _persistSeenIds(newlyAdded.map((pick) => pick.comic.id));
          previousPickIds = <int>{
            for (final pick in session.picks) pick.comic.id,
          };
          if (newlyAdded.isNotEmpty) {
            _sessionController.recordWideUnenrichedAppended(
              _lastAccountScope,
              newlyAdded.length,
            );
          }
          setState(() {
            _wideScanProgress = progress;
            _wideAttempted = true;
            _wideUnenrichedAppendedCount =
                _sessionController
                    .existingStateForScope(_lastAccountScope)
                    ?.wideUnenrichedAppendedCount ??
                0;
          });
        },
      );
    } catch (_) {
      scanFailureNotice = '深度查找异常中止，已保留已获取结果';
    }
    if (!mounted || epoch != _wideEpoch) {
      return;
    }
    if (!isCurrent()) {
      _resetStaleWideOperation(
        clearScanning: true,
        resetSessionIfWideMode: true,
      );
      return;
    }
    final newlyAdded = session.picks
        .where((pick) => !previousPickIds.contains(pick.comic.id))
        .toList(growable: false);
    _recordStatsExposure(newlyAdded, generation: inputs.statsGeneration);
    _persistSeenIds(newlyAdded.map((pick) => pick.comic.id));
    final notice = scanFailureNotice ?? _formatScanStopNotice(finalProgress);
    if (newlyAdded.isNotEmpty) {
      _sessionController.recordWideUnenrichedAppended(
        _lastAccountScope,
        newlyAdded.length,
      );
    }
    setState(() {
      _wideLoading = false;
      _wideScanning = false;
      _wideAttempted = true;
      _wideScanProgress = finalProgress ?? _wideScanProgress;
      _wideResetNotice = notice;
      _wideUnenrichedAppendedCount =
          _sessionController
              .existingStateForScope(_lastAccountScope)
              ?.wideUnenrichedAppendedCount ??
          0;
    });
    final scanAborted =
        scanFailureNotice != null ||
        finalProgress == null ||
        finalProgress.cancelled ||
        finalProgress.rateLimited ||
        finalProgress.stopReason == WideDiscoveryScanStopReason.rateLimited ||
        finalProgress.stopReason == WideDiscoveryScanStopReason.siteBlocked ||
        finalProgress.stopReason ==
            WideDiscoveryScanStopReason.transientFailure ||
        finalProgress.stopReason == WideDiscoveryScanStopReason.allFailed ||
        finalProgress.stopReason == WideDiscoveryScanStopReason.cancelled;
    final hasWorkToEnrich =
        newlyAdded.isNotEmpty ||
        (_wideEnrichResult == null && session.picks.isNotEmpty) ||
        _wideUnenrichedAppendedCount > 0;
    final autoEnrichBudget = tapBudget != null
        ? math.min(defaultAutoFirstStageEnrichBudget, tapBudget.remaining)
        : defaultAutoFirstStageEnrichBudget;
    if (!scanAborted &&
        hasWorkToEnrich &&
        autoEnrichEnabled &&
        autoEnrichBudget > 0 &&
        !_isEnrichCircuitOpen()) {
      unawaited(
        _runWideDetailEnrichment(
          budget: autoEnrichBudget,
          maxBudget: maxAutoFirstStageEnrichBudget,
          automatic: true,
          fromDeepScan: true,
          tapBudget: tapBudget,
        ),
      );
    }
  }

  String _formatCircuitOpenNotice(RecommendGovernorCircuitOpenException error) {
    final retryAfter = error.retryAfter;
    final waitHint = retryAfter != null && retryAfter.inSeconds > 0
        ? '（约 ${retryAfter.inSeconds} 秒后可重试）'
        : '';
    if (error.isSiteBlocked) {
      return '官网触发验证或暂时限制访问，已暂停请求$waitHint，请稍后重试';
    }
    if (error.isTransientFailure) {
      return '当前分流响应异常，已暂停请求$waitHint，请稍后重试';
    }
    return '官网限流冷却中，已暂停请求$waitHint，请稍后重试';
  }

  String? _formatScanStopNotice(WideDiscoveryScanProgress? progress) {
    if (progress == null) {
      return null;
    }
    if (progress.rateLimited) {
      return progress.lastErrorMessage ?? '触发上游限流，已暂停深度查找并保留已获取结果';
    }
    if (progress.stopReason == WideDiscoveryScanStopReason.siteBlocked) {
      return progress.lastErrorMessage ?? '触发站点安全限制，已停止深度查找并保留已获取结果';
    }
    if (progress.stopReason == WideDiscoveryScanStopReason.transientFailure) {
      return progress.lastErrorMessage ?? '当前分流连续异常，已暂停深度查找并保留已获取结果';
    }
    if (progress.stopReason == WideDiscoveryScanStopReason.allFailed) {
      return progress.lastErrorMessage ?? '本次深度查找请求全部失败，已保留已获取结果';
    }
    if (progress.lastErrorMessage != null && progress.failedCount > 0) {
      return '${progress.lastErrorMessage}（部分页面失败 ${progress.failedCount} 次）';
    }
    return null;
  }

  void _recordStatsExposure(
    Iterable<DiscoveryPick> picks, {
    required int generation,
  }) {
    final excludedIds = collectKnownExcludedWorkIds(widget.controller.snapshot);
    _recommendStats.observeSuggestions(
      picks.map((pick) => pick.comic.id),
      generation: generation,
      isAccepted: (workId) => !excludedIds.contains(workId),
    );
  }

  String _formatStatsRatio(double? ratio) {
    if (ratio == null) return '—';
    return '${(ratio * 100).toStringAsFixed(1)}%';
  }

  Widget _buildStatsMenu(BuildContext context) {
    final enabled = _recommendStats.snapshot.enabled;
    return PopupMenuButton<_RecommendStatsMenuAction>(
      key: discoveryStatsMenuKey,
      tooltip: '推荐质量统计',
      icon: const Icon(Icons.insights_outlined),
      onSelected: (action) => unawaited(_handleStatsAction(action)),
      itemBuilder: (context) => [
        if (!enabled)
          const PopupMenuItem(
            key: discoveryStatsEnabledKey,
            value: _RecommendStatsMenuAction.enable,
            child: Text('启用推荐质量统计'),
          )
        else ...[
          const PopupMenuItem(
            value: _RecommendStatsMenuAction.view,
            child: Text('查看推荐质量统计'),
          ),
          const PopupMenuItem(
            value: _RecommendStatsMenuAction.reset,
            child: Text('清除统计数据'),
          ),
          const PopupMenuItem(
            value: _RecommendStatsMenuAction.disable,
            child: Text('关闭并清除统计'),
          ),
        ],
      ],
    );
  }

  Future<void> _handleStatsAction(_RecommendStatsMenuAction action) async {
    switch (action) {
      case _RecommendStatsMenuAction.enable:
        await _confirmEnableStats();
      case _RecommendStatsMenuAction.view:
        await _showStatsDialog();
      case _RecommendStatsMenuAction.reset:
        await _confirmResetStats();
      case _RecommendStatsMenuAction.disable:
        await _confirmDisableStats();
    }
  }

  Future<void> _confirmEnableStats() async {
    final enabled = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('启用推荐质量统计？'),
        content: const Text(
          '仅统计本次站点、账号会话和口味风格中主动生成的去重推荐数量、打开次数，以及由详情页/阅读器明确确认的收藏和读完次数。默认关闭；不保存作品 ID、标题、标签、阅读历史或每日记录，重启后清空。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('启用'),
          ),
        ],
      ),
    );
    if (!mounted || enabled != true) return;
    _syncRecommendStatsScope();
    _recommendStats.setEnabled(true);
    setState(() {});
  }

  Future<void> _showStatsDialog() async {
    final stats = _recommendStats.snapshot;
    if (!stats.enabled) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        key: discoveryStatsDialogKey,
        title: const Text('推荐质量统计'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('生成的去重推荐：${stats.exposures}'),
            Text(
              '打开推荐：${stats.openings}（${_formatStatsRatio(stats.openingRatio)}）',
            ),
            Text(
              '确认收藏：${stats.favorites}（${_formatStatsRatio(stats.favoriteRatio)}）',
            ),
            Text(
              '确认读完：${stats.completions}（${_formatStatsRatio(stats.completionRatio)}）',
            ),
            const SizedBox(height: 10),
            Text(
              stats.limitReached
                  ? '已达到本次统计的内存上限；不会继续保存作品标识。'
                  : '只计主动生成的新推荐，不计重建、滚动或未确认的操作。',
              style: Theme.of(dialogContext).textTheme.bodySmall,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.of(dialogContext).pop();
              unawaited(_confirmResetStats());
            },
            child: const Text('清除'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmResetStats() async {
    final reset = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('清除推荐质量统计？'),
        content: const Text('这只会清除当前统计窗口的内存计数，之后仍保持统计开启。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('清除'),
          ),
        ],
      ),
    );
    if (!mounted || reset != true) return;
    _recommendStats.reset();
    setState(() {});
  }

  Future<void> _confirmDisableStats() async {
    final disabled = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('关闭并清除统计？'),
        content: const Text('关闭会立即删除当前内存计数和临时归因，之后不再记录。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('关闭并清除'),
          ),
        ],
      ),
    );
    if (!mounted || disabled != true) return;
    _recommendStats.setEnabled(false);
    setState(() {});
  }

  void _openComic(ComicSimple comic) {
    if (!mounted) {
      return;
    }
    if (comic.id > 0) {
      if (!_hardExcludedIds(widget.controller.snapshot).contains(comic.id)) {
        _sessionSelectedIds.add(comic.id);
      }
      _persistSeenIds(<int>[comic.id]);
    }
    final testOpener = widget._onOpenComicForTest;
    if (testOpener != null) {
      testOpener(context, comic);
      return;
    }
    if (_openingComic) {
      return;
    }
    final currentRoute = ModalRoute.of(context);
    if (currentRoute != null && !currentRoute.isCurrent) {
      return;
    }
    _openingComic = true;
    final attribution = _recommendStats.openSuggestion(comic.id);
    unawaited(
      Navigator.of(context)
          .push(
            MaterialPageRoute<void>(
              builder: (_) => ComicInfoScreen(
                comic,
                recommendationAttribution: attribution,
              ),
            ),
          )
          .whenComplete(() {
            attribution?.close();
            _openingComic = false;
          }),
    );
  }

  void _openPreferencesScreen(BuildContext context) {
    if (widget.openedFromRecommendScreen && Navigator.canPop(context)) {
      Navigator.of(context).pop();
      return;
    }
    unawaited(
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => RecommendScreen(controller: widget.controller),
        ),
      ),
    );
  }

  void _openPreferenceInsightsScreen(BuildContext context) {
    unawaited(
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => PreferenceInsightsScreen(
            controller: widget.controller,
            discoveryStateStore: _stateStore,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final snap = widget.controller.snapshot;
    return Scaffold(
      appBar: AppBar(
        title: const Text('个性发现'),
        actions: [
          if (_hasClearableSessionWork())
            IconButton(
              key: discoveryClearAndResetButtonKey,
              tooltip: '清空重搜',
              icon: const Icon(Icons.delete_sweep_outlined),
              onPressed: () => unawaited(_confirmAndClearSession(context)),
            ),
          IconButton(
            key: discoveryAppBarOpenInsightsButtonKey,
            tooltip: '偏好分析',
            icon: const Icon(Icons.insights_outlined),
            onPressed: () => _openPreferenceInsightsScreen(context),
          ),
          IconButton(
            key: discoveryAppBarOpenPreferencesButtonKey,
            tooltip: '阅读偏好',
            icon: const Icon(Icons.tune),
            onPressed: () => _openPreferencesScreen(context),
          ),
          _buildStatsMenu(context),
        ],
      ),
      body: SafeArea(child: _buildBody(context, snap)),
    );
  }

  Widget _buildBody(BuildContext context, RecommendViewSnapshot snap) {
    if (_loadingLocalProfile && !snap.isEnabled && snap.ranking == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (!snap.isEnabled) {
      return _buildDisabledView(context);
    }
    if (_loadingLocalProfile && snap.ranking == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final profile = snap.ranking?.profile;
    if (profile == null || _candidateTags.isEmpty) {
      return _buildEmptyProfileView(context);
    }
    if (_wideMode) {
      return _buildWideBody(context, snap, profile);
    }

    final headerWidgets = <Widget>[
      _buildModeSelector(context),
      _buildControlCard(context),
      if (_resetNotice != null) _buildNoticeBanner(context, _resetNotice!),
      if (_session.hasAnyFailure) _buildFailureBanner(context),
      if (_session.hasResults) _buildResultsHeader(context),
      if (!_session.hasResults && _session.hasSearched && !_loadingBatch)
        _buildEmptyResultCard(context),
    ];

    final visibleManualPicks =
        _detailExcludedIds.isEmpty && !_discoverExclusions.hasExclusions
        ? _session.picks
        : _session.picks
              .where(
                (p) =>
                    !_detailExcludedIds.contains(p.comic.id) &&
                    !_isExcludedByDiscover(p),
              )
              .toList(growable: false);
    final showFooter = _session.hasResults || _loadingBatch;
    final totalCount =
        headerWidgets.length + visibleManualPicks.length + (showFooter ? 1 : 0);

    return ListView.builder(
      key: discoveryListKey,
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
      itemCount: totalCount,
      itemBuilder: (context, index) {
        if (index < headerWidgets.length) {
          return headerWidgets[index];
        }
        final pickIndex = index - headerWidgets.length;
        if (pickIndex < visibleManualPicks.length) {
          final pick = visibleManualPicks[pickIndex];
          return _DiscoveryPickCard(
            key: ValueKey<String>(
              'discovery_pick_card_manual_${pick.comic.id}',
            ),
            pick: pick,
            profile: profile,
            reasonExpanded: _expandedReasonIds.contains(pick.comic.id),
            onToggleReason: () {
              setState(() {
                if (!_expandedReasonIds.remove(pick.comic.id)) {
                  _expandedReasonIds.add(pick.comic.id);
                }
              });
            },
            onOpen: () => _openComic(pick.comic),
            onLongPress: () => unawaited(
              showComicQuickActionSheet(
                context,
                comic: pick.comic,
                discoveryStateStore: _stateStore,
                recommendController: widget.controller,
                tagCache: _tagCache,
              ),
            ),
            onDismiss: () => _dismissPick(pick.comic),
            onDislikeAndDismiss: () =>
                unawaited(_showDiscoveryNegativeFeedbackSheet(context, pick)),
          );
        }
        return _buildFooter(context);
      },
    );
  }

  Future<void> _enableRecommendInline() async {
    if (_enablingRecommend) {
      return;
    }
    setState(() {
      _enablingRecommend = true;
    });
    try {
      await widget.controller.setEnabled(true);
      if (!mounted) {
        return;
      }
      if (widget.controller.isEnabled) {
        unawaited(_loadSavedListIds());
        unawaited(_loadDiscoverExclusions());
      }
    } catch (error) {
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.maybeOf(
        context,
      )?.showSnackBar(SnackBar(content: Text('开启阅读偏好失败：$error')));
    } finally {
      if (mounted) {
        setState(() {
          _enablingRecommend = false;
        });
      }
    }
  }

  Widget _buildDisabledView(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurface.withValues(alpha: 0.72);
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
      children: [
        Card(
          key: discoveryDisabledCardKey,
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '本地阅读偏好已关闭',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  '开启本地阅读偏好后即可按已选标签进行个性发现。关闭状态下不会发起任何请求。',
                  style: theme.textTheme.bodySmall?.copyWith(color: muted),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      key: discoveryEnableRecommendButtonKey,
                      onPressed: _enablingRecommend
                          ? null
                          : () => unawaited(_enableRecommendInline()),
                      icon: _enablingRecommend
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.auto_awesome, size: 18),
                      label: Text(_enablingRecommend ? '正在开启…' : '立即开启阅读偏好'),
                    ),
                    OutlinedButton.icon(
                      key: discoveryOpenRecommendButtonKey,
                      onPressed: () {
                        unawaited(
                          Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) => RecommendScreen(
                                controller: widget.controller,
                              ),
                            ),
                          ),
                        );
                      },
                      icon: const Icon(Icons.tune, size: 18),
                      label: const Text('前往阅读偏好'),
                    ),
                    if (Navigator.canPop(context))
                      OutlinedButton(
                        onPressed: () =>
                            unawaited(Navigator.of(context).maybePop()),
                        child: const Text('返回'),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildEmptyProfileView(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurface.withValues(alpha: 0.72);
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
      children: [
        Card(
          key: discoveryEmptyProfileCardKey,
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '暂无可用于发现的偏好标签',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  '当前没有正向偏好标签。可先在阅读偏好中标记喜欢、导入标签或分析收藏夹后再试。',
                  style: theme.textTheme.bodySmall?.copyWith(color: muted),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      key: discoveryEmptyOpenPreferencesButtonKey,
                      onPressed: () => _openPreferencesScreen(context),
                      icon: const Icon(Icons.playlist_add_check, size: 18),
                      label: const Text('去导入或分析收藏夹'),
                    ),
                    OutlinedButton.icon(
                      key: discoveryEmptyViewInsightsButtonKey,
                      onPressed: () {
                        Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => PreferenceInsightsScreen(
                              controller: widget.controller,
                            ),
                          ),
                        );
                      },
                      icon: const Icon(Icons.insights_outlined, size: 18),
                      label: const Text('查看阅读偏好'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildModeSelector(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Wrap(
        spacing: 8,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          ChoiceChip(
            key: discoveryModeManualChipKey,
            label: const Text('手动发现'),
            selected: !_wideMode,
            visualDensity: VisualDensity.compact,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            onSelected: (_) => _setWideMode(false),
          ),
          ChoiceChip(
            key: discoveryModeWideChipKey,
            label: const Text('综合发现'),
            selected: _wideMode,
            visualDensity: VisualDensity.compact,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            onSelected: (_) => _setWideMode(true),
          ),
          Text(
            _wideMode ? '多标签分批探索' : '手动选择最多 3 个标签',
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurface.withValues(alpha: 0.65),
            ),
          ),
        ],
      ),
    );
  }

  String _formatWideEnrichBannerText(DetailEnrichProgress progress) {
    final base = progress.formatStatusSummary();
    if (_wideUnenrichedAppendedCount <= 0) {
      return base;
    }
    return '已追加 $_wideUnenrichedAppendedCount 本新作品（尚未精准重排），上方仅反映先前重排结果 · $base';
  }

  Widget _buildWideStatusStripContainer(
    BuildContext context, {
    required Key key,
    required Color backgroundColor,
    required Widget child,
    bool includeStripKey = true,
  }) {
    return Container(
      key: includeStripKey ? wideDiscoveryStatusStripKey : null,
      width: double.infinity,
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Padding(
        key: key,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: child,
      ),
    );
  }

  Widget _buildWideScanProgressStrip(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final text = _wideScanProgress == null
        ? '深度查找中…，完成后自动补充详情标签'
        : '深度查找：已完成 ${_wideScanProgress!.requestsUsed}/${_wideScanProgress!.maxRequests} 步，完成后自动补充详情标签';
    return _buildWideStatusStripContainer(
      context,
      key: const ValueKey<String>('RECOMMEND_WIDE_DISCOVERY_SCAN_STRIP'),
      backgroundColor: cs.primary.withValues(alpha: 0.08),
      child: Row(
        children: [
          const SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              key: wideDiscoveryScanProgressKey,
              style: theme.textTheme.bodySmall?.copyWith(color: cs.onSurface),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildWideEnrichProgressBanner(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final current = _wideEnrichHasProgress ? _wideEnrichResult : null;
    final completed = current?.completedCount ?? 0;
    final total = _wideEnrichTargetCount > 0
        ? _wideEnrichTargetCount
        : (current?.budget ?? 0);
    final modeLabel = _wideEnrichFromDeepScan
        ? '深度查找 · 正在精选详情标签'
        : (_wideEnrichAnalyzeAll
              ? '全量分析'
              : (_wideEnrichIsAuto ? '自动整理结果' : '精准重排'));
    final stage = _wideEnrichStage.isNotEmpty
        ? _wideEnrichStage
        : (current?.stageLabel ?? '准备中');
    final stageAlreadyHasBusyWait = stage.contains('站点请求较忙');
    final retryNote =
        _wideEnrichRetryCountdownSeconds > 0 && !stageAlreadyHasBusyWait
        ? ' · 站点请求较忙，$_wideEnrichRetryCountdownSeconds 秒后自动继续'
              '${_wideEnrichMaxRetryAttempts > 0 ? '（第 $_wideEnrichRetryAttempt/$_wideEnrichMaxRetryAttempts 次）' : ''}'
        : '';
    final headline = _wideEnrichFromDeepScan
        ? '$modeLabel · $stage · 已完成 $completed/$total 本$retryNote（结果会逐步更新）'
        : '$modeLabel进行中 · $stage · 已完成 $completed/$total 本$retryNote（结果会逐步更新）';
    return _buildWideStatusStripContainer(
      context,
      key: wideDiscoveryEnrichProgressKey,
      backgroundColor: cs.primary.withValues(alpha: 0.08),
      child: Wrap(
        spacing: 8,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          const SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          Text(
            headline,
            style: theme.textTheme.bodySmall?.copyWith(color: cs.onSurface),
          ),
          OutlinedButton.icon(
            key: wideDiscoveryStopEnrichButtonKey,
            style: OutlinedButton.styleFrom(
              visualDensity: VisualDensity.compact,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            onPressed: _cancelWideEnrich,
            icon: const Icon(Icons.stop, size: 16),
            label: const Text('停止重排'),
          ),
        ],
      ),
    );
  }

  Widget _buildWideStaleBanner(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return _buildWideStatusStripContainer(
      context,
      key: wideDiscoveryStaleBannerKey,
      backgroundColor: cs.primary.withValues(alpha: 0.08),
      child: Wrap(
        spacing: 8,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            _wideCreatorWatchStale && !_wideProfileStale
                ? '关注画师已更新，当前列表已保留，可重新排序以应用最新画师加权'
                : (_wideCreatorWatchStale
                      ? '阅读偏好与关注画师已更新，当前列表已保留并隐藏新排除项'
                      : '阅读偏好已更新，当前列表已保留并隐藏新排除项'),
            style: theme.textTheme.bodySmall?.copyWith(color: cs.onSurface),
          ),
          FilledButton.tonalIcon(
            key: wideDiscoveryRerankStaleButtonKey,
            style: FilledButton.styleFrom(
              visualDensity: VisualDensity.compact,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            onPressed: _rerankWideForNewProfile,
            icon: const Icon(Icons.sort, size: 16),
            label: const Text('按新偏好重排'),
          ),
        ],
      ),
    );
  }

  Widget _buildWideApplyRerankBanner(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return _buildWideStatusStripContainer(
      context,
      key: wideDiscoveryApplyRerankBannerKey,
      backgroundColor: cs.secondaryContainer.withValues(alpha: 0.65),
      child: Wrap(
        spacing: 8,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            '新排序已就绪，为避免打断浏览暂未重排',
            style: theme.textTheme.bodySmall?.copyWith(
              color: cs.onSecondaryContainer,
            ),
          ),
          FilledButton.tonalIcon(
            key: wideDiscoveryApplyRerankButtonKey,
            style: FilledButton.styleFrom(
              visualDensity: VisualDensity.compact,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            onPressed: _applyDeferredWideRerank,
            icon: const Icon(Icons.vertical_align_top, size: 16),
            label: const Text('刷新排序'),
          ),
        ],
      ),
    );
  }

  Widget? _buildWidePriorityStatusStrip(
    BuildContext context,
    WideDiscoverySession session,
    List<DiscoveryPick> picks,
    int deeperVisible,
  ) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final muted = cs.onSurface.withValues(alpha: 0.78);
    if (_wideScanning) {
      return _buildWideScanProgressStrip(context);
    }
    if (_wideEnriching) {
      return _buildWideEnrichProgressBanner(context);
    }
    if (_wideHasDeferredRerank) {
      return _buildWideApplyRerankBanner(context);
    }
    if ((_wideProfileStale || _wideCreatorWatchStale) && picks.isNotEmpty) {
      return _buildWideStaleBanner(context);
    }
    if (_wideResetNotice != null) {
      return _buildWideStatusStripContainer(
        context,
        key: wideDiscoveryNoticeBannerKey,
        backgroundColor: cs.primary.withValues(alpha: 0.08),
        child: Row(
          children: [
            Icon(Icons.info_outline, size: 16, color: muted),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                _wideResetNotice!,
                style: theme.textTheme.bodySmall?.copyWith(color: cs.onSurface),
              ),
            ),
          ],
        ),
      );
    }
    if (session.failedCount > 0 && session.hasMore) {
      return _buildWideFailureBanner(context, session);
    }
    if (_wideEnrichResult != null) {
      final showDeeper = picks.isNotEmpty && deeperVisible > 0;
      final enrichStrip = _buildWideStatusStripContainer(
        context,
        key: wideDiscoveryEnrichStatusKey,
        includeStripKey: !showDeeper,
        backgroundColor: cs.primary.withValues(alpha: 0.08),
        child: Row(
          children: [
            Icon(Icons.check_circle_outline, size: 16, color: muted),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                _formatWideEnrichBannerText(_wideEnrichResult!),
                style: theme.textTheme.bodySmall?.copyWith(color: cs.onSurface),
              ),
            ),
          ],
        ),
      );
      if (showDeeper) {
        return Column(
          key: wideDiscoveryStatusStripKey,
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            enrichStrip,
            const SizedBox(height: 6),
            _buildWideDeeperNotice(
              context,
              deeperVisible,
              includeStripKey: false,
            ),
          ],
        );
      }
      return enrichStrip;
    }
    if (picks.isNotEmpty && deeperVisible > 0) {
      return _buildWideDeeperNotice(context, deeperVisible);
    }
    return null;
  }

  Widget _buildWideBody(
    BuildContext context,
    RecommendViewSnapshot snap,
    TagPreferenceProfile profile,
  ) {
    final session = _wideSessionFor(profile, snap);
    final picks = _currentWidePicks(session, snap);
    final deeperIds = session.deeperIds;
    final deeperVisible = picks
        .where((pick) => deeperIds.contains(pick.comic.id))
        .length;
    final statusStrip = _buildWidePriorityStatusStrip(
      context,
      session,
      picks,
      deeperVisible,
    );
    final headerWidgets = <Widget>[
      _buildModeSelector(context),
      _buildWideControlCard(context, session, picks, statusStrip: statusStrip),
      if (picks.isNotEmpty) _buildWideResultsHeader(context, picks),
      if (picks.isEmpty &&
          _wideAttempted &&
          !_wideLoading &&
          session.failedCount == 0)
        _buildWideEmptyResultCard(context, session),
    ];
    final showFooter = _wideAttempted || (_wideLoading && picks.isNotEmpty);
    final totalCount =
        headerWidgets.length + picks.length + (showFooter ? 1 : 0);

    return ListView.builder(
      key: discoveryListKey,
      controller: _wideScrollController,
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
      itemCount: totalCount,
      itemBuilder: (context, index) {
        if (index < headerWidgets.length) {
          return headerWidgets[index];
        }
        final pickIndex = index - headerWidgets.length;
        if (pickIndex < picks.length) {
          final pick = picks[pickIndex];
          return _DiscoveryPickCard(
            key: ValueKey<String>('discovery_pick_card_wide_${pick.comic.id}'),
            pick: pick,
            profile: profile,
            showListedDate: true,
            isDetailEnriched:
                _wideEnrichResult?.enrichedIds.contains(pick.comic.id) ?? false,
            resolvedPageCount:
                _wideEnrichResult?.resolvedPageCountById[pick.comic.id],
            reasonExpanded: _expandedReasonIds.contains(pick.comic.id),
            onToggleReason: () {
              setState(() {
                if (!_expandedReasonIds.remove(pick.comic.id)) {
                  _expandedReasonIds.add(pick.comic.id);
                }
              });
            },
            onOpen: () => _openComic(pick.comic),
            onLongPress: () => unawaited(
              showComicQuickActionSheet(
                context,
                comic: pick.comic,
                discoveryStateStore: _stateStore,
                recommendController: widget.controller,
                tagCache: _tagCache,
              ),
            ),
            onDismiss: () => _dismissPick(pick.comic),
            onDislikeAndDismiss: () =>
                unawaited(_showDiscoveryNegativeFeedbackSheet(context, pick)),
          );
        }
        return _buildWideFooter(context, session);
      },
    );
  }

  Widget _buildWideControlCard(
    BuildContext context,
    WideDiscoverySession session,
    List<DiscoveryPick> displayedPicks, {
    Widget? statusStrip,
  }) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final muted = cs.onSurface.withValues(alpha: 0.72);
    final siteLabel = _formatSiteLabel(_currentSiteOrigin);
    final tags = session.tags;
    final canQuery = tags.isNotEmpty && !_wideLoading && !_wideEnriching;
    final canEnrich =
        displayedPicks.isNotEmpty && !_wideLoading && !_wideEnriching;
    final showInitial = !_wideAttempted;

    final moreActions = <PopupMenuEntry<_WideMoreAction>>[
      if (session.hasMore)
        PopupMenuItem<_WideMoreAction>(
          key: wideDiscoveryQualityScanButtonKey,
          value: _WideMoreAction.qualityScan,
          enabled: canQuery,
          child: const Row(
            children: [
              Icon(Icons.travel_explore, size: 18),
              SizedBox(width: 8),
              Text('深度查找'),
            ],
          ),
        ),
      if (session.hasMore && displayedPicks.isNotEmpty)
        PopupMenuItem<_WideMoreAction>(
          key: wideDiscoveryEnrichButtonKey,
          value: _WideMoreAction.enrich,
          enabled: canEnrich,
          child: const Row(
            children: [
              Icon(Icons.auto_awesome, size: 18),
              SizedBox(width: 8),
              Text('精准重排'),
            ],
          ),
        ),
      if (displayedPicks.isNotEmpty)
        PopupMenuItem<_WideMoreAction>(
          key: wideDiscoveryEnrichAllButtonKey,
          value: _WideMoreAction.enrichAll,
          enabled: canEnrich,
          child: const Row(
            children: [
              Icon(Icons.all_inclusive, size: 18),
              SizedBox(width: 8),
              Text('全量分析'),
            ],
          ),
        ),
    ];

    final moreActionsTrigger = moreActions.isEmpty
        ? null
        : PopupMenuButton<_WideMoreAction>(
            key: wideDiscoveryMoreActionsButtonKey,
            enabled: !_wideScanning && (canQuery || canEnrich),
            tooltip: '更多操作',
            onSelected: (action) {
              switch (action) {
                case _WideMoreAction.qualityScan:
                  unawaited(_runWideQualityScan());
                case _WideMoreAction.enrich:
                  unawaited(_runWideDetailEnrichment());
                case _WideMoreAction.enrichAll:
                  unawaited(
                    _runWideDetailEnrichment(
                      enrichAllCandidates: true,
                      retryOnRateLimit: true,
                    ),
                  );
              }
            },
            itemBuilder: (_) => moreActions,
            child: IgnorePointer(
              child: OutlinedButton(
                style: OutlinedButton.styleFrom(
                  shape: const StadiumBorder(),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                ),
                onPressed: !_wideScanning && (canQuery || canEnrich)
                    ? () {}
                    : null,
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('更多操作'),
                    SizedBox(width: 4),
                    Icon(Icons.more_vert, size: 18),
                  ],
                ),
              ),
            ),
          );

    Widget? primaryAction;
    if (session.hasMore) {
      primaryAction = FilledButton.icon(
        key: wideDiscoveryNextButtonKey,
        style: FilledButton.styleFrom(
          shape: const StadiumBorder(),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        ),
        onPressed: canQuery
            ? () => unawaited(_loadWide(retryOnly: false))
            : null,
        icon: _wideLoading
            ? const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.expand_more, size: 18),
        label: Text(_wideLoading ? '查询中…' : '下一批'),
      );
    } else if (displayedPicks.isNotEmpty) {
      primaryAction = FilledButton.icon(
        key: wideDiscoveryEnrichButtonKey,
        style: FilledButton.styleFrom(
          shape: const StadiumBorder(),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        ),
        onPressed: canEnrich
            ? () => unawaited(_runWideDetailEnrichment())
            : null,
        icon: const Icon(Icons.auto_awesome, size: 18),
        label: const Text('精准重排'),
      );
    }

    Widget? secondaryAction;
    if (_wideScanning) {
      secondaryAction = OutlinedButton.icon(
        key: wideDiscoveryStopScanButtonKey,
        style: OutlinedButton.styleFrom(
          shape: const StadiumBorder(),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        ),
        onPressed: _cancelWideScan,
        icon: const Icon(Icons.stop, size: 18),
        label: const Text('停止'),
      );
    } else if (session.failedCount > 0 && session.hasMore) {
      secondaryAction = OutlinedButton.icon(
        key: wideDiscoveryRetryButtonKey,
        style: OutlinedButton.styleFrom(
          shape: const StadiumBorder(),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        ),
        onPressed: canQuery
            ? () => unawaited(_loadWide(retryOnly: true))
            : null,
        icon: const Icon(Icons.refresh, size: 18),
        label: const Text('重试'),
      );
    }

    return Card(
      key: wideDiscoveryControlCardKey,
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  '综合发现',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Row(
                    children: [
                      Flexible(
                        child: Text(
                          '正向标签池共 ${tags.length} 个',
                          key: wideDiscoveryPoolCountKey,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: muted,
                          ),
                        ),
                      ),
                      IconButton(
                        key: wideDiscoveryInfoButtonKey,
                        tooltip: '综合发现说明',
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(
                          minWidth: 32,
                          minHeight: 32,
                        ),
                        icon: Icon(Icons.info_outline, size: 17, color: muted),
                        onPressed: () =>
                            _showWideDiscoveryInfoSheet(context, siteLabel),
                      ),
                    ],
                  ),
                ),
                if (!_wideSessionConfig.isDefault)
                  TextButton(
                    key: wideDiscoveryResetPresetsButtonKey,
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      minimumSize: const Size(0, 28),
                    ),
                    onPressed: () {
                      _applyWideSessionConfig(
                        WideDiscoverySessionConfig.defaults,
                      );
                    },
                    child: const Text('重置筛选'),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                SizedBox(
                  width: 30,
                  child: Text(
                    '年代',
                    style: theme.textTheme.labelSmall?.copyWith(color: muted),
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (final preset in WideDiscoveryEraPreset.values) ...[
                          ChoiceChip(
                            key: wideDiscoveryEraPresetKey(preset),
                            label: Text(
                              _wideEraPresetLabel(preset),
                              style: theme.textTheme.labelSmall,
                            ),
                            selected: _wideSessionConfig.eraPreset == preset,
                            showCheckmark: false,
                            visualDensity: VisualDensity.compact,
                            labelPadding: const EdgeInsets.symmetric(
                              horizontal: 4,
                            ),
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            materialTapTargetSize:
                                MaterialTapTargetSize.shrinkWrap,
                            onSelected: (_) {
                              _applyWideSessionConfig(
                                _wideSessionConfig.copyWith(eraPreset: preset),
                              );
                            },
                          ),
                          const SizedBox(width: 6),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                SizedBox(
                  width: 30,
                  child: Text(
                    '页数',
                    style: theme.textTheme.labelSmall?.copyWith(color: muted),
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (final pagePreset
                            in WideDiscoveryMinPagePreset.values) ...[
                          ChoiceChip(
                            key: wideDiscoveryMinPagePresetKey(pagePreset),
                            label: Text(
                              _wideMinPagePresetLabel(pagePreset),
                              style: theme.textTheme.labelSmall,
                            ),
                            selected:
                                _wideSessionConfig.minPagePreset == pagePreset,
                            showCheckmark: false,
                            visualDensity: VisualDensity.compact,
                            labelPadding: const EdgeInsets.symmetric(
                              horizontal: 4,
                            ),
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            materialTapTargetSize:
                                MaterialTapTargetSize.shrinkWrap,
                            onSelected: (_) {
                              _applyWideSessionConfig(
                                _wideSessionConfig.copyWith(
                                  minPagePreset: pagePreset,
                                ),
                              );
                            },
                          ),
                          const SizedBox(width: 6),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ),
            if (tags.isNotEmpty) ...[
              const SizedBox(height: 6),
              Divider(
                height: 1,
                thickness: 1,
                color: cs.outlineVariant.withValues(alpha: 0.45),
              ),
              const SizedBox(height: 6),
              _buildWideTagSteeringSection(context, tags, muted, cs),
            ],
            const SizedBox(height: 8),
            if (_wideScanning)
              Row(children: [if (secondaryAction != null) secondaryAction])
            else if (showInitial)
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  FilledButton.icon(
                    key: wideDiscoverySearchButtonKey,
                    onPressed: canQuery
                        ? () => unawaited(_loadWide(retryOnly: false))
                        : null,
                    icon: _wideLoading
                        ? const SizedBox(
                            width: 15,
                            height: 15,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.search, size: 18),
                    label: Text(_wideLoading ? '查找中…' : '查找'),
                  ),
                  OutlinedButton.icon(
                    key: wideDiscoveryQualityScanButtonKey,
                    onPressed: canQuery
                        ? () => unawaited(_runWideQualityScan())
                        : null,
                    icon: const Icon(Icons.travel_explore, size: 18),
                    label: const Text('深度查找'),
                  ),
                ],
              )
            else if (secondaryAction == null)
              Row(
                children: [
                  if (primaryAction != null) Expanded(child: primaryAction),
                  if (primaryAction != null && moreActionsTrigger != null)
                    const SizedBox(width: 8),
                  if (moreActionsTrigger != null) moreActionsTrigger,
                ],
              )
            else
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (primaryAction != null) primaryAction,
                  secondaryAction,
                  if (moreActionsTrigger != null) moreActionsTrigger,
                ],
              ),
            if (statusStrip != null) ...[
              const SizedBox(height: 10),
              statusStrip,
            ],
            if (tags.isEmpty) ...[
              const SizedBox(height: 6),
              Text(
                '正向标签池为空，暂无可用标签。',
                style: theme.textTheme.bodySmall?.copyWith(color: muted),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildWideFailureBanner(
    BuildContext context,
    WideDiscoverySession session,
  ) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return _buildWideStatusStripContainer(
      context,
      key: wideDiscoveryFailureBannerKey,
      backgroundColor: cs.error.withValues(alpha: 0.09),
      child: Row(
        children: [
          Icon(Icons.error_outline, size: 16, color: cs.error),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '有 ${session.failedCount} 次标签查询失败，已获取的结果会保留。可点击「重试」再次尝试。',
              style: theme.textTheme.bodySmall?.copyWith(color: cs.error),
            ),
          ),
        ],
      ),
    );
  }

  void _showWideDiscoveryInfoSheet(BuildContext context, String siteLabel) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurface.withValues(alpha: 0.72);
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '综合发现说明',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 10),
              Text(
                '仅在你点击按钮时，按本地偏好标签向当前站点（$siteLabel）查询，不会在后台自动发起。',
                key: wideDiscoveryDisclosureTextKey,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: muted,
                  height: 1.5,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                '「查找」按偏好获取一批新作品；「深度查找」扩大范围并自动整理详情标签；「精准重排」可为当前结果补充更多标签信息。遇到限流、验证或跨站时会立即停止并保留已有结果。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: muted,
                  height: 1.5,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSharedResultsHeader(
    BuildContext context, {
    Key? headerKey,
    required List<DiscoveryPick> picks,
    required String countText,
    required Key saveButtonKey,
    required Key shareButtonKey,
    required bool isWide,
    bool blockedByScan = false,
    String? footerNote,
  }) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurface.withValues(alpha: 0.72);
    return Padding(
      key: headerKey,
      padding: const EdgeInsets.fromLTRB(4, 2, 4, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_savedListReadError != null) ...[
            _buildSavedListWarningBanner(context),
            const SizedBox(height: 6),
          ],
          Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                countText,
                style: theme.textTheme.bodySmall?.copyWith(color: muted),
              ),
              _buildSaveToListButton(
                context,
                picks,
                key: saveButtonKey,
                isWide: isWide,
                blockedByScan: blockedByScan,
              ),
              _buildShareCopyButton(context, picks, key: shareButtonKey),
            ],
          ),
          if (footerNote != null)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                footerNote,
                style: theme.textTheme.bodySmall?.copyWith(color: muted),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildWideResultsHeader(
    BuildContext context,
    List<DiscoveryPick> picks,
  ) {
    final scanBusy = _wideLoading || _wideScanning || _wideEnriching;
    return _buildSharedResultsHeader(
      context,
      headerKey: wideDiscoveryResultsHeaderKey,
      picks: picks,
      countText: '已显示 ${picks.length} 本未看过作品',
      saveButtonKey: wideDiscoverySaveToListButtonKey,
      shareButtonKey: wideDiscoveryShareCopyButtonKey,
      isWide: true,
      blockedByScan: scanBusy,
      footerNote: scanBusy && picks.isNotEmpty ? '扫描进行中，完成后可保存完整结果' : null,
    );
  }

  Widget _buildSavedListWarningBanner(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return Container(
      key: discoverySavedListWarningBannerKey,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: cs.errorContainer.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        children: [
          Icon(Icons.warning_amber_rounded, size: 14, color: cs.error),
          const SizedBox(width: 4),
          Expanded(
            child: Text(
              _savedListReadError!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: cs.onErrorContainer,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSaveToListButton(
    BuildContext context,
    List<DiscoveryPick> picks, {
    required Key key,
    required bool isWide,
    bool blockedByScan = false,
  }) {
    final enabled = picks.isNotEmpty && !_savingToList && !blockedByScan;
    final label = _savingToList ? '保存中…' : (blockedByScan ? '扫描中…' : '保存到清单');
    return TextButton.icon(
      key: key,
      style: TextButton.styleFrom(
        visualDensity: VisualDensity.standard,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        minimumSize: const Size(48, 48),
        tapTargetSize: MaterialTapTargetSize.padded,
      ),
      onPressed: enabled
          ? () => unawaited(_savePicksToReadingList(picks, isWide: isWide))
          : null,
      icon: const Icon(Icons.playlist_add, size: 16),
      label: Text(label),
    );
  }

  Widget _buildShareCopyButton(
    BuildContext context,
    List<DiscoveryPick> picks, {
    required Key key,
  }) {
    return TextButton(
      key: key,
      style: TextButton.styleFrom(
        visualDensity: VisualDensity.standard,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        minimumSize: const Size(48, 48),
        tapTargetSize: MaterialTapTargetSize.padded,
      ),
      onPressed: picks.isEmpty
          ? null
          : () => unawaited(
              copyReadingList(
                context,
                picks.map(
                  (pick) =>
                      SharedWork(id: pick.comic.id, title: pick.comic.title),
                ),
              ),
            ),
      child: const Text('复制分享'),
    );
  }

  Widget _buildWideDeeperNotice(
    BuildContext context,
    int visibleCount, {
    bool includeStripKey = true,
  }) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return _buildWideStatusStripContainer(
      context,
      key: wideDiscoveryDeeperNoticeKey,
      includeStripKey: includeStripKey,
      backgroundColor: cs.secondaryContainer.withValues(alpha: 0.4),
      child: Text(
        '其中 $visibleCount 本来自标签列表的后续页。',
        style: theme.textTheme.bodySmall?.copyWith(
          color: cs.onSecondaryContainer,
        ),
      ),
    );
  }

  String _wideEraPresetLabel(WideDiscoveryEraPreset preset) {
    return switch (preset) {
      WideDiscoveryEraPreset.balanced => '均衡',
      WideDiscoveryEraPreset.moreClassics => '多经典',
      WideDiscoveryEraPreset.recentFirst => '近期优先',
    };
  }

  String _wideMinPagePresetLabel(WideDiscoveryMinPagePreset preset) {
    return switch (preset) {
      WideDiscoveryMinPagePreset.any => '不限页数',
      WideDiscoveryMinPagePreset.pages4Plus => '4P+',
      WideDiscoveryMinPagePreset.pages20Plus => '20P+',
      WideDiscoveryMinPagePreset.pages50Plus => '50P+',
    };
  }

  void _clearWideTagSteering(String canonicalTagKey) {
    if (canonicalTagKey.isEmpty) {
      return;
    }
    final nextBoosted = Set<String>.of(_wideSessionConfig.boostedTagKeys)
      ..remove(canonicalTagKey);
    final nextMuted = Set<String>.of(_wideSessionConfig.mutedTagKeys)
      ..remove(canonicalTagKey);
    _applyWideSessionConfig(
      _wideSessionConfig.copyWith(
        boostedTagKeys: nextBoosted,
        mutedTagKeys: nextMuted,
      ),
    );
  }

  String _buildWideActiveFilterSummary() {
    final parts = <String>[];
    if (_wideSessionConfig.eraPreset != WideDiscoveryEraPreset.balanced) {
      parts.add(_wideEraPresetLabel(_wideSessionConfig.eraPreset));
    }
    if (_wideSessionConfig.minPagePreset !=
        WideDiscoveryMinPagePreset.pages4Plus) {
      parts.add(_wideMinPagePresetLabel(_wideSessionConfig.minPagePreset));
    }
    final boostedCount = _wideSessionConfig.boostedTagKeys.length;
    final mutedCount = _wideSessionConfig.mutedTagKeys.length;
    if (boostedCount > 0 && mutedCount > 0) {
      parts.add('+$boostedCount / ×$mutedCount');
    } else if (boostedCount > 0) {
      parts.add('+$boostedCount');
    } else if (mutedCount > 0) {
      parts.add('×$mutedCount');
    }
    return '当前筛选：${parts.join(' · ')}';
  }

  Widget _buildWideTagSteeringSection(
    BuildContext context,
    List<String> tags,
    Color muted,
    ColorScheme cs,
  ) {
    final theme = Theme.of(context);
    final boostedKeys = _wideSessionConfig.boostedTagKeys;
    final mutedKeys = _wideSessionConfig.mutedTagKeys;
    final activeSteeringCount = boostedKeys.length + mutedKeys.length;
    final toggleLabel = _wideTagsExpanded
        ? (activeSteeringCount > 0 ? '收起标签池 ($activeSteeringCount)' : '收起标签池')
        : (activeSteeringCount > 0 ? '查看标签 ($activeSteeringCount)' : '查看标签');

    final poolToggleButton = TextButton(
      key: wideDiscoveryPoolToggleKey,
      style: TextButton.styleFrom(
        visualDensity: VisualDensity.compact,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        padding: const EdgeInsets.symmetric(horizontal: 6),
        minimumSize: const Size(0, 28),
      ),
      onPressed: () {
        setState(() {
          _wideTagsExpanded = !_wideTagsExpanded;
        });
      },
      child: Text(toggleLabel),
    );

    if (!_wideTagsExpanded) {
      if (activeSteeringCount == 0) {
        return Row(
          children: [
            Expanded(
              child: Text(
                '标签临时加权/屏蔽',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(color: muted),
              ),
            ),
            poolToggleButton,
          ],
        );
      }

      final activeBoosted = <(String tag, String key)>[];
      final activeMuted = <(String tag, String key)>[];
      final seenKeys = <String>{};
      for (final tag in tags) {
        final tagKey = _tagKey(tag);
        if (boostedKeys.contains(tagKey)) {
          activeBoosted.add((tag, tagKey));
          seenKeys.add(tagKey);
        } else if (mutedKeys.contains(tagKey)) {
          activeMuted.add((tag, tagKey));
          seenKeys.add(tagKey);
        }
      }
      for (final key in boostedKeys) {
        if (!seenKeys.contains(key)) {
          activeBoosted.add((key, key));
        }
      }
      for (final key in mutedKeys) {
        if (!seenKeys.contains(key)) {
          activeMuted.add((key, key));
        }
      }

      return Row(
        key: wideDiscoveryActiveSteeringBarKey,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Wrap(
              spacing: 6,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  '已生效标签',
                  style: theme.textTheme.labelSmall?.copyWith(color: muted),
                ),
                for (final (tag, tagKey) in activeBoosted)
                  ActionChip(
                    key: wideDiscoveryTagSteeringChipKey(tag),
                    label: Text(
                      '+ $tag ×',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: cs.onPrimaryContainer,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    backgroundColor: cs.primaryContainer,
                    side: BorderSide.none,
                    visualDensity: VisualDensity.compact,
                    labelPadding: const EdgeInsets.symmetric(horizontal: 4),
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    onPressed: () => _clearWideTagSteering(tagKey),
                  ),
                for (final (tag, tagKey) in activeMuted)
                  ActionChip(
                    key: wideDiscoveryTagSteeringChipKey(tag),
                    label: Text(
                      '× $tag',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: cs.error,
                        decoration: TextDecoration.lineThrough,
                      ),
                    ),
                    backgroundColor: cs.errorContainer.withValues(alpha: 0.45),
                    side: BorderSide.none,
                    visualDensity: VisualDensity.compact,
                    labelPadding: const EdgeInsets.symmetric(horizontal: 4),
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    onPressed: () => _clearWideTagSteering(tagKey),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 4),
          poolToggleButton,
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '点击标签临时加权（+）或屏蔽（×），仅本次会话生效',
                style: theme.textTheme.labelSmall?.copyWith(color: muted),
              ),
            ),
            const SizedBox(width: 4),
            poolToggleButton,
          ],
        ),
        const SizedBox(height: 4),
        ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 96),
          child: SingleChildScrollView(
            child: Wrap(
              key: wideDiscoveryPoolListKey,
              spacing: 6,
              runSpacing: 4,
              children: [
                for (final tag in tags)
                  Builder(
                    builder: (context) {
                      final tagKey = _tagKey(tag);
                      final boosted = boostedKeys.contains(tagKey);
                      final mutedTag = mutedKeys.contains(tagKey);
                      final label = boosted
                          ? '+ $tag'
                          : (mutedTag ? '× $tag' : tag);
                      return ActionChip(
                        key: wideDiscoveryTagSteeringChipKey(tag),
                        label: Text(
                          label,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: boosted
                                ? cs.onPrimaryContainer
                                : (mutedTag ? cs.error : cs.onSurface),
                            decoration: mutedTag
                                ? TextDecoration.lineThrough
                                : null,
                            fontWeight: boosted ? FontWeight.w600 : null,
                          ),
                        ),
                        backgroundColor: boosted
                            ? cs.primaryContainer
                            : (mutedTag
                                  ? cs.errorContainer.withValues(alpha: 0.45)
                                  : null),
                        visualDensity: VisualDensity.compact,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        onPressed: () {
                          _applyWideSessionConfig(
                            _wideSessionConfig.cycleTagSteering(tagKey),
                          );
                        },
                      );
                    },
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildWideEmptyResultCard(
    BuildContext context,
    WideDiscoverySession session,
  ) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final muted = cs.onSurface.withValues(alpha: 0.72);
    final hasNonDefaultFilters = !_wideSessionConfig.isDefault;
    final canQuery =
        session.tags.isNotEmpty && !_wideLoading && !_wideEnriching;

    if (!hasNonDefaultFilters) {
      return Card(
        key: wideDiscoveryEmptyResultKey,
        margin: const EdgeInsets.only(bottom: 10),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Text(
            session.hasMore
                ? '本批暂未发现符合条件的未看作品，可调整筛选条件或点击「下一批」继续查找。'
                : '暂未发现符合条件的未看作品（涵盖近期与往期）。',
            style: theme.textTheme.bodySmall?.copyWith(color: muted),
          ),
        ),
      );
    }

    return Card(
      key: wideDiscoveryEmptyResultKey,
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: cs.surfaceContainerHighest.withValues(alpha: 0.6),
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.filter_alt_off_outlined,
                size: 22,
                color: muted,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              _buildWideActiveFilterSummary(),
              key: wideDiscoveryEmptyFilterSummaryKey,
              textAlign: TextAlign.center,
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              session.hasMore
                  ? '本批暂未发现符合条件的未看作品，可重置筛选或继续查找下一批。'
                  : '暂未发现符合条件的未看作品（涵盖近期与往期）。',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(color: muted),
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                FilledButton.tonal(
                  key: wideDiscoveryEmptyResetButtonKey,
                  onPressed: () {
                    _applyWideSessionConfig(
                      WideDiscoverySessionConfig.defaults,
                    );
                  },
                  child: const Text('重置筛选'),
                ),
                if (session.hasMore)
                  OutlinedButton(
                    onPressed: canQuery
                        ? () => unawaited(_loadWide(retryOnly: false))
                        : null,
                    child: Text(_wideLoading ? '查询中…' : '下一批'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildWideFooter(BuildContext context, WideDiscoverySession session) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurface.withValues(alpha: 0.72);
    if (_wideLoading) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 14),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 8),
            Text(
              '正在综合发现…',
              style: theme.textTheme.bodySmall?.copyWith(color: muted),
            ),
          ],
        ),
      );
    }
    if (_wideAttempted && !session.hasMore && session.failedCount == 0) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Center(
          child: Text(
            '已无更多可查询页，停止查询',
            style: theme.textTheme.bodySmall?.copyWith(color: muted),
          ),
        ),
      );
    }
    return const SizedBox.shrink();
  }

  Widget _buildControlCard(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final muted = cs.onSurface.withValues(alpha: 0.72);
    final siteLabel = _formatSiteLabel(_currentSiteOrigin);
    final atMaxSelection = _selectedTags.length >= maxDiscoverySelectedTags;
    final sameAsInFlight =
        _loadingBatch &&
        _loadingFreshBatch &&
        _sameTagList(_inFlightTags, _selectedTags);
    final canSearch = _selectedTags.isNotEmpty && !sameAsInFlight;

    return Card(
      key: discoveryScreenControlCardKey,
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '选择查找标签（已选 ${_selectedTags.length}/$maxDiscoverySelectedTags）',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (_session.hasSearched &&
                    !_sameTagList(_session.activeTags, _selectedTags) &&
                    _selectedTags.isNotEmpty)
                  Text(
                    '已修改选择',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: cs.primary,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                for (final tag in _candidateTags)
                  FilterChip(
                    key: discoveryTagChipKey(tag),
                    label: Text(tag),
                    selected: _isTagSelected(tag),
                    visualDensity: VisualDensity.compact,
                    onSelected: (_isTagSelected(tag) || !atMaxSelection)
                        ? (_) => _toggleTagSelection(tag)
                        : null,
                  ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              '仅在你点击「按标签查找」时，将所选标签发送至当前站点（$siteLabel）。',
              key: discoveryDisclosureTextKey,
              style: theme.textTheme.bodySmall?.copyWith(
                color: muted,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                FilledButton.icon(
                  key: discoverySearchButtonKey,
                  onPressed: canSearch
                      ? () => unawaited(_startFreshSearch())
                      : null,
                  icon: sameAsInFlight
                      ? const SizedBox(
                          width: 15,
                          height: 15,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.search, size: 18),
                  label: Text(sameAsInFlight ? '查找中…' : '按标签查找'),
                ),
                if (_selectedTags.isEmpty) ...[
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      '请至少选择 1 个标签',
                      style: theme.textTheme.bodySmall?.copyWith(color: muted),
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildNoticeBanner(
    BuildContext context,
    String message, {
    Key key = discoveryNoticeBannerKey,
  }) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return Card(
      key: key,
      margin: const EdgeInsets.only(bottom: 10),
      color: cs.secondaryContainer.withValues(alpha: 0.45),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          children: [
            Icon(Icons.info_outline, size: 18, color: cs.onSecondaryContainer),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                message,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: cs.onSecondaryContainer,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFailureBanner(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final failedFresh = _session.failedFreshTags;
    final failedActive = _session.failedActiveTags;
    final failedTags = failedFresh.isNotEmpty ? failedFresh : failedActive;
    final keptPrevious = _session.hasResults || _session.hasBufferedPicks;
    final summaryText = failedFresh.isNotEmpty
        ? '查找标签「${failedTags.join('、')}」失败，已保留当前结果。'
        : keptPrevious
        ? '部分标签加载失败（${failedTags.join('、')}），已保留已获取结果。'
        : '所选标签加载失败（${failedTags.join('、')}），请检查网络后重试。';

    return Card(
      key: discoveryFailureBannerKey,
      margin: const EdgeInsets.only(bottom: 10),
      color: cs.error.withValues(alpha: 0.09),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              summaryText,
              style: theme.textTheme.bodySmall?.copyWith(color: cs.error),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                OutlinedButton(
                  key: discoveryRetryAllButtonKey,
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  onPressed: _loadingBatch
                      ? null
                      : () => unawaited(_retryFailed()),
                  child: Text(failedFresh.isNotEmpty ? '重试本次查找' : '重试失败标签'),
                ),
                if (failedFresh.isEmpty)
                  for (final tag in failedActive)
                    TextButton(
                      key: discoveryRetryTagKey(tag),
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      onPressed: _loadingBatch
                          ? null
                          : () => unawaited(_retryFailed(singleTag: tag)),
                      child: Text('重试「$tag」'),
                    ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildResultsHeader(BuildContext context) {
    final last = _session.lastSummary;
    final String extraNote;
    if (last != null && !last.replacedPrevious && last.allFilteredOut) {
      extraNote = ' · 本批均已看过或已在本地';
    } else if (last != null &&
        !last.replacedPrevious &&
        last.allSucceededNoRawComics) {
      extraNote = ' · 本批暂无更多作品';
    } else {
      extraNote = '';
    }
    final picks = _session.picks;
    return _buildSharedResultsHeader(
      context,
      picks: picks,
      countText: '已发现 ${picks.length} 本新作$extraNote',
      saveButtonKey: discoverySaveToListButtonKey,
      shareButtonKey: discoveryShareCopyButtonKey,
      isWide: false,
    );
  }

  Widget _buildEmptyResultCard(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurface.withValues(alpha: 0.72);
    final summary = _session.lastSummary;
    if (summary != null && summary.allFailed) {
      return const SizedBox.shrink();
    }
    final String message;
    if (summary != null && summary.allFilteredOut) {
      message = _session.canLoadNextBatch
          ? '本批结果均已在本地或反馈记录中，可手动加载下一批继续查找。'
          : '已加载全部可用页，返回作品均已在本地或反馈记录中。';
    } else {
      message = '当前所选标签暂未找到可展示的新作，可调整标签后重试。';
    }

    return Card(
      key: discoveryEmptyResultCardKey,
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              message,
              style: theme.textTheme.bodySmall?.copyWith(color: muted),
            ),
            if (_session.canLoadNextBatch) ...[
              const SizedBox(height: 10),
              OutlinedButton.icon(
                key: discoveryLoadMoreButtonKey,
                onPressed: _loadingBatch
                    ? null
                    : () => unawaited(_loadNextBatch()),
                icon: const Icon(Icons.expand_more, size: 18),
                label: const Text('加载下一批'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildFooter(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurface.withValues(alpha: 0.72);

    if (_loadingBatch) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 14),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 8),
            Text(
              _loadingFreshBatch
                  ? '正在按所选标签查找…'
                  : (_session.hasResults ? '正在加载下一批…' : '正在重试所选标签…'),
              style: theme.textTheme.bodySmall?.copyWith(color: muted),
            ),
          ],
        ),
      );
    }

    if (_session.canLoadNextBatch) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Center(
          child: OutlinedButton.icon(
            key: discoveryLoadMoreButtonKey,
            onPressed: () => unawaited(_loadNextBatch()),
            icon: const Icon(Icons.expand_more, size: 18),
            label: const Text('加载下一批'),
          ),
        ),
      );
    }

    if (_session.reachedSessionCap) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Center(
          child: Text(
            '本次已发现 ${_session.picks.length} 本，已停止继续请求',
            style: theme.textTheme.bodySmall?.copyWith(color: muted),
          ),
        ),
      );
    }

    if (_session.isExhausted) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Center(
          child: Text(
            '已加载全部可用页，暂无更多新作',
            style: theme.textTheme.bodySmall?.copyWith(color: muted),
          ),
        ),
      );
    }

    return const SizedBox.shrink();
  }
}

class _DiscoveryPickCard extends StatelessWidget {
  final DiscoveryPick pick;
  final TagPreferenceProfile profile;
  final bool showListedDate;
  final bool isDetailEnriched;
  final int? resolvedPageCount;
  final bool reasonExpanded;
  final VoidCallback onToggleReason;
  final VoidCallback onOpen;
  final VoidCallback? onLongPress;
  final VoidCallback? onDismiss;
  final VoidCallback? onDislikeAndDismiss;

  const _DiscoveryPickCard({
    super.key,
    required this.pick,
    required this.profile,
    this.showListedDate = false,
    this.isDetailEnriched = false,
    this.resolvedPageCount,
    required this.reasonExpanded,
    required this.onToggleReason,
    required this.onOpen,
    this.onLongPress,
    this.onDismiss,
    this.onDislikeAndDismiss,
  });

  bool _hasVisibleContribution(double value) =>
      value.abs().toStringAsFixed(1) != '0.0';

  String _formatContributionValue(double value) {
    final formatted = value.abs().toStringAsFixed(1);
    return value >= 0 ? '+$formatted' : '-$formatted';
  }

  Widget _buildReasonDetails(
    BuildContext context,
    DiscoveryPick pick,
    TagPreferenceProfile profile,
  ) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final muted = cs.onSurface.withValues(alpha: 0.72);
    final tags = pick.matchedTags.take(5).toList(growable: false);
    final creators = pick.matchedCreators.take(5).toList(growable: false);
    final meta = pick.rankingMetadata;
    final classicCue = meta != null
        ? formatDiscoveryClassicTierCue(meta)
        : null;
    final favoriteFactor = meta?.favoriteQualityFactor;
    final hasFavoriteBoost = favoriteFactor != null && favoriteFactor > 1.005;
    final hasResolvedFavorites =
        meta != null &&
        meta.resolvedFavoriteCount != null &&
        meta.resolvedFavoriteCount! > 0;
    if (tags.isEmpty &&
        creators.isEmpty &&
        classicCue == null &&
        !hasFavoriteBoost &&
        !hasResolvedFavorites) {
      return Container(
        key: discoveryReasonDetailKey(pick.comic.id),
        margin: const EdgeInsets.only(top: 6),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        decoration: BoxDecoration(
          color: cs.surfaceContainerHighest.withValues(alpha: 0.5),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(
          '暂无直接命中的偏好标签（来自探索补充或详情待补全）',
          style: theme.textTheme.labelSmall?.copyWith(color: muted),
        ),
      );
    }
    final lines = <Widget>[];
    if (classicCue != null) {
      final promotedSuffix = (meta?.promotedAsDeep ?? false) ? '（跨时期提升）' : '';
      lines.add(
        Text(
          '往期经典：$classicCue$promotedSuffix',
          style: theme.textTheme.labelSmall?.copyWith(
            color: cs.secondary,
            fontWeight: FontWeight.w600,
          ),
        ),
      );
    }
    if (hasFavoriteBoost) {
      final favPrefix = hasResolvedFavorites
          ? '${meta.resolvedFavoriteCount} 收藏 · '
          : '';
      lines.add(
        Text(
          '热度加权：$favPrefix×${favoriteFactor.toStringAsFixed(2)}（按年份校准）',
          style: theme.textTheme.labelSmall?.copyWith(
            color: cs.tertiary,
            fontWeight: FontWeight.w600,
          ),
        ),
      );
    } else if (hasResolvedFavorites) {
      lines.add(
        Text(
          '收藏数：${meta.resolvedFavoriteCount}',
          style: theme.textTheme.labelSmall?.copyWith(color: muted),
        ),
      );
    }
    if (creators.isNotEmpty) {
      lines.add(
        Text(
          '关注画师加权：${creators.join('、')}',
          style: theme.textTheme.labelSmall?.copyWith(
            color: cs.primary,
            fontWeight: FontWeight.w600,
          ),
        ),
      );
    }
    for (final rawTag in tags) {
      final key = profile.tagKey(rawTag);
      final affinity = profile.tagAffinities[key];
      if (affinity == null) {
        lines.add(
          Text(
            rawTag,
            style: theme.textTheme.labelSmall?.copyWith(color: muted),
          ),
        );
        continue;
      }
      final sources = describeTagAffinitySources(affinity);
      final visibleSources = sources
          .where((s) => _hasVisibleContribution(s.value))
          .toList(growable: false);
      final String sourceText;
      if (visibleSources.isNotEmpty) {
        sourceText = visibleSources
            .map((s) => '${s.label} ${_formatContributionValue(s.value)}')
            .join(' · ');
      } else if (sources.isNotEmpty) {
        sourceText = sources.map((s) => s.label).join(' · ');
      } else if (_hasVisibleContribution(affinity.score)) {
        sourceText = '强度 ${_formatContributionValue(affinity.score)}';
      } else {
        sourceText = '弱相关';
      }
      lines.add(
        Text(
          '${affinity.displayTag}：$sourceText',
          style: theme.textTheme.labelSmall?.copyWith(color: muted),
        ),
      );
    }
    return Container(
      key: discoveryReasonDetailKey(pick.comic.id),
      width: double.infinity,
      margin: const EdgeInsets.only(top: 6),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: lines,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final comic = pick.comic;
    final resolvedPageCount = this.resolvedPageCount;
    final reason = formatDiscoveryMatchReason(
      pick.matchedTags,
      matchedCreators: pick.matchedCreators,
      profile: profile,
      detailEnriched: isDetailEnriched,
      rankingMetadata: pick.rankingMetadata,
    );
    final hasNoEnrichedMatch =
        isDetailEnriched &&
        pick.matchedTags.isEmpty &&
        pick.matchedCreators.isEmpty;
    final listedDateLabel = showListedDate
        ? _formatListedYearMonth(comic.listedDate)
        : null;
    final effectivePageCount = (comic.pageCount != null && comic.pageCount! > 0)
        ? comic.pageCount
        : ((resolvedPageCount != null && resolvedPageCount > 0)
              ? resolvedPageCount
              : null);
    final pageCountLabel = effectivePageCount != null
        ? '${effectivePageCount}P'
        : '页数待获取';
    final pageCountSemantic = effectivePageCount != null
        ? '$effectivePageCount 页'
        : '页数尚未获取';
    final reasonText = Semantics(
      button: true,
      hint: reasonExpanded ? '收起推荐理由明细' : '展开查看命中的偏好来源',
      child: InkWell(
        borderRadius: BorderRadius.circular(4),
        onTap: onToggleReason,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 1),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  reason,
                  key: discoveryReasonKey(comic.id),
                  maxLines: reasonExpanded ? 5 : (isDetailEnriched ? 3 : 2),
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: hasNoEnrichedMatch
                        ? cs.onSurface.withValues(alpha: 0.65)
                        : cs.primary,
                  ),
                ),
              ),
              const SizedBox(width: 4),
              Icon(
                reasonExpanded ? Icons.expand_less : Icons.expand_more,
                size: 14,
                color: hasNoEnrichedMatch
                    ? cs.onSurface.withValues(alpha: 0.55)
                    : cs.primary.withValues(alpha: 0.8),
              ),
            ],
          ),
        ),
      ),
    );
    final pageCountText = Text(
      pageCountLabel,
      key: discoveryPageCountKey(comic.id),
      semanticsLabel: pageCountSemantic,
      style: theme.textTheme.labelSmall?.copyWith(
        color: cs.onSurface.withValues(
          alpha: effectivePageCount != null ? 0.72 : 0.48,
        ),
      ),
    );

    return Card(
      key: discoveryItemKey(comic.id),
      margin: const EdgeInsets.only(bottom: 8),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onOpen,
        onLongPress: onLongPress,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _buildCover(context, comic),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    CcText(
                      comic.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 2,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        reasonText,
                        pageCountText,
                        if (listedDateLabel != null)
                          Text(
                            '网站标注 $listedDateLabel',
                            key: discoveryListedDateKey(comic.id),
                            semanticsLabel: '网站标注日期 $listedDateLabel',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: cs.onSurface.withValues(alpha: 0.65),
                            ),
                          ),
                      ],
                    ),
                    if (reasonExpanded)
                      _buildReasonDetails(context, pick, profile),
                  ],
                ),
              ),
              if (onDislikeAndDismiss != null || onDismiss != null)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (onDislikeAndDismiss != null)
                      IconButton(
                        key: discoveryDislikeDismissKey(comic.id),
                        tooltip: '不感兴趣 / 屏蔽标签',
                        icon: Icon(
                          Icons.thumb_down_off_alt_outlined,
                          size: 18,
                          color: cs.onSurface.withValues(alpha: 0.55),
                        ),
                        constraints: const BoxConstraints(
                          minWidth: 36,
                          minHeight: 36,
                        ),
                        padding: EdgeInsets.zero,
                        visualDensity: VisualDensity.compact,
                        onPressed: onDislikeAndDismiss,
                      ),
                    if (onDismiss != null)
                      IconButton(
                        key: discoveryDismissKey(comic.id),
                        tooltip: '忽略',
                        icon: Icon(
                          Icons.visibility_off_outlined,
                          size: 18,
                          color: cs.onSurface.withValues(alpha: 0.55),
                        ),
                        constraints: const BoxConstraints(
                          minWidth: 36,
                          minHeight: 36,
                        ),
                        padding: EdgeInsets.zero,
                        visualDensity: VisualDensity.compact,
                        onPressed: onDismiss,
                      ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCover(BuildContext context, ComicSimple comic) {
    const double width = 66;
    const double height = 88;
    final cs = Theme.of(context).colorScheme;
    final coverUrl = comic.cover.trim();
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: SizedBox(
        width: width,
        height: height,
        child: coverUrl.isEmpty
            ? DecoratedBox(
                decoration: BoxDecoration(
                  color: cs.onSurface.withValues(alpha: 0.08),
                ),
                child: Icon(
                  Icons.menu_book_outlined,
                  size: 24,
                  color: cs.onSurface.withValues(alpha: 0.45),
                ),
              )
            : ComicImage(
                url: coverUrl,
                width: width,
                height: height,
                resizeToDisplay: true,
                enableLongPressMenu: false,
                cancelWhenInactive: true,
              ),
      ),
    );
  }
}
