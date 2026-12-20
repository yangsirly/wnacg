// Opt-in tag discovery screen for wnacg Lab (`发现新作`).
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

import 'package:flutter/material.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/login_state.dart' as login_config;
import 'package:wnacg/screens/comic_info_screen.dart';
import 'package:wnacg/screens/components/images.dart';

import '../share/reading_list_codec.dart';
import '../share/reading_lists_screen.dart';
import 'discovery_mixer.dart';
import 'discovery_session.dart';
import 'discovery_state_store.dart';
import 'recommend_controller.dart';
import 'tag_engine.dart';
import 'wide_discovery_session.dart';
import 'recommend_stats.dart';

const Key discoveryStatsMenuKey = Key('RECOMMEND_DISCOVERY_STATS_MENU');
const Key discoveryStatsEnabledKey = Key('RECOMMEND_DISCOVERY_STATS_ENABLED');
const Key discoveryStatsDialogKey = Key('RECOMMEND_DISCOVERY_STATS_DIALOG');

enum _RecommendStatsMenuAction { enable, view, reset, disable }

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
const Key wideDiscoveryPoolCountKey = Key(
  'RECOMMEND_WIDE_DISCOVERY_POOL_COUNT',
);
const Key wideDiscoveryPoolToggleKey = Key(
  'RECOMMEND_WIDE_DISCOVERY_POOL_TOGGLE',
);
const Key wideDiscoveryPoolListKey = Key(
  'RECOMMEND_WIDE_DISCOVERY_POOL_LIST',
);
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

Key discoveryTagChipKey(String tag) => Key('RECOMMEND_DISCOVERY_CHIP_$tag');

Key discoveryRetryTagKey(String tag) =>
    Key('RECOMMEND_DISCOVERY_RETRY_TAG_$tag');

Key discoveryItemKey(int comicId) => Key('RECOMMEND_DISCOVERY_ITEM_$comicId');

Key discoveryReasonKey(int comicId) =>
    Key('RECOMMEND_DISCOVERY_REASON_$comicId');

Key discoveryListedDateKey(int comicId) =>
    Key('RECOMMEND_DISCOVERY_LISTED_DATE_$comicId');

Key discoveryDismissKey(int comicId) =>
    Key('RECOMMEND_DISCOVERY_DISMISS_$comicId');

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

/// Optional on-demand discovery flow that queries explicit site tag pages for a
/// user-edited subset (up to 3) of positive local preference tags.
class RecommendDiscoveryScreen extends StatefulWidget {
  final TagRecommendController controller;
  final DiscoveryTagPageLoader? _tagPageLoaderForTest;
  final void Function(BuildContext context, ComicSimple comic)?
  _onOpenComicForTest;
  final String Function()? _currentSiteOriginForTest;
  final RecommendStats? _statsForTest;
  final DiscoveryStateStore? _stateStoreForTest;

  const RecommendDiscoveryScreen({
    super.key,
    required this.controller,
    @visibleForTesting DiscoveryTagPageLoader? tagPageLoaderForTest,
    @visibleForTesting
    void Function(BuildContext context, ComicSimple comic)? onOpenComicForTest,
    @visibleForTesting String Function()? currentSiteOriginForTest,
    @visibleForTesting RecommendStats? statsForTest,
    @visibleForTesting DiscoveryStateStore? stateStoreForTest,
  }) : _tagPageLoaderForTest = tagPageLoaderForTest,
       _onOpenComicForTest = onOpenComicForTest,
       _currentSiteOriginForTest = currentSiteOriginForTest,
       _statsForTest = statsForTest,
       _stateStoreForTest = stateStoreForTest;

  @override
  State<RecommendDiscoveryScreen> createState() =>
      _RecommendDiscoveryScreenState();
}

class _RecommendDiscoveryScreenState extends State<RecommendDiscoveryScreen> {
  late final RecommendStats _stats;
  late final DiscoveryStateStore _stateStore;
  DiscoveryPersistentState _discoveryState = DiscoveryPersistentState.empty;
  final Set<int> _sessionSelectedIds = <int>{};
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
  List<String> _candidateTags = const <String>[];
  List<String> _selectedTags = const <String>[];
  String _selectionStyleId = '';
  bool _selectionManuallyEdited = false;
  final Map<String, List<String>> _manualSelectionsByStyle =
      <String, List<String>>{};
  DiscoverySessionState _session = DiscoverySessionState.empty;
  String? _resetNotice;

  // 综合发现 mode state. The session instance is recreated per site/style/
  // profile and is only advanced by explicit user actions.
  bool _wideMode = false;
  int _wideEpoch = 0;
  bool _wideLoading = false;
  bool _wideScanning = false;
  WideDiscoveryScanProgress? _wideScanProgress;
  bool _wideAttempted = false;
  bool _wideTagsExpanded = false;
  String _activeStyleId = '';
  int _activeStyleEpoch = 0;
  String _wideSessionKey = '';
  String? _wideResetNotice;
  WideDiscoverySession? _wideSession;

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
    _stats = widget._statsForTest ?? RecommendStats();
    _stateStore = widget._stateStoreForTest ?? DiscoveryStateStore();
    _currentSiteOrigin = _safeReadSiteOrigin();
    _syncRecommendStatsScope();
    _lastLoggedIn = _safeIsLoggedIn();
    _activeStyleId = widget.controller.activeStyleId;
    _activeStyleEpoch = widget.controller.styleEpoch;
    widget.controller.addListener(_onControllerChanged);
    host_config.hostEvent.subscribe(_onHostChanged);
    login_config.loginEvent.subscribe(_onLoginChanged);
    _syncFromController(initial: true);
    unawaited(_loadDiscoveryState());
    if (!widget.controller.isOptInLoaded ||
        (widget.controller.isEnabled &&
            widget.controller.snapshot.ranking == null)) {
      unawaited(_ensureLocalProfileReady());
    }
  }

  Future<void> _loadDiscoveryState() async {
    try {
      final loaded = await _stateStore.load();
      if (!mounted) {
        return;
      }
      setState(() {
        _discoveryState = loaded;
        final excludedIds = _effectiveExcludedIds(widget.controller.snapshot);
        _session = _session.withoutExcludedIds(excludedIds);
        _wideSession?.hideKnown(excludedIds);
      });
    } catch (_) {
      // Missing/uninitialized local KV stays graceful without blocking UI.
    }
  }

  Set<int> _effectiveExcludedIds(RecommendViewSnapshot snap) {
    final base = collectKnownExcludedWorkIds(snap);
    if (_discoveryState.dismissedIds.isEmpty && _sessionSelectedIds.isEmpty) {
      return base;
    }
    return <int>{
      for (final id in base)
        if (!_sessionSelectedIds.contains(id)) id,
      for (final id in _discoveryState.dismissedIds)
        if (!_sessionSelectedIds.contains(id)) id,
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
          .then((next) {
            if (!mounted) {
              return;
            }
            _discoveryState = next;
          })
          .catchError((_) {}),
    );
  }

  void _dismissPick(ComicSimple comic) {
    final id = comic.id;
    if (id <= 0 || !mounted) {
      return;
    }
    setState(() {
      _sessionSelectedIds.remove(id);
      _discoveryState = _discoveryState.withDismissed(<int>[id]);
      _session = _session.withoutExcludedIds(<int>{id});
      _wideSession?.hideKnown(<int>{id});
    });
    unawaited(
      _stateStore
          .dismiss(<int>[id])
          .then((next) {
            if (!mounted) {
              return;
            }
            _discoveryState = next;
          })
          .catchError((_) {}),
    );
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(
      SnackBar(
        content: const Text('已忽略该作品，后续发现中将尽量隐藏'),
        action: SnackBarAction(
          label: '撤销',
          onPressed: () {
            if (!mounted) {
              return;
            }
            setState(() {
              _discoveryState = _discoveryState.withoutDismissed(<int>[id]);
            });
            unawaited(
              _stateStore
                  .undismiss(<int>[id])
                  .then((next) {
                    if (!mounted) {
                      return;
                    }
                    _discoveryState = next;
                  })
                  .catchError((_) {}),
            );
          },
        ),
      ),
    );
  }

  @override
  void didUpdateWidget(covariant RecommendDiscoveryScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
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
    _requestEpoch++;
    _profileLoadSeq++;
    _wideEpoch++;
    widget.controller.removeListener(_onControllerChanged);
    host_config.hostEvent.unsubscribe(_onHostChanged);
    login_config.loginEvent.unsubscribe(_onLoginChanged);
    if (widget._statsForTest == null) {
      _stats.dispose();
    }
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

  void _onLoginChanged(_) {
    if (!mounted) {
      return;
    }
    _syncRecommendStatsScope();
    final nowLoggedIn = _safeIsLoggedIn();
    final wasLoggedIn = _lastLoggedIn;
    _lastLoggedIn = nowLoggedIn;
    if (!wasLoggedIn || nowLoggedIn) {
      return;
    }
    final hadWork =
        _loadingBatch || _session.hasSearched || _session.hasResults;
    final hadWideWork = _wideHasWork();
    setState(() {
      _invalidateSession(
        notice: hadWork ? '已退出登录，已清空旧结果，请重新查找' : null,
        wideNotice: hadWideWork ? '已退出登录，已清空旧结果，请重新查找' : null,
      );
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

  void _resetWideSession({String? notice, bool clearNotice = false}) {
    final hadWork = _wideHasWork();
    _wideEpoch++;
    _wideSession = null;
    _wideSessionKey = '';
    _wideLoading = false;
    _wideScanning = false;
    _wideScanProgress = null;
    _wideAttempted = false;
    _wideTagsExpanded = false;
    if (clearNotice) {
      _wideResetNotice = null;
    } else if (hadWork) {
      _wideResetNotice =
          notice ?? '上下文已变化，已清空综合发现结果，请重新查找';
    }
  }

  void _invalidateSession({
    String? notice,
    String? wideNotice,
    bool clearNotice = false,
  }) {
    _requestEpoch++;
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

  void _onHostChanged(_) {
    if (!mounted) {
      return;
    }
    final nextOrigin = _safeReadSiteOrigin();
    if (nextOrigin == _currentSiteOrigin) {
      return;
    }
    _currentSiteOrigin = nextOrigin;
    _syncRecommendStatsScope();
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
    setState(() {
      _syncFromController(initial: false);
    });
  }

  void _syncFromController({required bool initial}) {
    final snap = widget.controller.snapshot;
    final nextFp = buildDiscoveryProfileFingerprint(snap);
    final nextStyleId = widget.controller.activeStyleId;
    final nextStyleEpoch = widget.controller.styleEpoch;
    var styleContextChanged = false;
    if (nextStyleId != _activeStyleId ||
        nextStyleEpoch != _activeStyleEpoch) {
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
      // tags, selected chips, results, and scroll position; only prune known
      // work IDs. The wide session is owned per profile, so it resets.
      _resetWideSession(
        notice: _wideHasWork()
            ? '阅读偏好已更新，已清空综合发现结果，请重新查找'
            : null,
      );
      _applySafeProfileRefresh(
        profile,
        nextFp: nextFp,
        nextExcludedKey: nextExcludedKey,
      );
    }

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

    final loader =
        widget._tagPageLoaderForTest ?? _defaultDiscoveryTagPageLoader;
    final outcomes = await fetchDiscoveryTagBatch(requests, loader);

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
      // results and apply this batch with the freshest profile. The wide
      // session is reset because it is owned per profile.
      _resetWideSession(
        notice: _wideHasWork()
            ? '阅读偏好已更新，已清空综合发现结果，请重新查找'
            : null,
      );
      _applySafeProfileRefresh(
        profileAfter,
        nextFp: fpAfter,
        nextExcludedKey: excludedAfter,
      );
    }

    final excludedIds = _effectiveExcludedIds(snapAfter);
    final baseSession = _session.withoutExcludedIds(excludedIds);
    final nextSession = applyDiscoveryBatchOutcomes(
      current: baseSession,
      profile: profileAfter,
      excludedIds: excludedIds,
      requestedTags: requestedTags,
      outcomes: outcomes,
      isFreshSearch: isFreshSearch,
    );
    final previousPickIds = <int>{
      for (final pick in baseSession.picks) pick.comic.id,
    };
    final newlyAddedPicks = nextSession.picks
        .where((pick) => !previousPickIds.contains(pick.comic.id))
        .toList(growable: false);
    _recordStatsExposure(newlyAddedPicks, generation: statsGeneration);
    _persistSeenIds(newlyAddedPicks.map((pick) => pick.comic.id));

    setState(() {
      _loadingBatch = false;
      _loadingFreshBatch = false;
      _inFlightTags = const <String>[];
      _session = nextSession;
    });
  }

  void _setWideMode(bool wide) {
    if (_wideMode == wide) {
      return;
    }
    if (!wide && _wideLoading) {
      // Switching away cancels the in-flight wide load; no implicit fetch is
      // started for either mode.
      _resetWideSession(clearNotice: true);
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
    final key = _wideContextKey(
      origin: origin,
      styleId: styleId,
      styleEpoch: styleEpoch,
      fingerprint: fingerprint,
    );
    final existing = _wideSession;
    if (existing != null && _wideSessionKey == key) {
      return existing;
    }
    final hadWork =
        existing != null &&
        (_wideLoading ||
            _wideAttempted ||
            existing.picks.isNotEmpty ||
            existing.failedCount > 0);
    _wideEpoch++;
    _wideLoading = false;
    _wideAttempted = false;
    _wideTagsExpanded = false;
    final session = WideDiscoverySession(profile: profile, seed: 0);
    _wideSession = session;
    _wideSessionKey = key;
    if (hadWork) {
      _wideResetNotice ??= '上下文已变化，已清空综合发现结果，请重新查找';
    }
    return session;
  }

  Future<void> _loadWide({required bool retryOnly}) async {
    if (_wideLoading) {
      return;
    }
    final controller = widget.controller;
    final snapBefore = controller.snapshot;
    final profile = snapBefore.ranking?.profile;
    if (!snapBefore.isEnabled || profile == null) {
      return;
    }
    final originBefore = _safeReadSiteOrigin();
    final styleBefore = controller.activeStyleId;
    final styleEpochBefore = controller.styleEpoch;
    final fpBefore = buildDiscoveryProfileFingerprint(snapBefore);
    _currentSiteOrigin = originBefore;
    final session = _wideSessionFor(profile, snapBefore);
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
    final statsGeneration = _recommendStats.generation;
    final previousPickIds = <int>{
      for (final pick in session.picks) pick.comic.id,
    };
    final epoch = ++_wideEpoch;
    final excludedIds = _effectiveExcludedIds(snapBefore);
    final priorSeenIds = Set<int>.of(_discoveryState.seenIds);
    final explicitlySelectedIds = Set<int>.of(_sessionSelectedIds);
    setState(() {
      _wideLoading = true;
      _wideResetNotice = null;
    });

    bool isCurrent() {
      if (!mounted ||
          epoch != _wideEpoch ||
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
    }

    final loader =
        widget._tagPageLoaderForTest ?? _defaultDiscoveryTagPageLoader;
    try {
      await session.load(
        loader,
        excludedIds: excludedIds,
        isCurrent: isCurrent,
        retryOnly: retryOnly,
        priorSeenIds: priorSeenIds,
        explicitlySelectedIds: explicitlySelectedIds,
      );
    } catch (_) {
      // Loader/session failures stay in the local session state; retry stays
      // explicit and no automatic request is issued.
    }
    if (!mounted || epoch != _wideEpoch) {
      return;
    }
    if (!isCurrent()) {
      setState(() {
        if (_wideMode) {
          _resetWideSession(clearNotice: true);
          _wideResetNotice = '上下文已变化，已清空综合发现结果，请重新查找';
        } else {
          _wideLoading = false;
        }
      });
      return;
    }
    final newlyAddedPicks = session.picks
        .where((pick) => !previousPickIds.contains(pick.comic.id))
        .toList(growable: false);
    _recordStatsExposure(newlyAddedPicks, generation: statsGeneration);
    _persistSeenIds(newlyAddedPicks.map((pick) => pick.comic.id));
    setState(() {
      _wideLoading = false;
      _wideScanning = false;
      _wideAttempted = true;
      _wideResetNotice = null;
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
    if (_wideLoading) {
      return;
    }
    final controller = widget.controller;
    final snapBefore = controller.snapshot;
    final profile = snapBefore.ranking?.profile;
    if (!snapBefore.isEnabled || profile == null) {
      return;
    }
    final originBefore = _safeReadSiteOrigin();
    final styleBefore = controller.activeStyleId;
    final styleEpochBefore = controller.styleEpoch;
    final fpBefore = buildDiscoveryProfileFingerprint(snapBefore);
    _currentSiteOrigin = originBefore;
    final session = _wideSessionFor(profile, snapBefore);
    if (session.tags.isEmpty || !session.hasMore) {
      return;
    }
    final statsGeneration = _recommendStats.generation;
    var previousPickIds = <int>{
      for (final pick in session.picks) pick.comic.id,
    };
    final epoch = ++_wideEpoch;
    final excludedIds = _effectiveExcludedIds(snapBefore);
    final priorSeenIds = Set<int>.of(_discoveryState.seenIds);
    final explicitlySelectedIds = Set<int>.of(_sessionSelectedIds);
    setState(() {
      _wideLoading = true;
      _wideScanning = true;
      _wideScanProgress = null;
      _wideResetNotice = null;
    });

    bool isCurrent() {
      if (!mounted ||
          epoch != _wideEpoch ||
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
    }

    final loader =
        widget._tagPageLoaderForTest ?? _defaultDiscoveryTagPageLoader;
    final delay = widget._tagPageLoaderForTest == null
        ? defaultWideQualityScanRequestDelay
        : Duration.zero;
    WideDiscoveryScanProgress? finalProgress;
    String? scanFailureNotice;
    try {
      finalProgress = await session.runBudgetedScan(
        loader,
        excludedIds: excludedIds,
        isCurrent: isCurrent,
        maxRequests: defaultWideQualityScanRequestBudget,
        requestDelay: delay,
        priorSeenIds: priorSeenIds,
        explicitlySelectedIds: explicitlySelectedIds,
        onProgress: (progress) {
          if (!mounted || epoch != _wideEpoch || !isCurrent()) {
            return;
          }
          final newlyAdded = session.picks
              .where((pick) => !previousPickIds.contains(pick.comic.id))
              .toList(growable: false);
          _recordStatsExposure(newlyAdded, generation: statsGeneration);
          _persistSeenIds(newlyAdded.map((pick) => pick.comic.id));
          previousPickIds = <int>{
            for (final pick in session.picks) pick.comic.id,
          };
          setState(() {
            _wideScanProgress = progress;
            _wideAttempted = true;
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
      setState(() {
        if (_wideMode) {
          _resetWideSession(clearNotice: true);
          _wideResetNotice = '上下文已变化，已清空综合发现结果，请重新查找';
        } else {
          _wideLoading = false;
          _wideScanning = false;
        }
      });
      return;
    }
    final newlyAdded = session.picks
        .where((pick) => !previousPickIds.contains(pick.comic.id))
        .toList(growable: false);
    _recordStatsExposure(newlyAdded, generation: statsGeneration);
    _persistSeenIds(newlyAdded.map((pick) => pick.comic.id));
    final notice = scanFailureNotice ?? _formatScanStopNotice(finalProgress);
    setState(() {
      _wideLoading = false;
      _wideScanning = false;
      _wideAttempted = true;
      _wideScanProgress = finalProgress ?? _wideScanProgress;
      _wideResetNotice = notice;
    });
  }

  String? _formatScanStopNotice(WideDiscoveryScanProgress? progress) {
    if (progress == null) {
      return null;
    }
    if (progress.rateLimited) {
      return progress.lastErrorMessage ?? '触发上游限流，已暂停深度查找并保留已获取结果';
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
            Text('打开推荐：${stats.openings}（${_formatStatsRatio(stats.openingRatio)}）'),
            Text('确认收藏：${stats.favorites}（${_formatStatsRatio(stats.favoriteRatio)}）'),
            Text('确认读完：${stats.completions}（${_formatStatsRatio(stats.completionRatio)}）'),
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
      _sessionSelectedIds.add(comic.id);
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
          .push(MaterialPageRoute<void>(
            builder: (_) => ComicInfoScreen(
              comic,
              recommendationAttribution: attribution,
            ),
          ))
          .whenComplete(() {
            attribution?.close();
            _openingComic = false;
          }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final snap = widget.controller.snapshot;
    return Scaffold(
      appBar: AppBar(
        title: const Text('发现新作'),
        actions: [_buildStatsMenu(context)],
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

    final showFooter = _session.hasResults || _loadingBatch;
    final totalCount =
        headerWidgets.length + _session.picks.length + (showFooter ? 1 : 0);

    return ListView.builder(
      key: discoveryListKey,
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
      itemCount: totalCount,
      itemBuilder: (context, index) {
        if (index < headerWidgets.length) {
          return headerWidgets[index];
        }
        final pickIndex = index - headerWidgets.length;
        if (pickIndex < _session.picks.length) {
          final pick = _session.picks[pickIndex];
          return _DiscoveryPickCard(
            pick: pick,
            profile: profile,
            onOpen: () => _openComic(pick.comic),
            onDismiss: () => _dismissPick(pick.comic),
          );
        }
        return _buildFooter(context);
      },
    );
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
                  '请先开启本地阅读偏好，再按已选标签主动查找新作。关闭状态下不会发起任何请求。',
                  style: theme.textTheme.bodySmall?.copyWith(color: muted),
                ),
                if (Navigator.canPop(context)) ...[
                  const SizedBox(height: 12),
                  OutlinedButton(
                    onPressed: () =>
                        unawaited(Navigator.of(context).maybePop()),
                    child: const Text('返回'),
                  ),
                ],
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
                  '当前没有正向偏好标签。可先在阅读偏好中标记喜欢、导入标签或关联本地带标签作品后再试。',
                  style: theme.textTheme.bodySmall?.copyWith(color: muted),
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

  Widget _buildWideBody(
    BuildContext context,
    RecommendViewSnapshot snap,
    TagPreferenceProfile profile,
  ) {
    final session = _wideSessionFor(profile, snap);
    final picks = session.picks;
    final deeperIds = session.deeperIds;
    final deeperVisible = picks
        .where((pick) => deeperIds.contains(pick.comic.id))
        .length;
    final headerWidgets = <Widget>[
      _buildModeSelector(context),
      _buildWideControlCard(context, session),
      if (_wideResetNotice != null)
        _buildNoticeBanner(
          context,
          _wideResetNotice!,
          key: wideDiscoveryNoticeBannerKey,
        ),
      if (session.failedCount > 0 && session.hasMore)
        _buildWideFailureBanner(context, session),
      if (picks.isNotEmpty) _buildWideResultsHeader(context, picks),
      if (picks.isNotEmpty && deeperVisible > 0)
        _buildWideDeeperNotice(context, deeperVisible),
      if (picks.isEmpty &&
          _wideAttempted &&
          !_wideLoading &&
          session.failedCount == 0)
        _buildWideEmptyResultCard(context, session),
    ];
    final showFooter =
        _wideAttempted || (_wideLoading && picks.isNotEmpty);
    final totalCount =
        headerWidgets.length + picks.length + (showFooter ? 1 : 0);

    return ListView.builder(
      key: discoveryListKey,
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
            pick: pick,
            profile: profile,
            showListedDate: true,
            onOpen: () => _openComic(pick.comic),
            onDismiss: () => _dismissPick(pick.comic),
          );
        }
        return _buildWideFooter(context, session);
      },
    );
  }

  Widget _buildWideControlCard(
    BuildContext context,
    WideDiscoverySession session,
  ) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final muted = cs.onSurface.withValues(alpha: 0.72);
    final siteLabel = _formatSiteLabel(_currentSiteOrigin);
    final tags = session.tags;
    final canQuery = tags.isNotEmpty && !_wideLoading;
    final showInitial = !_wideAttempted;

    return Card(
      key: wideDiscoveryControlCardKey,
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '综合发现',
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '在你点击下方按钮时，每批最多向当前站点（$siteLabel）发送 3 次标签查询，仅使用正向标签池中的标签，不会自动请求。',
              key: wideDiscoveryDisclosureTextKey,
              style: theme.textTheme.bodySmall?.copyWith(
                color: muted,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  '正向标签池共 ${tags.length} 个',
                  key: wideDiscoveryPoolCountKey,
                  style: theme.textTheme.bodySmall?.copyWith(color: muted),
                ),
                if (tags.isNotEmpty)
                  TextButton(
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
                    child: Text(_wideTagsExpanded ? '收起标签池' : '展开查看标签'),
                  ),
              ],
            ),
            if (tags.isNotEmpty && _wideTagsExpanded) ...[
              const SizedBox(height: 4),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 112),
                child: SingleChildScrollView(
                  child: Text(
                    tags.join('、'),
                    key: wideDiscoveryPoolListKey,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: muted,
                      height: 1.4,
                    ),
                  ),
                ),
              ),
            ],
            const SizedBox(height: 10),
            if (_wideScanning)
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  const SizedBox(
                    width: 15,
                    height: 15,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  Text(
                    _wideScanProgress == null
                        ? '正在顺序深度查找…（最多 $defaultWideQualityScanRequestBudget 次请求，停留本页时运行）'
                        : '已请求 ${_wideScanProgress!.requestsUsed}/${_wideScanProgress!.maxRequests} 次，停留本页时继续',
                    key: wideDiscoveryScanProgressKey,
                    style: theme.textTheme.bodySmall?.copyWith(color: muted),
                  ),
                  OutlinedButton.icon(
                    key: wideDiscoveryStopScanButtonKey,
                    style: OutlinedButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: _cancelWideScan,
                    icon: const Icon(Icons.stop, size: 18),
                    label: const Text('停止'),
                  ),
                ],
              )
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
            else
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (session.hasMore)
                    OutlinedButton.icon(
                      key: wideDiscoveryNextButtonKey,
                      style: OutlinedButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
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
                    ),
                  if (session.hasMore)
                    OutlinedButton.icon(
                      key: wideDiscoveryQualityScanButtonKey,
                      style: OutlinedButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      onPressed: canQuery
                          ? () => unawaited(_runWideQualityScan())
                          : null,
                      icon: const Icon(Icons.travel_explore, size: 18),
                      label: const Text('深度查找'),
                    ),
                  if (session.failedCount > 0 && session.hasMore)
                    OutlinedButton.icon(
                      key: wideDiscoveryRetryButtonKey,
                      style: OutlinedButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      onPressed: canQuery
                          ? () => unawaited(_loadWide(retryOnly: true))
                          : null,
                      icon: const Icon(Icons.refresh, size: 18),
                      label: const Text('重试'),
                    ),
                ],
              ),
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
    return Card(
      key: wideDiscoveryFailureBannerKey,
      margin: const EdgeInsets.only(bottom: 10),
      color: cs.error.withValues(alpha: 0.09),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Text(
          '有 ${session.failedCount} 次标签查询失败，已获取的结果会保留。可点击「重试」再次尝试。',
          style: theme.textTheme.bodySmall?.copyWith(color: cs.error),
        ),
      ),
    );
  }

  Widget _buildWideResultsHeader(
    BuildContext context,
    List<DiscoveryPick> picks,
  ) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurface.withValues(alpha: 0.72);
    return Padding(
      key: wideDiscoveryResultsHeaderKey,
      padding: const EdgeInsets.fromLTRB(4, 2, 4, 8),
      child: Wrap(
        spacing: 8,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            '已显示 ${picks.length} 本未看过作品',
            style: theme.textTheme.bodySmall?.copyWith(color: muted),
          ),
          _buildShareCopyButton(
            context,
            picks,
            key: wideDiscoveryShareCopyButtonKey,
          ),
        ],
      ),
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
                  (pick) => SharedWork(
                    id: pick.comic.id,
                    title: pick.comic.title,
                  ),
                ),
              ),
            ),
      child: const Text('复制分享'),
    );
  }

  Widget _buildWideDeeperNotice(BuildContext context, int visibleCount) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return Card(
      key: wideDiscoveryDeeperNoticeKey,
      margin: const EdgeInsets.only(bottom: 10),
      color: cs.secondaryContainer.withValues(alpha: 0.4),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Text(
          '其中 $visibleCount 本来自标签列表的后续页。',
          style: theme.textTheme.bodySmall?.copyWith(
            color: cs.onSecondaryContainer,
          ),
        ),
      ),
    );
  }

  Widget _buildWideEmptyResultCard(
    BuildContext context,
    WideDiscoverySession session,
  ) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurface.withValues(alpha: 0.72);
    return Card(
      key: wideDiscoveryEmptyResultKey,
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Text(
          session.hasMore
              ? '本批暂未发现未看过的新作，可按需点击「下一批」继续查找。'
              : '暂未发现未看过的新作。',
          style: theme.textTheme.bodySmall?.copyWith(color: muted),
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
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurface.withValues(alpha: 0.72);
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
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 2, 4, 8),
      child: Wrap(
        spacing: 8,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            '已发现 ${picks.length} 本新作$extraNote',
            style: theme.textTheme.bodySmall?.copyWith(color: muted),
          ),
          _buildShareCopyButton(
            context,
            picks,
            key: discoveryShareCopyButtonKey,
          ),
        ],
      ),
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
  final VoidCallback onOpen;
  final VoidCallback? onDismiss;

  const _DiscoveryPickCard({
    required this.pick,
    required this.profile,
    this.showListedDate = false,
    required this.onOpen,
    this.onDismiss,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final comic = pick.comic;
    final reason = formatDiscoveryMatchReason(
      pick.matchedTags,
      profile: profile,
    );
    final listedDateLabel = showListedDate
        ? _formatListedYearMonth(comic.listedDate)
        : null;
    final reasonText = Text(
      reason,
      key: discoveryReasonKey(comic.id),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: theme.textTheme.bodySmall?.copyWith(
        color: cs.primary,
      ),
    );

    return Card(
      key: discoveryItemKey(comic.id),
      margin: const EdgeInsets.only(bottom: 8),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onOpen,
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
                    if (listedDateLabel != null)
                      Wrap(
                        spacing: 8,
                        runSpacing: 2,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          reasonText,
                          Text(
                            '网站标注 $listedDateLabel',
                            key: discoveryListedDateKey(comic.id),
                            semanticsLabel: '网站标注日期 $listedDateLabel',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: cs.onSurface.withValues(alpha: 0.65),
                            ),
                          ),
                        ],
                      )
                    else
                      reasonText,
                  ],
                ),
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
