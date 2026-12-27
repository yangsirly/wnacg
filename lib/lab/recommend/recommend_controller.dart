import 'dart:async';
import 'dart:io' show HandshakeException, HttpException, SocketException;

import 'package:flutter/material.dart';
import 'package:http/http.dart' show ClientException;
import 'package:sqflite/sqflite.dart' show Database, DatabaseException;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart' as storage;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/lab/shelf/shelf_models.dart';

import '../discover/discover_matcher.dart' show discoverMatcherProvider;
import 'comic_tag_cache.dart';
import 'discovery_state_store.dart';
import 'folder_analysis_task.dart';
import 'folder_tag_checkpoint.dart';
import 'recommend_models.dart';
import 'recommend_repository.dart';
import 'recommend_request_governor.dart';
import 'recommend_store.dart';
import 'tag_engine.dart';
import 'whole_folder_scan.dart';

export 'folder_analysis_task.dart'
    show
        RecommendFolderNotLoggedInException,
        RecommendFolderSessionChangedException;

/// Immutable view snapshot rendered by [RecommendScreen].
class RecommendViewSnapshot {
  final RecommendStoredState stored;
  final RecommendLocalDataset? dataset;
  final TagRankingResult? ranking;
  final List<RecommendRankedEntry> rankedItems;
  final int activeFolderMatchedCount;
  final int totalFolderMissingTagCount;
  final RecommendStorageException? storageIssue;

  const RecommendViewSnapshot({
    required this.stored,
    required this.dataset,
    required this.ranking,
    required this.rankedItems,
    required this.activeFolderMatchedCount,
    required this.totalFolderMissingTagCount,
    required this.storageIssue,
  });

  bool get isEnabled => stored.enabled;

  static const RecommendViewSnapshot disabledEmpty = RecommendViewSnapshot(
    stored: RecommendStoredState.disabledEmpty,
    dataset: null,
    ranking: null,
    rankedItems: <RecommendRankedEntry>[],
    activeFolderMatchedCount: 0,
    totalFolderMissingTagCount: 0,
    storageIssue: null,
  );
}

/// Shared singleton controller coordinating the opt-in local reading preference
/// experiment (`EXP-04` + minimal `EXP-05`).
///
/// Guarantees:
/// - Default OFF: never queries `view_log`, `downloads`, or `ShelfMarkerStore`
///   until `enabled == true`.
/// - Zero background timers, zero silent network requests, zero silent
///   pagination.
/// - Automatically invalidates its in-memory cache if the underlying storage
///   database instance changes (e.g. across tests or storage re-init).
final TagRecommendController labTagRecommendController =
    TagRecommendController();

const String _defaultStyleId = 'default';
const int _maxStyleCount = 12;
const int _maxStyleNameCodePoints = 24;
const Duration _productionTagFetchDelay = Duration(milliseconds: 250);

/// Default engine used by [TagRecommendController].
///
/// Retains the full stored priority-tag order (up to
/// [maxRecommendOrderedTags]) and full whole-folder capacity (up to
/// [maxWholeFolderWorks]) instead of the pure engine's smaller defaults.
/// Each discovery batch still selects at most three tags independently.
const TagRecommendationEngine _defaultControllerEngine =
    TagRecommendationEngine(
      config: TagEngineConfig(
        maxOrderedTags: maxRecommendOrderedTags,
        maxFolderWorks: maxWholeFolderWorks,
      ),
    );

/// Reuses the bundled, lazily loaded T2S converter and its bounded cache.
/// A missing dictionary falls back to the original whitespace/case matcher.
Future<TagCanonicalizer> _loadRecommendTagCanonicalizer() async {
  final matcher = await discoverMatcherProvider.ensureLoaded();
  return matcher.normalizeFolded;
}

class TagRecommendController extends ChangeNotifier {
  late RecommendStore _store;
  RecommendLocalDataSource _localDataSource;
  OfficialFolderSource _folderSource;
  final TagRecommendationEngine _initialEngine;
  TagRecommendationEngine _engine;
  final Future<TagCanonicalizer> Function()? _tagCanonicalizerLoader;
  final Future<List<String>> Function(int id)? _folderTagLoader;
  final FolderTagCheckpointStore? _folderCheckpointStore;
  final FolderAnalysisTaskStore? _folderTaskStore;
  final ComicTagCache? _tagCache;
  final DiscoveryStateStore? _discoveryStateStore;
  final RecommendRequestGovernor? _requestGovernor;
  final Duration _retryBaseDelay;
  final Duration _rateLimitAutoRetryBaseDelay;
  final int _maxRateLimitAutoRetries;
  final Future<void> Function(Duration delay) _sleep;
  _FolderPageResumeCache? _cachedFolderPageResume;
  FolderAnalysisTaskState? _folderTask;
  bool _folderTaskLoaded = false;
  bool _folderTaskRunning = false;
  bool _folderTaskCancelRequested = false;
  int _folderTaskRunToken = 0;
  int _folderTaskIdSeq = 0;
  Completer<bool?>? _largeTagConfirmCompleter;
  int _lastTagPersistCount = 0;
  String? _folderTaskPersistenceIssue;
  Future<void>? _tagMatchingLoad;
  int _tagMatchingEpoch = 0;
  DateTime Function() _now;
  final bool _tracksDefaultStorage;

  Database? _boundDb;
  int _boundFeedbackSyncEpoch = storage.recommendFeedbackSyncEpoch;
  String _boundAccountScope = recommendGuestAccountScope;
  bool _optInLoaded = false;
  Future<RecommendStoredState>? _inflightOptInLoad;
  RecommendStore? _inflightOptInStore;
  Database? _inflightOptInDb;
  RecommendStoredState? _inflightOptInStored;
  int _inflightOptInStyleEpoch = 0;
  int _inflightOptInStateEpoch = 0;
  int _optInLoadToken = 0;
  RecommendStoredState _stored = RecommendStoredState.disabledEmpty;
  RecommendStorageException? _storageIssue;
  RecommendLocalDataset? _dataset;
  TagRankingResult? _ranking;
  List<RecommendRankedEntry> _rankedItems = const <RecommendRankedEntry>[];
  int _activeFolderMatchedCount = 0;
  int _totalFolderMissingTagCount = 0;
  Set<int> _seenUntaggedFolderIdsInMemory = const <int>{};
  String? _lastWholeFolderScopeKey;
  String? _lastWholeFolderStyleId;
  int? _lastWholeFolderId;
  int _feedbackSnackEpoch = 0;
  int _stateEpoch = 0;
  int _folderEpoch = 0;
  int _styleEpoch = 0;
  int _styleTransitionDepth = 0;
  int _folderClearDepth = 0;
  final Expando<int> _feedbackMutationEpochs = Expando<int>(
    'recommendFeedbackMutationEpoch',
  );

  TagRecommendController({
    RecommendStore? store,
    RecommendLocalDataSource? localDataSource,
    OfficialFolderSource? folderSource,
    TagRecommendationEngine? engine,
    Future<TagCanonicalizer> Function()? tagCanonicalizerLoader,
    Future<List<String>> Function(int id)? folderTagLoader,
    FolderTagCheckpointStore? checkpointStore,
    FolderAnalysisTaskStore? folderTaskStore,
    ComicTagCache? tagCache,
    DiscoveryStateStore? discoveryStateStore,
    RecommendRequestGovernor? requestGovernor,
    Duration retryBaseDelay = folderAnalysisBaseRetryDelay,
    Duration rateLimitAutoRetryBaseDelay = folderAnalysisRateLimitBaseDelay,
    int maxRateLimitAutoRetries = folderAnalysisMaxRateLimitAutoRetries,
    Future<void> Function(Duration delay)? sleep,
    DateTime Function()? now,
  }) : _localDataSource =
           localDataSource ?? ShelfBackedRecommendLocalDataSource(),
       _folderSource = folderSource ?? const AccountOfficialFolderSource(),
       _initialEngine = engine ?? _defaultControllerEngine,
       _engine = engine ?? _defaultControllerEngine,
       _tagCanonicalizerLoader =
           tagCanonicalizerLoader ??
           (engine == null ? _loadRecommendTagCanonicalizer : null),
       _folderTagLoader = folderTagLoader,
       _folderCheckpointStore =
           checkpointStore ??
           (store == null && localDataSource == null
               ? folderTagCheckpointStore
               : null),
       _folderTaskStore =
           folderTaskStore ??
           (store == null && localDataSource == null
               ? folderAnalysisTaskStore
               : null),
       _tagCache =
           tagCache ??
           (store == null && localDataSource == null
               ? sharedComicTagCache
               : null),
       _discoveryStateStore =
           discoveryStateStore ??
           (store == null && localDataSource == null
               ? DiscoveryStateStore(
                   scopeProvider: () {
                     final Object source =
                         folderSource ?? const AccountOfficialFolderSource();
                     if (source is FolderTagCheckpointScopeSource) {
                       return source.verifiedFolderTagCheckpointScope;
                     }
                     return null;
                   },
                 )
               : null),
       _requestGovernor =
           requestGovernor ??
           (store == null && localDataSource == null
               ? recommendRequestGovernor
               : null),
       _retryBaseDelay = retryBaseDelay,
       _rateLimitAutoRetryBaseDelay = rateLimitAutoRetryBaseDelay,
       _maxRateLimitAutoRetries = maxRateLimitAutoRetries < 0
           ? 0
           : maxRateLimitAutoRetries,
       _sleep = sleep ?? Future<void>.delayed,
       _now = now ?? DateTime.now,
       _tracksDefaultStorage = store == null && localDataSource == null {
    _store =
        store ?? RecommendStore(scopeProvider: _currentVerifiedAccountScope);
    _boundAccountScope = recommendAccountScopeId(
      _currentVerifiedAccountScope(),
    );
  }

  String? _currentVerifiedAccountScope() {
    final Object source = _folderSource;
    if (source is FolderTagCheckpointScopeSource) {
      return source.verifiedFolderTagCheckpointScope;
    }
    return null;
  }

  String _currentNormalizedSiteOrigin() {
    try {
      return normalizeComicTagCacheOrigin(host_config.host);
    } catch (_) {
      return '';
    }
  }

  /// Invalidates in-memory [RecommendStore] and controller caches after
  /// external storage writes (such as Cloud Sync or local backup restore) and
  /// reloads the latest opt-in and feedback state from storage.
  Future<void> reloadAfterExternalStorageWrite() async {
    _boundFeedbackSyncEpoch = storage.recommendFeedbackSyncEpoch;
    _store.invalidateMemoryCache();
    _stateEpoch++;
    _styleEpoch++;
    _optInLoaded = false;
    _invalidateInflightOptInLoad();
    _clearInMemoryComputation();
    await ensureOptInLoaded(forceReload: true);
  }

  /// Resets in-memory controller state and invalidates [RecommendStore] memory
  /// caches on logout or account switch so prior account snapshots and
  /// feedback never leak across accounts.
  Future<void> handleAccountSessionChanged({
    String? nextScope,
    bool useExplicitNextScope = false,
  }) async {
    _boundAccountScope = recommendAccountScopeId(
      useExplicitNextScope ? nextScope : _currentVerifiedAccountScope(),
    );
    _store.invalidateMemoryCache();
    _stateEpoch++;
    _folderEpoch++;
    _styleEpoch++;
    _styleTransitionDepth = 0;
    _folderClearDepth = 0;
    _optInLoaded = false;
    _invalidateInflightOptInLoad();
    _stored = RecommendStoredState.disabledEmpty;
    _storageIssue = null;
    _folderTask = null;
    _folderTaskLoaded = false;
    _folderTaskCancelRequested = true;
    _clearWholeFolderScope();
    _clearInMemoryComputation();
    notifyListeners();
  }

  // Called only by enabled explicit loads/captures before ranking. A supplied
  // engine opts out by default; tests can inject a tiny fake loader instead.
  Future<void> _ensureTagMatching() {
    final loader = _tagCanonicalizerLoader;
    if (loader == null) return Future<void>.value();
    final existing = _tagMatchingLoad;
    if (existing != null) return existing;
    final matchingEpoch = _tagMatchingEpoch;
    final load = () async {
      try {
        final canonicalizer = await loader();
        if (matchingEpoch != _tagMatchingEpoch) return;
        _engine = TagRecommendationEngine(
          config: _initialEngine.config,
          canonicalizer: canonicalizer,
        );
      } catch (_) {
        // Optional local dictionary unavailable: retain the original engine.
      }
    }();
    if (matchingEpoch == _tagMatchingEpoch) {
      _tagMatchingLoad = load;
    }
    return load;
  }

  /// Active tag canonicalizer (T2S-aware once [_ensureTagMatching] completes).
  TagCanonicalizer get tagCanonicalizer => _engine.canonicalizer;

  /// Ensures local T2S tag matching is loaded (falling back gracefully to
  /// [defaultCanonicalizeTag] if unavailable) and returns the active
  /// canonicalizer.
  Future<TagCanonicalizer> ensureTagCanonicalizer() async {
    await _ensureTagMatching();
    return _engine.canonicalizer;
  }

  int _claimSnackToken() => ++_feedbackSnackEpoch;

  bool get isEnabled {
    _syncStorageBinding();
    return _stored.enabled;
  }

  bool get isOptInLoaded {
    _syncStorageBinding();
    return _optInLoaded;
  }

  RecommendStoredState get storedState {
    _syncStorageBinding();
    return _stored;
  }

  RecommendStorageException? get storageIssue {
    _syncStorageBinding();
    return _storageIssue;
  }

  RecommendViewSnapshot get snapshot {
    _syncStorageBinding();
    return RecommendViewSnapshot(
      stored: _stored,
      dataset: _dataset,
      ranking: _ranking,
      rankedItems: _rankedItems,
      activeFolderMatchedCount: _activeFolderMatchedCount,
      totalFolderMissingTagCount: _totalFolderMissingTagCount,
      storageIssue: _storageIssue,
    );
  }

  bool get isOfficialAccountLoggedIn => _folderSource.isLoggedIn;

  /// Latest persisted or in-flight recoverable folder analysis task state.
  FolderAnalysisTaskState? get folderAnalysisTask {
    _syncStorageBinding();
    return _folderTask;
  }

  /// Whether an in-process async folder analysis task is currently executing.
  bool get isFolderAnalysisRunning {
    _syncStorageBinding();
    return _folderTaskRunning;
  }

  /// Whether the running task is paused waiting for large-batch tag confirmation.
  bool get isFolderAnalysisAwaitingConfirmation {
    _syncStorageBinding();
    return _folderTask?.isAwaitingConfirmation == true &&
        _largeTagConfirmCompleter != null &&
        !_largeTagConfirmCompleter!.isCompleted;
  }

  /// A local persistence failure is surfaced separately from network task
  /// state because the analysis can still continue in memory while recovery
  /// after process termination is no longer guaranteed.
  String? get folderAnalysisPersistenceIssue => _folderTaskPersistenceIssue;

  /// Currently active local taste style ID (`default` is reserved).
  String get activeStyleId {
    _syncStorageBinding();
    return _stored.activeStyleId;
  }

  /// Immutable ID -> display-name map for every saved style.
  Map<String, String> get styleNames {
    _syncStorageBinding();
    return _stored.styleNames;
  }

  /// Display name of the active style, falling back to 综合.
  String get activeStyleName {
    final names = styleNames;
    return names[activeStyleId] ?? names[_defaultStyleId] ?? '综合';
  }

  /// Monotonic generation bumped before any style switch/create/rename/delete,
  /// enable/disable, or clear; delayed work can compare a captured value to
  /// reject stale work.
  int get styleEpoch => _styleEpoch;

  /// True while a style, enable/disable, or clear transition is in flight.
  bool get isSwitchingStyle {
    _syncStorageBinding();
    return _styleTransitionDepth > 0;
  }

  void _ensureNotSwitchingStyle() {
    _syncStorageBinding();
    if (_styleTransitionDepth > 0) {
      throw StateError('正在切换偏好风格，请稍候重试');
    }
  }

  String _validateStyleNameInput(String raw) {
    for (final rune in raw.runes) {
      if (rune < 0x20 || (rune >= 0x7F && rune <= 0x9F)) {
        throw ArgumentError('风格名称不能包含控制字符');
      }
    }
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError('风格名称不能为空');
    }
    if (trimmed.runes.length > _maxStyleNameCodePoints) {
      throw ArgumentError('风格名称不能超过 24 个字');
    }
    return trimmed;
  }

  void _ensureStyleNameAvailable(String name, {String? exceptId}) {
    final folded = name.toLowerCase();
    for (final entry in _stored.styleNames.entries) {
      if (entry.key == exceptId) continue;
      if (entry.value.trim().toLowerCase() == folded) {
        throw StateError('风格名称已存在');
      }
    }
  }

  Future<void> _clearFolderTagCheckpointBestEffort() async {
    try {
      await _folderCheckpointStore?.clear();
    } catch (_) {
      // Auxiliary resumability data must never block preference state changes.
    }
  }

  Future<void> _clearComicTagCacheBestEffort() async {
    try {
      await _tagCache?.clear();
    } catch (_) {
      // Best-effort local tag cache cleanup must never block preference reset.
    }
  }

  Future<void> _clearDiscoveryDismissedBestEffort() async {
    try {
      await _discoveryStateStore?.clearDismissed();
    } catch (_) {
      // Best-effort hidden-works cleanup must never block preference reset.
    }
  }

  void _clearWholeFolderScope() {
    _lastWholeFolderScopeKey = null;
    _lastWholeFolderStyleId = null;
    _lastWholeFolderId = null;
    _cachedFolderPageResume = null;
  }

  void _clearStyleComputation() {
    _ranking = null;
    _rankedItems = const <RecommendRankedEntry>[];
    _activeFolderMatchedCount = 0;
    _totalFolderMissingTagCount = 0;
    _seenUntaggedFolderIdsInMemory = const <int>{};
  }

  void _restoreComputationAfterFailedTransition({
    Set<int>? seenUntaggedFolderIds,
  }) {
    if (_stored.enabled && _dataset != null) {
      if (seenUntaggedFolderIds != null) {
        _seenUntaggedFolderIdsInMemory = seenUntaggedFolderIds;
      }
      _recomputeRanking();
    } else {
      _clearStyleComputation();
    }
  }

  Future<void> _runStyleTransition(
    Future<RecommendStoredState> Function() action, {
    void Function()? validateState,
  }) async {
    final expectedStore = _store;
    final expectedDb = _boundDb;
    final previousSeenUntaggedFolderIds = _seenUntaggedFolderIdsInMemory;
    final myEpoch = ++_styleEpoch;
    _stateEpoch++;
    _folderEpoch++;
    _claimSnackToken();
    _styleTransitionDepth++;
    _clearStyleComputation();
    notifyListeners();
    try {
      await ensureOptInLoaded();
      if (_styleEpoch != myEpoch) {
        throw StateError('风格状态已变化，已忽略本次操作');
      }
      if (!_stored.enabled) {
        throw StateError('请先开启阅读偏好');
      }
      validateState?.call();
      final saved = await action();
      if (_styleEpoch != myEpoch ||
          (_tracksDefaultStorage && !identical(_boundDb, expectedDb)) ||
          !identical(_store, expectedStore)) {
        throw StateError('风格状态已变化，已忽略本次操作');
      }
      _stored = saved;
      _storageIssue = null;
      _optInLoaded = true;
      _seenUntaggedFolderIdsInMemory = const <int>{};
      _clearWholeFolderScope();
      _restoreComputationAfterFailedTransition();
    } on RecommendStorageException catch (error) {
      if (_styleEpoch == myEpoch && identical(_store, expectedStore)) {
        _storageIssue = error;
        _restoreComputationAfterFailedTransition(
          seenUntaggedFolderIds: previousSeenUntaggedFolderIds,
        );
      }
      rethrow;
    } catch (_) {
      if (_styleEpoch == myEpoch && identical(_store, expectedStore)) {
        _restoreComputationAfterFailedTransition(
          seenUntaggedFolderIds: previousSeenUntaggedFolderIds,
        );
      }
      rethrow;
    } finally {
      _invalidateInflightOptInLoad();
      if (_styleTransitionDepth > 0) {
        _styleTransitionDepth--;
      }
      notifyListeners();
    }
  }

  /// Creates and activates a new named style.
  Future<void> createStyle(String name) async {
    _syncStorageBinding();
    _ensureNotSwitchingStyle();
    final normalized = _validateStyleNameInput(name);
    if (_optInLoaded) {
      _ensureStyleNameAvailable(normalized);
      if (_stored.styleNames.length >= _maxStyleCount) {
        throw StateError('最多只能保存 12 个风格');
      }
    }
    await _runStyleTransition(
      () => _store.createStyle(normalized),
      validateState: () {
        _ensureStyleNameAvailable(normalized);
        if (_stored.styleNames.length >= _maxStyleCount) {
          throw StateError('最多只能保存 12 个风格');
        }
      },
    );
  }

  /// Switches the active style to [id].
  Future<void> switchStyle(String id) async {
    _syncStorageBinding();
    _ensureNotSwitchingStyle();
    if (_optInLoaded && !_stored.styleNames.containsKey(id)) {
      throw StateError('偏好风格不存在');
    }
    await _runStyleTransition(
      () => _store.switchStyle(id),
      validateState: () {
        if (!_stored.styleNames.containsKey(id)) {
          throw StateError('偏好风格不存在');
        }
      },
    );
  }

  /// Renames a non-default style.
  Future<void> renameStyle(String id, String name) async {
    _syncStorageBinding();
    _ensureNotSwitchingStyle();
    if (id == _defaultStyleId) {
      throw StateError('默认风格不可改名');
    }
    final normalized = _validateStyleNameInput(name);
    if (_optInLoaded) {
      if (!_stored.styleNames.containsKey(id)) {
        throw StateError('偏好风格不存在');
      }
      _ensureStyleNameAvailable(normalized, exceptId: id);
    }
    await _runStyleTransition(
      () => _store.renameStyle(id, normalized),
      validateState: () {
        if (!_stored.styleNames.containsKey(id)) {
          throw StateError('偏好风格不存在');
        }
        _ensureStyleNameAvailable(normalized, exceptId: id);
      },
    );
  }

  /// Deletes a non-default style; deleting the active style returns to default.
  Future<void> deleteStyle(String id) async {
    _syncStorageBinding();
    _ensureNotSwitchingStyle();
    if (id == _defaultStyleId) {
      throw StateError('默认风格不可删除');
    }
    if (_optInLoaded && !_stored.styleNames.containsKey(id)) {
      throw StateError('偏好风格不存在');
    }
    await _runStyleTransition(
      () => _store.deleteStyle(id),
      validateState: () {
        if (!_stored.styleNames.containsKey(id)) {
          throw StateError('偏好风格不存在');
        }
      },
    );
  }

  TagFeedbackVote? activeVoteFor(int workId) {
    _syncStorageBinding();
    if (!_stored.enabled || workId <= 0) {
      return null;
    }
    return _stored.feedback[workId]?.vote;
  }

  void _syncStorageBinding() {
    var shouldReset = false;
    if (_tracksDefaultStorage) {
      Database? currentDb;
      try {
        currentDb = storage.db;
      } catch (_) {
        currentDb = null;
      }
      if (!identical(_boundDb, currentDb)) {
        _boundDb = currentDb;
        shouldReset = true;
      }
      final currentFeedbackSyncEpoch = storage.recommendFeedbackSyncEpoch;
      if (_boundFeedbackSyncEpoch != currentFeedbackSyncEpoch) {
        _boundFeedbackSyncEpoch = currentFeedbackSyncEpoch;
        _store.invalidateMemoryCache();
        shouldReset = true;
      }
    }
    final currentScope = recommendAccountScopeId(
      _currentVerifiedAccountScope(),
    );
    if (currentScope != _boundAccountScope) {
      _boundAccountScope = currentScope;
      _store.invalidateMemoryCache();
      shouldReset = true;
    }
    if (shouldReset) {
      _stateEpoch++;
      _folderEpoch++;
      _styleEpoch++;
      _styleTransitionDepth = 0;
      _folderClearDepth = 0;
      _optInLoaded = false;
      _invalidateInflightOptInLoad();
      _stored = RecommendStoredState.disabledEmpty;
      _storageIssue = null;
      _folderTask = null;
      _folderTaskLoaded = false;
      _clearWholeFolderScope();
      _clearInMemoryComputation();
    }
  }

  void _clearInMemoryComputation() {
    _dataset = null;
    _ranking = null;
    _rankedItems = const <RecommendRankedEntry>[];
    _activeFolderMatchedCount = 0;
    _totalFolderMissingTagCount = 0;
    _seenUntaggedFolderIdsInMemory = const <int>{};
  }

  void _invalidateInflightOptInLoad() {
    _optInLoadToken++;
    _inflightOptInLoad = null;
    _inflightOptInStore = null;
    _inflightOptInDb = null;
    _inflightOptInStored = null;
  }

  bool _isCurrentOptInContext({
    required RecommendStore store,
    required Database? db,
    required RecommendStoredState stored,
    required int styleEpoch,
    required int stateEpoch,
  }) {
    return identical(_store, store) &&
        (!_tracksDefaultStorage || identical(_boundDb, db)) &&
        identical(_stored, stored) &&
        styleEpoch == _styleEpoch &&
        stateEpoch == _stateEpoch;
  }

  bool _inflightOptInLoadIsCurrent() {
    final store = _inflightOptInStore;
    final stored = _inflightOptInStored;
    if (_inflightOptInLoad == null || store == null || stored == null) {
      return false;
    }
    return _isCurrentOptInContext(
      store: store,
      db: _inflightOptInDb,
      stored: stored,
      styleEpoch: _inflightOptInStyleEpoch,
      stateEpoch: _inflightOptInStateEpoch,
    );
  }

  /// Lazily loads ONLY the experiment's own KV key (`lab_tag_recommend_v1`) to
  /// determine whether the user has opted in. Never touches `view_log`,
  /// `downloads`, or `lab_shelf_markers_v1`.
  Future<RecommendStoredState> ensureOptInLoaded({bool forceReload = false}) {
    _syncStorageBinding();
    if (_optInLoaded && !forceReload) {
      return Future<RecommendStoredState>.value(_stored);
    }
    final existing = _inflightOptInLoad;
    if (existing != null && !forceReload && _inflightOptInLoadIsCurrent()) {
      return existing;
    }
    final expectedStore = _store;
    final expectedDb = _boundDb;
    final expectedStored = _stored;
    final expectedStyleEpoch = _styleEpoch;
    final expectedStateEpoch = _stateEpoch;
    final loadToken = ++_optInLoadToken;
    bool isStillCurrent() {
      // Refresh the default database binding after the await so a rebind that
      // happened while the read was pending is observed even if no getter ran.
      _syncStorageBinding();
      return loadToken == _optInLoadToken &&
          _isCurrentOptInContext(
            store: expectedStore,
            db: expectedDb,
            stored: expectedStored,
            styleEpoch: expectedStyleEpoch,
            stateEpoch: expectedStateEpoch,
          );
    }

    final future = () async {
      try {
        final inspection = await expectedStore.inspectState();
        if (isStillCurrent()) {
          _stored = inspection.state;
          _storageIssue = inspection.issue;
          _optInLoaded = true;
          if (!_stored.enabled) {
            _clearInMemoryComputation();
          }
          notifyListeners();
        }
        return _stored;
      } catch (_) {
        // Storage may not be initialized in minimal isolated widget tests.
        if (isStillCurrent()) {
          _stored = RecommendStoredState.disabledEmpty;
          _storageIssue = null;
          _optInLoaded = false;
          _clearInMemoryComputation();
        }
        return _stored;
      }
    }();
    _inflightOptInLoad = future;
    _inflightOptInStore = expectedStore;
    _inflightOptInDb = expectedDb;
    _inflightOptInStored = expectedStored;
    _inflightOptInStyleEpoch = expectedStyleEpoch;
    _inflightOptInStateEpoch = expectedStateEpoch;
    future.whenComplete(() {
      if (identical(_inflightOptInLoad, future)) {
        _inflightOptInLoad = null;
        _inflightOptInStore = null;
        _inflightOptInDb = null;
        _inflightOptInStored = null;
      }
    });
    return future;
  }

  /// Loads the view snapshot on demand.
  ///
  /// When disabled (`enabled == false`), returns immediately with ZERO reads to
  /// local history, downloads, or shelf markers.
  Future<RecommendViewSnapshot> loadView({
    bool forceReloadLocal = false,
    bool forceReloadStore = false,
  }) async {
    await ensureOptInLoaded(forceReload: forceReloadStore);
    if (!_stored.enabled) {
      _clearInMemoryComputation();
      notifyListeners();
      return snapshot;
    }
    final matchingEpoch = _stateEpoch;
    await _ensureTagMatching();
    _syncStorageBinding();
    if (!_stored.enabled || matchingEpoch != _stateEpoch) return snapshot;
    if (_dataset == null || forceReloadLocal) {
      final epoch = _stateEpoch;
      final localSource = _localDataSource;
      final loaded = localSource is ShelfBackedRecommendLocalDataSource
          ? await localSource.loadTaggedLocalData(forceReload: forceReloadLocal)
          : await localSource.loadTaggedLocalData();
      if (!_stored.enabled || epoch != _stateEpoch) {
        _clearInMemoryComputation();
        notifyListeners();
        return snapshot;
      }
      _dataset = loaded;
    }
    _recomputeRanking();
    notifyListeners();
    return snapshot;
  }

  /// Hydrates omitted detail fields (`host`, `cover`, `coverPath`, etc.) on a
  /// projected [ShelfItem] via primary-key lookup when the user opens a ranked
  /// item.
  Future<ShelfItem> hydrateItemForDetail(ShelfItem item) {
    final localSource = _localDataSource;
    if (localSource is ShelfBackedRecommendLocalDataSource) {
      return localSource.hydrateItemForDetail(item);
    }
    return Future<ShelfItem>.value(item);
  }

  /// Explicitly toggles the opt-in experiment ON or OFF.
  Future<RecommendViewSnapshot> setEnabled(bool enabled) async {
    _syncStorageBinding();
    _ensureNotSwitchingStyle();
    final expectedStore = _store;
    final expectedDb = _boundDb;
    _styleEpoch++;
    _stateEpoch++;
    if (!enabled) {
      _folderEpoch++;
      _claimSnackToken();
    }
    final styleEpoch = _styleEpoch;
    _styleTransitionDepth++;
    notifyListeners();
    try {
      try {
        final saved = await _store.setEnabled(enabled);
        if (styleEpoch != _styleEpoch ||
            (_tracksDefaultStorage && !identical(_boundDb, expectedDb)) ||
            !identical(_store, expectedStore)) {
          throw StateError('风格状态已变化，请重试');
        }
        _stored = saved;
        _storageIssue = null;
        _optInLoaded = true;
      } on RecommendStorageException catch (error) {
        if (styleEpoch == _styleEpoch &&
            identical(_store, expectedStore) &&
            (!_tracksDefaultStorage || identical(_boundDb, expectedDb))) {
          _storageIssue = error;
        }
        rethrow;
      }
      if (!enabled) {
        _folderEpoch++;
        await _clearFolderTagCheckpointBestEffort();
        _clearWholeFolderScope();
        _clearInMemoryComputation();
        return snapshot;
      }
      final epoch = _stateEpoch;
      await _ensureTagMatching();
      _syncStorageBinding();
      if (!_stored.enabled || epoch != _stateEpoch) return snapshot;
      final loaded = await _localDataSource.loadTaggedLocalData();
      if (!_stored.enabled || epoch != _stateEpoch) {
        _clearInMemoryComputation();
        return snapshot;
      }
      _dataset = loaded;
      _recomputeRanking();
      return snapshot;
    } finally {
      _invalidateInflightOptInLoad();
      if (_styleTransitionDepth > 0) {
        _styleTransitionDepth--;
      }
      notifyListeners();
    }
  }

  /// Sets explicit like/dislike/neutral feedback for a tagged work.
  Future<RecommendFeedbackMutationResult> setFeedback({
    required int workId,
    required TagFeedbackVote vote,
    required Iterable<String> tags,
  }) async {
    _syncStorageBinding();
    _ensureNotSwitchingStyle();
    final styleEpoch = _styleEpoch;
    await ensureOptInLoaded();
    if (styleEpoch != _styleEpoch || _styleTransitionDepth > 0) {
      throw StateError('偏好风格已切换，已阻止过期反馈写入');
    }
    if (!_stored.enabled) {
      throw StateError('阅读偏好尚未开启，已阻止记录反馈');
    }
    try {
      final result = await _store.setFeedback(
        workId: workId,
        vote: vote,
        tags: tags,
      );
      if (styleEpoch != _styleEpoch || _styleTransitionDepth > 0) {
        throw StateError('偏好风格已切换，已阻止过期反馈写入');
      }
      _feedbackMutationEpochs[result] = styleEpoch;
      _stored = result.state;
      _storageIssue = null;
      if (_dataset != null) {
        _recomputeRanking();
      }
      notifyListeners();
      return result;
    } on RecommendStorageException catch (error) {
      if (styleEpoch == _styleEpoch) {
        _storageIssue = error;
        notifyListeners();
      }
      rethrow;
    }
  }

  /// Toggles [targetVote] (`like` or `dislike`) for [workId]; tapping the
  /// already-active vote retracts it to `neutral`.
  Future<RecommendFeedbackMutationResult> toggleFeedback({
    required int workId,
    required TagFeedbackVote targetVote,
    required Iterable<String> tags,
  }) async {
    assert(targetVote != TagFeedbackVote.neutral);
    _ensureNotSwitchingStyle();
    await ensureOptInLoaded();
    _ensureNotSwitchingStyle();
    final current = _stored.feedback[workId]?.vote;
    final nextVote = current == targetVote
        ? TagFeedbackVote.neutral
        : targetVote;
    return setFeedback(workId: workId, vote: nextVote, tags: tags);
  }

  /// Reverts a previous explicit feedback mutation without clobbering other
  /// concurrent changes.
  Future<RecommendStoredState> undoFeedbackMutation(
    RecommendFeedbackMutationResult mutation,
  ) async {
    _syncStorageBinding();
    _ensureNotSwitchingStyle();
    final styleEpoch = _styleEpoch;
    final issuedEpoch = _feedbackMutationEpochs[mutation];
    if (issuedEpoch != null && issuedEpoch != styleEpoch) {
      throw StateError('偏好风格已切换，已阻止过期撤销');
    }
    if (mutation.state.activeStyleId != _stored.activeStyleId) {
      throw StateError('偏好风格已切换，已阻止过期撤销');
    }
    try {
      final saved = await _store.undoFeedbackMutation(mutation);
      if (styleEpoch != _styleEpoch || _styleTransitionDepth > 0) {
        throw StateError('偏好风格已切换，已阻止过期撤销');
      }
      _stored = saved;
      _storageIssue = null;
      if (_stored.enabled && _dataset != null) {
        _recomputeRanking();
      }
      notifyListeners();
      return saved;
    } on RecommendStorageException catch (error) {
      if (styleEpoch == _styleEpoch) {
        _storageIssue = error;
        notifyListeners();
      }
      rethrow;
    }
  }

  /// Explicitly lists available official favorite folders (single read-only GET).
  Future<List<FavoritesPartitionDto>> fetchOfficialFolders() async {
    await ensureOptInLoaded();
    if (!_stored.enabled) {
      throw StateError('请先开启阅读偏好');
    }
    if (!_folderSource.isLoggedIn) {
      throw const RecommendFolderNotLoggedInException();
    }
    final scopeBefore = _folderSource.sessionScopeKey;
    final governor = _folderSource is AccountOfficialFolderSource
        ? _requestGovernor
        : null;
    final List<FavoritesPartitionDto> folders;
    if (governor != null) {
      try {
        folders = await governor.run(
          origin: _currentNormalizedSiteOrigin(),
          action: () => _folderSource.listFolders(),
          isCurrent: () =>
              _folderSource.isLoggedIn &&
              _folderSource.sessionScopeKey == scopeBefore,
        );
      } on RecommendGovernorCancelledException {
        throw const RecommendFolderSessionChangedException();
      }
    } else {
      folders = await _folderSource.listFolders();
    }
    if (!_folderSource.isLoggedIn ||
        _folderSource.sessionScopeKey != scopeBefore) {
      throw const RecommendFolderSessionChangedException();
    }
    return folders;
  }

  Future<
    ({
      int epoch,
      int folderEpoch,
      Database? expectedDb,
      RecommendStore expectedStore,
      OfficialFolderSource expectedFolderSource,
      String activeStyleId,
      String scopeBefore,
      void Function() ensureContextValid,
      void Function() ensureCheckpointContextValid,
      RecommendLocalDataset activeDataset,
    })
  >
  _beginFolderCapture({required bool Function()? cancelled}) async {
    _syncStorageBinding();
    _ensureNotSwitchingStyle();
    if (_folderClearDepth > 0) {
      throw StateError('正在清除收藏夹快照，请稍候重试');
    }
    final styleEpoch = _styleEpoch;
    if (cancelled?.call() == true) {
      throw const RecommendFolderSessionChangedException();
    }

    final expectedDb = _boundDb;
    final expectedStore = _store;
    final expectedLocalDataSource = _localDataSource;
    final expectedFolderSource = _folderSource;
    final epoch = _stateEpoch;
    final folderEpoch = ++_folderEpoch;

    await ensureOptInLoaded();
    _syncStorageBinding();
    if (cancelled?.call() == true ||
        epoch != _stateEpoch ||
        folderEpoch != _folderEpoch ||
        styleEpoch != _styleEpoch ||
        (_tracksDefaultStorage && !identical(_boundDb, expectedDb)) ||
        !identical(_store, expectedStore) ||
        !identical(_localDataSource, expectedLocalDataSource) ||
        !identical(_folderSource, expectedFolderSource)) {
      throw const RecommendFolderSessionChangedException();
    }
    if (!_stored.enabled) {
      throw StateError('请先开启阅读偏好');
    }
    if (!_folderSource.isLoggedIn) {
      throw const RecommendFolderNotLoggedInException();
    }
    final activeStyleId = _stored.activeStyleId;
    final scopeBefore = _folderSource.sessionScopeKey;

    // Explicit cancellation can save already-validated tags. All identity,
    // style, storage and mutation guards still apply to checkpoint writes.
    void ensureCheckpointContextValid() {
      _syncStorageBinding();
      if (!_stored.enabled ||
          epoch != _stateEpoch ||
          folderEpoch != _folderEpoch ||
          _folderClearDepth > 0 ||
          styleEpoch != _styleEpoch ||
          _stored.activeStyleId != activeStyleId ||
          (_tracksDefaultStorage && !identical(_boundDb, expectedDb)) ||
          !identical(_store, expectedStore) ||
          !identical(_localDataSource, expectedLocalDataSource) ||
          !identical(_folderSource, expectedFolderSource) ||
          !_folderSource.isLoggedIn ||
          _folderSource.sessionScopeKey != scopeBefore) {
        throw const RecommendFolderSessionChangedException();
      }
    }

    void ensureContextValid() {
      ensureCheckpointContextValid();
      if (cancelled?.call() == true) {
        throw const RecommendFolderSessionChangedException();
      }
    }

    RecommendLocalDataset activeDataset;
    final currentDataset = _dataset;
    if (currentDataset != null) {
      activeDataset = currentDataset;
    } else {
      ensureContextValid();
      final loaded = await _localDataSource.loadTaggedLocalData();
      if (!_stored.enabled || epoch != _stateEpoch) {
        _clearInMemoryComputation();
      }
      ensureContextValid();
      activeDataset = loaded;
    }

    return (
      epoch: epoch,
      folderEpoch: folderEpoch,
      expectedDb: expectedDb,
      expectedStore: expectedStore,
      expectedFolderSource: expectedFolderSource,
      activeStyleId: activeStyleId,
      scopeBefore: scopeBefore,
      ensureContextValid: ensureContextValid,
      ensureCheckpointContextValid: ensureCheckpointContextValid,
      activeDataset: activeDataset,
    );
  }

  Future<RecommendFolderSnapshot> _commitFolderSnapshot({
    required RecommendFolderSnapshot snapshot,
    required RecommendLocalDataset activeDataset,
    required Set<int> seenUntaggedInMemory,
    required int epoch,
    required int folderEpoch,
    required Database? expectedDb,
    required RecommendStore expectedStore,
    required void Function() ensureContextValid,
    required String expectedStyleId,
    String? wholeFolderScopeKey,
    String? wholeFolderStyleId,
  }) async {
    try {
      final saved = await _store.saveFolderSnapshot(
        snapshot,
        expectedStyleId: expectedStyleId,
      );
      ensureContextValid();
      _stored = saved;
      _storageIssue = null;
      _dataset = activeDataset;
      _seenUntaggedFolderIdsInMemory = seenUntaggedInMemory;
      if (snapshot.wholeFolder &&
          wholeFolderScopeKey != null &&
          wholeFolderScopeKey.isNotEmpty &&
          wholeFolderStyleId != null &&
          wholeFolderStyleId.isNotEmpty) {
        _lastWholeFolderScopeKey = wholeFolderScopeKey;
        _lastWholeFolderStyleId = wholeFolderStyleId;
        _lastWholeFolderId = snapshot.folderId;
      } else {
        _clearWholeFolderScope();
      }
      _recomputeRanking();
      notifyListeners();
      return saved.folderSnapshot!;
    } on RecommendStorageException catch (error) {
      _syncStorageBinding();
      if (epoch == _stateEpoch &&
          folderEpoch == _folderEpoch &&
          (!_tracksDefaultStorage || identical(_boundDb, expectedDb)) &&
          identical(_store, expectedStore)) {
        _storageIssue = error;
        notifyListeners();
      }
      rethrow;
    }
  }

  /// Explicitly fetches up to [maxPages] (hard-capped at
  /// [maxRecommendFolderBatchPages], i.e. 5) sequential read-only pages of a
  /// user-selected & confirmed official folder starting at [startPage].
  ///
  /// - Respects opt-in (`enabled == true`) and explicit user confirmation.
  /// - Intersects against locally tagged work IDs ONLY; untagged works are
  ///   counted as `missingTagCount` and never scraped or persisted by ID.
  /// - Deduplicates work IDs across pages and stops early at the known end of
  ///   the folder, tagged ID storage capacity ([maxRecommendFolderWorkIds]), or
  ///   duplicate/empty trailing pages.
  /// - Guards against stale epoch, disable, clear, session/account/host change,
  ///   cancellation, storage rebinding, and malformed/out-of-sequence pages
  ///   before and after every `await`.
  /// - Persists atomically ONCE on success with zero partial mutations on
  ///   failure, cancellation, or context change.
  /// - Throws [RecommendFolderSessionChangedException] on cancellation or
  ///   context/session/storage change.
  Future<RecommendFolderSnapshot> captureOfficialFolderBatch({
    required int folderId,
    required String folderName,
    required int startPage,
    required bool appendToExisting,
    int maxPages = 5,
    bool fetchMissingTags = false,
    bool Function()? cancelled,
    Future<bool?> Function(int missingCount)? confirmLargeTagLookup,
    void Function(int currentPage, int maxPage)? onProgress,
    void Function(int done, int total)? onTagProgress,
  }) async {
    _syncStorageBinding();
    _ensureNotSwitchingStyle();
    if (_folderClearDepth > 0) {
      throw StateError('正在清除收藏夹快照，请稍候重试');
    }
    if (startPage < 1) {
      throw ArgumentError.value(startPage, 'startPage', 'must be >= 1');
    }
    if (maxPages < 1) {
      throw ArgumentError.value(maxPages, 'maxPages', 'must be >= 1');
    }

    final pageBudget = maxPages > maxRecommendFolderBatchPages
        ? maxRecommendFolderBatchPages
        : maxPages;

    final ctx = await _beginFolderCapture(cancelled: cancelled);
    final ensureContextValid = ctx.ensureContextValid;
    final activeDataset = ctx.activeDataset;

    final normalizedFolderId = folderId < 0 ? 0 : folderId;
    final existing = appendToExisting ? _stored.folderSnapshot : null;
    final sameFolderExisting =
        existing != null && existing.folderId == normalizedFolderId
        ? existing
        : null;
    final prevUntagged = sameFolderExisting != null
        ? _seenUntaggedFolderIdsInMemory
        : const <int>{};

    final accumulator = OfficialFolderBatchAccumulator(
      folderId: normalizedFolderId,
      folderName: folderName,
      localTaggedWorkIds: activeDataset.taggedById.keys.toSet(),
      existingSnapshot: sameFolderExisting,
      previousSeenUntaggedIds: prevUntagged,
    );

    if (sameFolderExisting != null && accumulator.isAtTaggedCapacity) {
      ensureContextValid();
      return sameFolderExisting;
    }

    final batchGovernor =
        ctx.expectedFolderSource is AccountOfficialFolderSource
        ? _requestGovernor
        : null;
    final batchSiteOrigin = _currentNormalizedSiteOrigin();
    bool isBatchInactive() {
      try {
        ensureContextValid();
        return false;
      } catch (_) {
        return true;
      }
    }

    final fetchedComicsById = <int, ComicSimple>{};
    for (var offset = 0; offset < pageBudget; offset++) {
      ensureContextValid();
      final requestedPage = startPage + offset;
      final pageResult = await _runFolderRequestWithRetry(
        () async {
          try {
            if (batchGovernor != null) {
              return await batchGovernor.run(
                origin: batchSiteOrigin,
                action: () => ctx.expectedFolderSource.fetchFolderPage(
                  folderId,
                  requestedPage,
                ),
                isCurrent: () => !isBatchInactive(),
              );
            }
            return await ctx.expectedFolderSource.fetchFolderPage(
              folderId,
              requestedPage,
            );
          } on RecommendGovernorCancelledException {
            ensureContextValid();
            rethrow;
          }
        },
        ensureContextValid,
        shouldStopRetrying: batchGovernor != null
            ? () => batchGovernor.isCircuitOpen(batchSiteOrigin)
            : null,
      );
      ensureContextValid();

      if (fetchMissingTags) {
        for (final comic in pageResult.comics) {
          if (comic.id > 0) {
            fetchedComicsById[comic.id] = comic;
          }
        }
      }

      final outcome = accumulator.applyPage(
        requestedPage: requestedPage,
        pageResult: pageResult,
      );
      if (outcome.shouldReportProgress) {
        onProgress?.call(outcome.currentPage, outcome.maxPage);
        ensureContextValid();
      }
      if (!outcome.shouldContinue) {
        break;
      }
    }

    ensureContextValid();
    await _ensureTagMatching();
    ensureContextValid();
    final capture = accumulator.buildResult(
      capturedAtMs: _now().millisecondsSinceEpoch,
    );

    var finalSnapshot = capture.snapshot;
    var remainingUntagged = capture.seenUntaggedWorkIdsInMemory;
    if (fetchMissingTags && fetchedComicsById.isNotEmpty) {
      final enriched = await _enrichBatchMissingTags(
        baseSnapshot: capture.snapshot,
        comicsById: fetchedComicsById,
        localTaggedIds: _buildKnownFolderWorkIds(activeDataset),
        source: ctx.expectedFolderSource,
        activeStyleId: ctx.activeStyleId,
        scopeBefore: ctx.scopeBefore,
        ensureContextValid: ensureContextValid,
        ensureCheckpointContextValid: ctx.ensureCheckpointContextValid,
        cancelled: cancelled,
        confirmLargeTagLookup: confirmLargeTagLookup,
        onTagProgress: onTagProgress,
      );
      finalSnapshot = enriched.snapshot;
      remainingUntagged = enriched.remainingUntagged;
    }

    return _commitFolderSnapshot(
      snapshot: finalSnapshot,
      activeDataset: activeDataset,
      seenUntaggedInMemory: remainingUntagged,
      epoch: ctx.epoch,
      folderEpoch: ctx.folderEpoch,
      expectedDb: ctx.expectedDb,
      expectedStore: ctx.expectedStore,
      ensureContextValid: ensureContextValid,
      expectedStyleId: ctx.activeStyleId,
    );
  }

  /// Explicitly scans an entire official favorite folder from page 1 through
  /// its actual last page without the quick-snapshot 5-page / 500-ID limits,
  /// persisting a fresh atomic snapshot only after completion.
  ///
  /// When [maxBooks] is non-null, scans only the first N unique valid works in
  /// website order (newest first), stopping before any later page/item or tag
  /// lookup. `null` preserves the uncapped whole-folder behavior. When
  /// [fetchMissingTags] is `true`, sequentially requests public metadata tags
  /// for remaining unmatched works (never fetching images, reading history, or
  /// titles/URLs, and never issuing real site requests when a fake folder
  /// source is injected without [folderTagLoader]). If at least 100 detail
  /// requests remain after page/dedup resolution, [confirmLargeTagLookup] is
  /// called once before the first detail request. `true` reads all, `false`
  /// completes with local/cached data only, and `null` maps to the existing
  /// [RecommendFolderSessionChangedException] cancellation path. A null
  /// callback preserves the helper's prior behavior.
  Future<RecommendFolderSnapshot> captureEntireOfficialFolder({
    required int folderId,
    required String folderName,
    int? maxBooks,
    bool fetchMissingTags = true,
    bool Function()? cancelled,
    Future<bool?> Function(int missingCount)? confirmLargeTagLookup,
    void Function(int page, int maxPage)? onProgress,
    void Function(int done, int total)? onTagProgress,
  }) async {
    _syncStorageBinding();
    _ensureNotSwitchingStyle();
    if (_folderClearDepth > 0) {
      throw StateError('正在清除收藏夹快照，请稍候重试');
    }
    if (folderId < 0) {
      throw ArgumentError.value(folderId, 'folderId', 'must be >= 0');
    }
    if (maxBooks != null && (maxBooks < 1 || maxBooks > maxWholeFolderWorks)) {
      throw ArgumentError.value(
        maxBooks,
        'maxBooks',
        'must be between 1 and $maxWholeFolderWorks',
      );
    }

    final ctx = await _beginFolderCapture(cancelled: cancelled);
    final ensureContextValid = ctx.ensureContextValid;
    final activeDataset = ctx.activeDataset;
    final knownWorkIds = _buildKnownFolderWorkIds(activeDataset);
    final source = ctx.expectedFolderSource;
    final (:checkpoint, :checkCheckpointScope) = await _openFolderTagCheckpoint(
      source: source,
      scopeBefore: ctx.scopeBefore,
      activeStyleId: ctx.activeStyleId,
      folderId: folderId,
      maxBooks: maxBooks,
      ensureCheckpointContextValid: ctx.ensureCheckpointContextValid,
      cancelled: cancelled,
      openStore: fetchMissingTags,
    );
    ensureContextValid();
    final sharedCache = fetchMissingTags ? _tagCache : null;
    final siteOrigin = _currentNormalizedSiteOrigin();
    if (sharedCache != null && siteOrigin.isNotEmpty) {
      try {
        await sharedCache.load();
      } catch (_) {
        // Disposable tag cache load failure must not abort folder scan.
      }
      ensureContextValid();
    }
    // A verified checkpoint has per-card revisions and expiry. Do not fall
    // back to the older unversioned snapshot when one of those checks fails.
    final cachedTags = fetchMissingTags && checkpoint == null
        ? _buildReusableFetchedTags(
            folderId: folderId,
            activeStyleId: ctx.activeStyleId,
            scopeBefore: ctx.scopeBefore,
            knownWorkIds: knownWorkIds,
          )
        : const <int, List<String>>{};

    bool isCaptureInactive() {
      try {
        ensureContextValid();
        return false;
      } catch (_) {
        return true;
      }
    }

    final governor = source is AccountOfficialFolderSource
        ? _requestGovernor
        : null;
    final Future<FetchComicResult> Function(int page) rawReadPage =
        source is AccountOfficialFolderSource
        ? source.favoritePageReader(folderId, cancelled: isCaptureInactive)
        : (int page) => source.fetchFolderPage(folderId, page);

    final nowAtStart = _now();
    _FolderPageResumeCache? pageCache;
    if (ctx.scopeBefore.isNotEmpty) {
      final existingCache = _cachedFolderPageResume;
      if (existingCache != null &&
          existingCache.matches(
            scopeKey: ctx.scopeBefore,
            styleId: ctx.activeStyleId,
            folderId: folderId,
            maxBooks: maxBooks,
            now: nowAtStart,
          )) {
        pageCache = existingCache;
      } else {
        pageCache = _FolderPageResumeCache(
          scopeKey: ctx.scopeBefore,
          styleId: ctx.activeStyleId,
          folderId: folderId,
          maxBooks: maxBooks,
          createdAt: nowAtStart,
        );
        _cachedFolderPageResume = pageCache;
      }
    }

    Future<void> hydratePageTags(FetchComicResult pageResult) async {
      if (sharedCache != null &&
          siteOrigin.isNotEmpty &&
          pageResult.comics.isNotEmpty) {
        try {
          await sharedCache.lookupEntryBatchAsync(
            siteOrigin,
            pageResult.comics.map((comic) => comic.id),
            nowMs: _now().millisecondsSinceEpoch,
          );
        } catch (_) {
          // Disposable tag cache lookup failure must not abort folder scan.
        }
        ensureContextValid();
      }
    }

    Future<FetchComicResult> readPage(int page) async {
      ensureContextValid();
      final cachedPage = pageCache?.pages[page];
      if (cachedPage != null) {
        await hydratePageTags(cachedPage);
        return cachedPage;
      }
      try {
        final result = await _runFolderRequestWithRetry(
          () => governor != null
              ? governor.run(
                  origin: siteOrigin,
                  action: () => rawReadPage(page),
                  isCurrent: () => !isCaptureInactive(),
                )
              : rawReadPage(page),
          ensureContextValid,
          shouldStopRetrying: governor != null
              ? () => governor.isCircuitOpen(siteOrigin)
              : null,
        );
        ensureContextValid();
        if (result.currentPage == page &&
            (page == 1 || result.comics.isNotEmpty)) {
          pageCache?.pages[page] = result;
        }
        await hydratePageTags(result);
        return result;
      } catch (_) {
        ensureContextValid();
        rethrow;
      }
    }

    final readMetadata = fetchMissingTags
        ? _buildWholeFolderMetadataReader(
            source: source,
            ensureContextValid: ensureContextValid,
            ensureCheckpointContextValid: ctx.ensureCheckpointContextValid,
          )
        : null;

    final sharedCacheBatcher = _SharedTagCacheBatcher(
      sharedCache: sharedCache,
      siteOrigin: siteOrigin,
      nowMs: () => _now().millisecondsSinceEpoch,
    );
    List<String>? resolveCachedTags(ComicSimple comic) {
      final fromCheckpoint = checkpoint?.lookup(comic);
      if (fromCheckpoint != null) {
        return fromCheckpoint;
      }
      if (sharedCache != null && siteOrigin.isNotEmpty) {
        final fromShared = sharedCache.lookupEntry(
          siteOrigin,
          comic.id,
          nowMs: _now().millisecondsSinceEpoch,
        );
        if (fromShared != null && fromShared.tagsFetched) {
          return fromShared.tags;
        }
      }
      return null;
    }

    final Future<List<String>> Function(int id)? readTags = readMetadata != null
        ? (int id) async {
            final meta = await readMetadata(id);
            final normalized = normalizeRecommendTagList(meta.tags);
            await sharedCacheBatcher.record(
              id: id,
              normalizedTags: normalized,
              pageCount: meta.pageCount,
              favoriteCount: meta.favoriteCount,
              confirmedEmpty: meta.confirmedEmpty,
              transientError: meta.transientError,
            );
            return normalized;
          }
        : null;

    late final RecommendFolderSnapshot scanned;
    try {
      scanned = await scanWholeFolder(
        folderId: folderId,
        folderName: folderName,
        readPage: readPage,
        localTaggedIds: knownWorkIds,
        checkActive: ensureContextValid,
        maxBooks: maxBooks,
        cachedTags: cachedTags,
        readTags: readTags,
        confirmLargeTagLookup: confirmLargeTagLookup,
        onProgress: onProgress,
        onTagProgress: onTagProgress,
        resolveCachedTags:
            (checkpoint != null ||
                (sharedCache != null && siteOrigin.isNotEmpty))
            ? resolveCachedTags
            : null,
        onTagsFetched: checkpoint != null
            ? (id, tags) async {
                await checkpoint.record(
                  id,
                  tags,
                  checkScope: checkCheckpointScope,
                );
              }
            : null,
        flushCheckpoint: () async {
          await sharedCacheBatcher.flush();
          if (checkpoint != null) {
            await checkpoint.flush(checkScope: checkCheckpointScope);
          }
        },
      );
    } on RecommendGovernorCircuitOpenException catch (error, stack) {
      // Preserve the original folder request failure after the governor trips.
      final cause = error.cause;
      if (cause != null) Error.throwWithStackTrace(cause, stack);
      rethrow;
    } on WholeFolderTagLookupCancelledException {
      await sharedCacheBatcher.flush();
      throw const RecommendFolderSessionChangedException();
    }
    await sharedCacheBatcher.flush();

    ensureContextValid();
    await _ensureTagMatching();
    ensureContextValid();

    final stamped = RecommendFolderSnapshot(
      folderId: scanned.folderId,
      folderName: scanned.folderName,
      taggedWorkIds: scanned.taggedWorkIds,
      untaggedWorkIds: scanned.untaggedWorkIds,
      missingTagCount: scanned.missingTagCount,
      fetchedPages: scanned.fetchedPages,
      maxPage: scanned.maxPage,
      capturedAtMs: _now().millisecondsSinceEpoch,
      wholeFolder: true,
      maxBooks: scanned.maxBooks,
      fetchedTags: scanned.fetchedTags,
    );
    final limitError = validateWholeFolderSnapshotLimits(stamped);
    if (limitError != null) {
      throw StateError(limitError);
    }

    final committed = await _commitFolderSnapshot(
      snapshot: stamped,
      activeDataset: activeDataset,
      seenUntaggedInMemory: const <int>{},
      epoch: ctx.epoch,
      folderEpoch: ctx.folderEpoch,
      expectedDb: ctx.expectedDb,
      expectedStore: ctx.expectedStore,
      ensureContextValid: ensureContextValid,
      expectedStyleId: ctx.activeStyleId,
      wholeFolderScopeKey: ctx.scopeBefore,
      wholeFolderStyleId: ctx.activeStyleId,
    );
    if (identical(_cachedFolderPageResume, pageCache)) {
      _cachedFolderPageResume = null;
    }
    return committed;
  }

  Future<
    ({FolderTagCheckpoint? checkpoint, void Function() checkCheckpointScope})
  >
  _openFolderTagCheckpoint({
    required OfficialFolderSource source,
    required String scopeBefore,
    required String activeStyleId,
    required int folderId,
    int? maxBooks,
    required void Function() ensureCheckpointContextValid,
    bool Function()? cancelled,
    bool openStore = true,
  }) async {
    final FolderTagCheckpointScopeSource? scopeSource = switch (source) {
      FolderTagCheckpointScopeSource value => value,
      _ => null,
    };
    final verifiedScope = scopeSource?.verifiedFolderTagCheckpointScope;
    final checkpointScope = scopeBefore.isEmpty
        ? null
        : folderTagCheckpointScopeKey(
            verifiedAccountSiteScope: verifiedScope,
            styleId: activeStyleId,
            folderId: folderId,
            maxBooks: maxBooks,
          );
    void checkCheckpointScope() {
      ensureCheckpointContextValid();
      if (scopeSource != null &&
          scopeSource.verifiedFolderTagCheckpointScope != verifiedScope) {
        throw const RecommendFolderSessionChangedException();
      }
    }

    void checkCheckpointOpenScope() {
      checkCheckpointScope();
      if (cancelled?.call() == true) {
        throw const RecommendFolderSessionChangedException();
      }
    }

    final checkpointStore = _folderCheckpointStore;
    final checkpoint =
        openStore && checkpointScope != null && checkpointStore != null
        ? await checkpointStore.open(
            scopeKey: checkpointScope,
            checkScope: checkCheckpointOpenScope,
            nowMs: () => _now().millisecondsSinceEpoch,
          )
        : null;
    return (checkpoint: checkpoint, checkCheckpointScope: checkCheckpointScope);
  }

  Future<({RecommendFolderSnapshot snapshot, Set<int> remainingUntagged})>
  _enrichBatchMissingTags({
    required RecommendFolderSnapshot baseSnapshot,
    required Map<int, ComicSimple> comicsById,
    required Set<int> localTaggedIds,
    required OfficialFolderSource source,
    required String activeStyleId,
    required String scopeBefore,
    required void Function() ensureContextValid,
    required void Function() ensureCheckpointContextValid,
    bool Function()? cancelled,
    Future<bool?> Function(int missingCount)? confirmLargeTagLookup,
    void Function(int done, int total)? onTagProgress,
  }) async {
    final readMetadata = _buildWholeFolderMetadataReader(
      source: source,
      ensureContextValid: ensureContextValid,
      ensureCheckpointContextValid: ensureCheckpointContextValid,
    );
    if (readMetadata == null) {
      return (
        snapshot: baseSnapshot,
        remainingUntagged: comicsById.keys
            .where((id) => !localTaggedIds.contains(id))
            .toSet(),
      );
    }

    final (:checkpoint, :checkCheckpointScope) = await _openFolderTagCheckpoint(
      source: source,
      scopeBefore: scopeBefore,
      activeStyleId: activeStyleId,
      folderId: baseSnapshot.folderId,
      ensureCheckpointContextValid: ensureCheckpointContextValid,
      cancelled: cancelled,
    );
    ensureContextValid();

    final sharedCache = _tagCache;
    final siteOrigin = _currentNormalizedSiteOrigin();
    var sharedCacheHits = const <int, ComicTagCacheEntry>{};
    if (sharedCache != null && siteOrigin.isNotEmpty && comicsById.isNotEmpty) {
      try {
        await sharedCache.load();
        ensureContextValid();
        sharedCacheHits = await sharedCache.lookupEntryBatchAsync(
          siteOrigin,
          comicsById.keys,
          nowMs: _now().millisecondsSinceEpoch,
        );
      } catch (error) {
        if (_shouldAbortOnTagLookupError(error)) {
          rethrow;
        }
        // Disposable shared tag cache lookup failure must not abort batch scan.
      }
      ensureContextValid();
    }

    final cachedTags = checkpoint == null
        ? _buildReusableFetchedTags(
            folderId: baseSnapshot.folderId,
            activeStyleId: activeStyleId,
            scopeBefore: scopeBefore,
            knownWorkIds: localTaggedIds,
          )
        : const <int, List<String>>{};

    final matchedIds = <int>{...baseSnapshot.taggedWorkIds};
    final fetchedTags = <int, List<String>>{...baseSnapshot.fetchedTags};
    final unmatchedIds = <int>{};
    final negativeCachedIds = <int>{};
    for (final entry in comicsById.entries) {
      final id = entry.key;
      if (localTaggedIds.contains(id) || matchedIds.contains(id)) {
        continue;
      }
      final fromCheckpoint = checkpoint?.lookup(entry.value);
      final sharedHit = sharedCacheHits[id];
      final rawCached =
          fromCheckpoint ??
          (sharedHit != null && sharedHit.tagsFetched
              ? sharedHit.tags
              : cachedTags[id]);
      if (rawCached != null) {
        final normalized = normalizeRecommendTagList(rawCached);
        if (normalized.isNotEmpty) {
          fetchedTags[id] = normalized;
          if (matchedIds.length < maxRecommendFolderWorkIds) {
            matchedIds.add(id);
          }
        } else {
          unmatchedIds.add(id);
          negativeCachedIds.add(id);
        }
      } else {
        unmatchedIds.add(id);
      }
    }

    final sharedCacheBatcher = _SharedTagCacheBatcher(
      sharedCache: sharedCache,
      siteOrigin: siteOrigin,
      nowMs: () => _now().millisecondsSinceEpoch,
    );

    Future<void> fetchPending(List<int> pendingIds) async {
      final total = pendingIds.length;
      try {
        for (var i = 0; i < total; i++) {
          ensureContextValid();
          final id = pendingIds[i];
          final meta = await readMetadata(id);
          final normalized = normalizeRecommendTagList(meta.tags);
          await sharedCacheBatcher.record(
            id: id,
            normalizedTags: normalized,
            pageCount: meta.pageCount,
            favoriteCount: meta.favoriteCount,
            confirmedEmpty: meta.confirmedEmpty,
            transientError: meta.transientError,
          );
          if (normalized.isNotEmpty) {
            fetchedTags[id] = normalized;
            unmatchedIds.remove(id);
            if (matchedIds.length < maxRecommendFolderWorkIds) {
              matchedIds.add(id);
            }
            await checkpoint?.record(
              id,
              normalized,
              checkScope: checkCheckpointScope,
            );
          }
          ensureContextValid();
          onTagProgress?.call(i + 1, total);
          ensureContextValid();
        }
      } catch (_) {
        try {
          await sharedCacheBatcher.flush();
        } catch (_) {}
        try {
          await checkpoint?.flush(checkScope: checkCheckpointScope);
        } catch (_) {}
        rethrow;
      }
    }

    final pendingIds =
        unmatchedIds.where((id) => !negativeCachedIds.contains(id)).toList()
          ..sort();
    if (pendingIds.isNotEmpty) {
      final total = pendingIds.length;
      if (total >= 100 && confirmLargeTagLookup != null) {
        ensureContextValid();
        final shouldRead = await confirmLargeTagLookup(total);
        ensureContextValid();
        if (shouldRead == null) {
          await sharedCacheBatcher.flush();
          await checkpoint?.flush(checkScope: checkCheckpointScope);
          throw const RecommendFolderSessionChangedException();
        }
        if (shouldRead) {
          await fetchPending(pendingIds);
        }
      } else {
        await fetchPending(pendingIds);
      }
    }

    await sharedCacheBatcher.flush();
    await checkpoint?.flush(checkScope: checkCheckpointScope);
    ensureContextValid();

    final sortedIds = matchedIds.toList()..sort();
    final sortedUntaggedIds =
        (unmatchedIds.where((id) => id > 0 && !matchedIds.contains(id)).toList()
              ..sort())
            .take(maxRecommendUntaggedFolderExclusionIds)
            .toList(growable: false);
    final updatedSnapshot = RecommendFolderSnapshot(
      folderId: baseSnapshot.folderId,
      folderName: baseSnapshot.folderName,
      taggedWorkIds: List<int>.unmodifiable(sortedIds),
      untaggedWorkIds: List<int>.unmodifiable(sortedUntaggedIds),
      missingTagCount: unmatchedIds.length,
      fetchedPages: baseSnapshot.fetchedPages,
      maxPage: baseSnapshot.maxPage,
      capturedAtMs: _now().millisecondsSinceEpoch,
      wholeFolder: baseSnapshot.wholeFolder,
      maxBooks: baseSnapshot.maxBooks,
      fetchedTags: sanitizeRecommendFolderFetchedTags(
        fetchedTags,
        allowedWorkIds: matchedIds,
      ),
    );
    return (
      snapshot: updatedSnapshot,
      remainingUntagged: Set<int>.unmodifiable(unmatchedIds),
    );
  }

  Set<int> _buildKnownFolderWorkIds(RecommendLocalDataset activeDataset) {
    final knownIds = activeDataset.taggedById.keys.toSet();
    for (final entry in _stored.feedback.values) {
      if (entry.isValid) {
        knownIds.add(entry.workId);
      }
    }
    return knownIds;
  }

  Map<int, List<String>> _buildReusableFetchedTags({
    required int folderId,
    required String activeStyleId,
    required String scopeBefore,
    required Set<int> knownWorkIds,
  }) {
    final cachedTags = <int, List<String>>{};
    final existing = _stored.folderSnapshot;
    final sameScope =
        scopeBefore.isNotEmpty &&
        _lastWholeFolderScopeKey != null &&
        _lastWholeFolderScopeKey == scopeBefore &&
        _lastWholeFolderStyleId == activeStyleId &&
        _lastWholeFolderId == folderId;
    if (existing != null &&
        existing.wholeFolder &&
        existing.folderId == folderId &&
        sameScope) {
      for (final entry in existing.fetchedTags.entries) {
        final id = entry.key;
        if (id > 0 && !knownWorkIds.contains(id) && entry.value.isNotEmpty) {
          cachedTags[id] = entry.value;
        }
      }
    }
    return cachedTags;
  }

  bool _shouldAbortOnTagLookupError(Object error) {
    if (error is RecommendFolderNotLoggedInException ||
        error is RecommendFolderSessionChangedException ||
        error is WholeFolderTagLookupCancelledException ||
        error is RecommendStorageException ||
        error is DatabaseException) {
      return true;
    }
    if (error is SocketException ||
        error is HttpException ||
        error is HandshakeException ||
        error is TimeoutException ||
        error is site.SiteCrossOriginException ||
        error is site.SiteChallengeException ||
        error is RecommendGovernorCircuitOpenException ||
        error is RecommendGovernorCancelledException) {
      return true;
    }
    if (error is site.SiteHttpException) {
      return error.statusCode != 404 && error.statusCode != 410;
    }
    if (error is ClientException) {
      return true;
    }
    if (error is StateError) {
      final text = error.toString();
      if (text.contains('安全上限') ||
          text.contains('maxWholeFolderWorks') ||
          text.contains('风格') ||
          text.contains('开启') ||
          text.contains('正在清除')) {
        return true;
      }
    }
    return false;
  }

  Future<T> _runFolderRequestWithRetry<T>(
    Future<T> Function() action,
    void Function() ensureContextValid, {
    bool Function()? shouldStopRetrying,
  }) {
    bool isInactive() {
      try {
        ensureContextValid();
        return false;
      } catch (_) {
        return true;
      }
    }

    return runWithFolderAnalysisRetry<T>(
      action,
      isCancelled: isInactive,
      onCancelled: ensureContextValid,
      shouldStopRetrying: shouldStopRetrying,
      baseDelay: _retryBaseDelay,
    );
  }

  Future<
    ({
      List<String> tags,
      int? pageCount,
      int? favoriteCount,
      bool confirmedEmpty,
      bool transientError,
    })
  >
  Function(int id)?
  _buildWholeFolderMetadataReader({
    required OfficialFolderSource source,
    required void Function() ensureContextValid,
    required void Function() ensureCheckpointContextValid,
  }) {
    final injectedTagLoader = _folderTagLoader;
    if (injectedTagLoader != null) {
      return (int id) async {
        ensureContextValid();
        try {
          final tags = await _runFolderRequestWithRetry(
            () => injectedTagLoader(id),
            ensureContextValid,
          );
          ensureCheckpointContextValid();
          final normalized = normalizeRecommendTagList(tags);
          return (
            tags: normalized,
            pageCount: null,
            favoriteCount: null,
            confirmedEmpty: normalized.isEmpty,
            transientError: false,
          );
        } catch (error) {
          ensureCheckpointContextValid();
          if (_shouldAbortOnTagLookupError(error)) {
            rethrow;
          }
          return const (
            tags: <String>[],
            pageCount: null,
            favoriteCount: null,
            confirmedEmpty: false,
            transientError: true,
          );
        }
      };
    }
    if (source is AccountOfficialFolderSource) {
      final governor = _requestGovernor;
      final siteOrigin = _currentNormalizedSiteOrigin();
      var fetchedAny = false;
      bool isActive() {
        try {
          ensureContextValid();
          return true;
        } catch (_) {
          return false;
        }
      }

      return (int id) async {
        ensureContextValid();
        if (governor == null && fetchedAny) {
          await Future<void>.delayed(_productionTagFetchDelay);
          ensureContextValid();
        }
        fetchedAny = true;
        try {
          final metadata = await _runFolderRequestWithRetry(
            () => governor != null
                ? governor.run(
                    origin: siteOrigin,
                    action: () => source.fetchComicMetadata(id),
                    isCurrent: isActive,
                  )
                : source.fetchComicMetadata(id),
            ensureContextValid,
            shouldStopRetrying: governor != null
                ? () => governor.isCircuitOpen(siteOrigin)
                : null,
          );
          ensureCheckpointContextValid();
          return (
            tags: metadata.tags,
            pageCount: metadata.pageCount,
            favoriteCount: metadata.favoriteCount,
            confirmedEmpty: metadata.confirmedEmpty,
            transientError: false,
          );
        } catch (error) {
          ensureCheckpointContextValid();
          if (_shouldAbortOnTagLookupError(error)) {
            rethrow;
          }
          return const (
            tags: <String>[],
            pageCount: null,
            favoriteCount: null,
            confirmedEmpty: false,
            transientError: true,
          );
        }
      };
    }
    return null;
  }

  Future<void> _persistFolderTask(FolderAnalysisTaskState next) async {
    _folderTask = next;
    _folderTaskLoaded = true;
    notifyListeners();
    try {
      await _folderTaskStore?.save(next);
      if (_folderTaskPersistenceIssue != null) {
        _folderTaskPersistenceIssue = null;
        notifyListeners();
      }
    } catch (_) {
      _folderTaskPersistenceIssue = '本地进度保存失败，离开应用后可能无法恢复';
      notifyListeners();
    }
  }

  /// Loads persisted folder analysis task state (read-only local I/O, zero
  /// network requests). Unfinished tasks from a prior session remain paused
  /// until the user explicitly taps Resume.
  Future<FolderAnalysisTaskState?> loadFolderAnalysisTask({
    bool forceReload = false,
  }) async {
    _syncStorageBinding();
    if (_folderTaskRunning) {
      return _folderTask;
    }
    if (_folderTaskLoaded && !forceReload) {
      return _folderTask;
    }
    final store = _folderTaskStore;
    if (store == null) {
      _folderTaskLoaded = true;
      return _folderTask;
    }
    try {
      final loaded = await store.load();
      if (!_folderTaskRunning) {
        _folderTask = loaded;
        _folderTaskLoaded = true;
        notifyListeners();
      }
      return _folderTask;
    } catch (_) {
      _folderTaskPersistenceIssue = '本地进度读取失败，无法确认是否有未完成任务';
      _folderTaskLoaded = true;
      notifyListeners();
      return _folderTask;
    }
  }

  /// Best-effort flush on app lifecycle pause/inactive.
  Future<void> flushFolderAnalysisTaskBestEffort() async {
    final current = _folderTask;
    if (current == null) return;
    try {
      await _folderTaskStore?.save(current);
    } catch (_) {
      _folderTaskPersistenceIssue = '本地进度保存失败，离开应用后可能无法恢复';
      notifyListeners();
    }
  }

  /// Explicitly starts a recoverable in-process async folder analysis task.
  ///
  /// The task runs on this singleton controller so users can leave the screen
  /// while progress continues and checkpoints persist locally.
  Future<FolderAnalysisTaskState> startFolderAnalysisTask({
    required int folderId,
    required String folderName,
    FolderAnalysisScopeMode mode = FolderAnalysisScopeMode.wholeFolder,
    int? maxBooks,
    bool fetchMissingTags = true,
    int startPage = 1,
    int? maxPages,
    bool appendToExisting = false,
  }) async {
    _syncStorageBinding();
    _ensureNotSwitchingStyle();
    await ensureOptInLoaded();
    if (!_stored.enabled) {
      throw StateError('请先开启阅读偏好');
    }
    if (_folderTaskRunning) {
      return _folderTask!;
    }
    _folderTaskRunning = true;
    final nowMs = _now().millisecondsSinceEpoch;
    final taskId = 'fa_${nowMs}_${++_folderTaskIdSeq}';
    final initial = FolderAnalysisTaskState(
      taskId: taskId,
      styleId: _stored.activeStyleId,
      folderId: folderId < 0 ? 0 : folderId,
      folderName: sanitizeRecommendFolderName(folderName, folderId: folderId),
      mode: mode,
      maxBooks: mode == FolderAnalysisScopeMode.latestWorks ? maxBooks : null,
      fetchMissingTags: fetchMissingTags,
      startPage: startPage < 1 ? 1 : startPage,
      maxPages: maxPages,
      appendToExisting: appendToExisting,
      stage: FolderAnalysisStage.queued,
      startedAtMs: nowMs,
      updatedAtMs: nowMs,
    );
    await _persistFolderTask(initial);
    unawaited(_executeFolderAnalysisTask(initial));
    return initial;
  }

  /// Resumes a persisted unfinished or retryable failed folder analysis task.
  Future<void> resumeFolderAnalysisTask() async {
    _syncStorageBinding();
    _ensureNotSwitchingStyle();
    if (_folderTaskRunning) return;
    final current =
        _folderTask ?? await loadFolderAnalysisTask(forceReload: true);
    if (_folderTaskRunning) return;
    if (current == null || current.stage == FolderAnalysisStage.completed) {
      return;
    }
    await ensureOptInLoaded();
    if (_folderTaskRunning) return;
    if (!_stored.enabled) {
      throw StateError('请先开启阅读偏好');
    }
    if (!_stored.styleNames.containsKey(current.styleId)) {
      _folderTask = null;
      _folderTaskLoaded = true;
      notifyListeners();
      try {
        await _folderTaskStore?.clear();
      } catch (_) {}
      throw StateError('任务所属风格已删除，已清理无法恢复的收藏夹分析任务');
    }
    if (current.styleId != _stored.activeStyleId) {
      await switchStyle(current.styleId);
      if (_folderTaskRunning) return;
      if (_stored.activeStyleId != current.styleId) {
        throw StateError('未能切回任务所属风格，已阻止跨风格恢复任务');
      }
    }
    _folderTaskRunning = true;
    final next = current.copyWith(
      stage: FolderAnalysisStage.queued,
      cancelled: false,
      failureKind: FolderAnalysisFailureKind.none,
      failureReason: '',
      updatedAtMs: _now().millisecondsSinceEpoch,
    );
    await _persistFolderTask(next);
    unawaited(_executeFolderAnalysisTask(next));
  }

  /// Requests cancellation of the active or paused folder analysis task.
  Future<void> cancelFolderAnalysisTask() async {
    _folderTaskCancelRequested = true;
    final completer = _largeTagConfirmCompleter;
    if (completer != null && !completer.isCompleted) {
      completer.complete(null);
    }
    final current = _folderTask;
    if (current != null && current.isUnfinished) {
      final cancelledState = current.copyWith(
        stage: FolderAnalysisStage.cancelled,
        cancelled: true,
        failureKind: FolderAnalysisFailureKind.cancelled,
        failureReason: '已取消分析',
        updatedAtMs: _now().millisecondsSinceEpoch,
      );
      await _persistFolderTask(cancelledState);
    }
  }

  /// Supplies the user's decision when the task hits the large-batch (>= 100)
  /// tag lookup confirmation gate.
  void respondToLargeTagLookup(bool? decision) {
    final completer = _largeTagConfirmCompleter;
    if (completer != null && !completer.isCompleted) {
      completer.complete(decision);
    }
  }

  /// Dismisses a terminal (completed/cancelled/failed) task banner.
  Future<void> dismissFolderAnalysisTask() async {
    if (_folderTaskRunning) return;
    _folderTask = null;
    _folderTaskLoaded = true;
    notifyListeners();
    try {
      await _folderTaskStore?.clear();
      _folderTaskPersistenceIssue = null;
    } catch (_) {
      _folderTaskPersistenceIssue = '本地任务状态清理失败';
    }
    notifyListeners();
  }

  Future<void> _executeFolderAnalysisTask(
    FolderAnalysisTaskState initial,
  ) async {
    final runToken = ++_folderTaskRunToken;
    _folderTaskRunning = true;
    _folderTaskCancelRequested = false;
    _lastTagPersistCount = 0;
    var confirmDismissed = false;

    bool isCancelled() =>
        _folderTaskCancelRequested ||
        confirmDismissed ||
        runToken != _folderTaskRunToken;

    Future<void> updateTask(FolderAnalysisTaskState next) async {
      if (runToken != _folderTaskRunToken) return;
      await _persistFolderTask(next);
    }

    var state = initial.copyWith(
      stage: FolderAnalysisStage.scanningPages,
      updatedAtMs: _now().millisecondsSinceEpoch,
    );
    await updateTask(state);

    try {
      final isWhole =
          state.mode == FolderAnalysisScopeMode.wholeFolder ||
          state.mode == FolderAnalysisScopeMode.latestWorks;

      Future<bool?> confirmLarge(int missingCount) async {
        if (isCancelled()) return null;
        if (state.largeTagConfirmed != null) {
          return state.largeTagConfirmed;
        }
        final completer = Completer<bool?>();
        _largeTagConfirmCompleter = completer;
        state = state.copyWith(
          stage: FolderAnalysisStage.awaitingLargeTagConfirmation,
          tagsTotal: missingCount,
          totalCount: missingCount,
          completedCount: 0,
          updatedAtMs: _now().millisecondsSinceEpoch,
        );
        await updateTask(state);
        final decision = await completer.future;
        if (identical(_largeTagConfirmCompleter, completer)) {
          _largeTagConfirmCompleter = null;
        }
        if (isCancelled() || decision == null) {
          confirmDismissed = true;
          return null;
        }
        state = state.copyWith(
          largeTagConfirmed: decision,
          stage: decision
              ? FolderAnalysisStage.fetchingTags
              : FolderAnalysisStage.committing,
          updatedAtMs: _now().millisecondsSinceEpoch,
        );
        await updateTask(state);
        return decision;
      }

      void onPageProgress(int currentPage, int maxPage) {
        if (isCancelled()) return;
        state = state.copyWith(
          stage: FolderAnalysisStage.scanningPages,
          pagesDone: currentPage,
          maxPage: maxPage,
          completedCount: currentPage,
          totalCount: maxPage,
          updatedAtMs: _now().millisecondsSinceEpoch,
        );
        unawaited(_persistFolderTask(state));
      }

      void onTagProgress(int done, int total) {
        if (isCancelled()) return;
        state = state.copyWith(
          stage: FolderAnalysisStage.fetchingTags,
          tagsDone: done,
          tagsTotal: total,
          completedCount: done,
          totalCount: total,
          updatedAtMs: _now().millisecondsSinceEpoch,
        );
        final shouldPersist =
            done == 1 || done == total || done - _lastTagPersistCount >= 4;
        if (shouldPersist) {
          _lastTagPersistCount = done;
          unawaited(_persistFolderTask(state));
        } else {
          _folderTask = state;
          notifyListeners();
        }
      }

      var rateLimitRetries = 0;
      late final RecommendFolderSnapshot snapshot;
      while (true) {
        try {
          snapshot = isWhole
              ? await captureEntireOfficialFolder(
                  folderId: state.folderId,
                  folderName: state.folderName,
                  maxBooks: state.mode == FolderAnalysisScopeMode.latestWorks
                      ? state.maxBooks
                      : null,
                  fetchMissingTags: state.fetchMissingTags,
                  confirmLargeTagLookup: state.fetchMissingTags
                      ? confirmLarge
                      : null,
                  cancelled: isCancelled,
                  onProgress: onPageProgress,
                  onTagProgress: onTagProgress,
                )
              : await captureOfficialFolderBatch(
                  folderId: state.folderId,
                  folderName: state.folderName,
                  startPage: state.startPage,
                  appendToExisting: state.appendToExisting,
                  maxPages:
                      state.maxPages ??
                      (state.mode == FolderAnalysisScopeMode.batchUpTo5
                          ? maxRecommendFolderBatchPages
                          : 1),
                  fetchMissingTags: state.fetchMissingTags,
                  confirmLargeTagLookup: state.fetchMissingTags
                      ? confirmLarge
                      : null,
                  cancelled: isCancelled,
                  onProgress: onPageProgress,
                  onTagProgress: onTagProgress,
                );
          break;
        } catch (error) {
          if (isCancelled() ||
              error is WholeFolderTagLookupCancelledException ||
              !isRateLimitedFolderAnalysisError(error) ||
              rateLimitRetries >= _maxRateLimitAutoRetries) {
            rethrow;
          }
          final govRemaining = _requestGovernor?.remainingCooldown(
            _currentNormalizedSiteOrigin(),
          );
          if (govRemaining != null &&
              govRemaining > folderAnalysisMaxRateLimitAutoRetryDelay) {
            rethrow;
          }
          rateLimitRetries++;
          final wait = computeFolderAnalysisRateLimitWait(
            failedAttempt: rateLimitRetries,
            retryAfter: folderAnalysisRetryAfter(error),
            governorRemaining: govRemaining,
            baseDelay: _rateLimitAutoRetryBaseDelay,
          );
          final completedWait = await _waitForRateLimitAutoRetry(
            wait: wait,
            attempt: rateLimitRetries,
            maxAttempts: _maxRateLimitAutoRetries,
            isCancelled: isCancelled,
            onCountdown: (int remainingSeconds) {
              state = state.copyWith(
                failureKind: FolderAnalysisFailureKind.none,
                failureReason: remainingSeconds > 0
                    ? '触发限流（HTTP 429），$remainingSeconds 秒后自动续传（第 $rateLimitRetries/$_maxRateLimitAutoRetries 次）'
                    : '限流冷却结束，正在断点续传（第 $rateLimitRetries/$_maxRateLimitAutoRetries 次）',
                updatedAtMs: _now().millisecondsSinceEpoch,
              );
              _folderTask = state;
              notifyListeners();
            },
          );
          if (!completedWait) {
            throw const WholeFolderTagLookupCancelledException();
          }
          state = state.copyWith(
            failureKind: FolderAnalysisFailureKind.none,
            failureReason: '',
            updatedAtMs: _now().millisecondsSinceEpoch,
          );
          await updateTask(state);
        }
      }

      if (isCancelled()) {
        await updateTask(
          state.copyWith(
            stage: FolderAnalysisStage.cancelled,
            cancelled: true,
            failureKind: FolderAnalysisFailureKind.cancelled,
            failureReason: '已取消分析',
            updatedAtMs: _now().millisecondsSinceEpoch,
          ),
        );
        return;
      }

      await updateTask(
        state.copyWith(
          stage: FolderAnalysisStage.completed,
          completedCount: snapshot.matchedTaggedCount,
          totalCount: snapshot.totalFetchedCount,
          pagesDone: snapshot.fetchedPages,
          maxPage: snapshot.maxPage,
          matchedTaggedCount: snapshot.matchedTaggedCount,
          fetchedTagCount: snapshot.fetchedTags.length,
          missingTagCount: snapshot.missingTagCount,
          cancelled: false,
          failureKind: FolderAnalysisFailureKind.none,
          failureReason: '',
          updatedAtMs: _now().millisecondsSinceEpoch,
        ),
      );
    } catch (error) {
      if (isCancelled() || error is WholeFolderTagLookupCancelledException) {
        await updateTask(
          state.copyWith(
            stage: FolderAnalysisStage.cancelled,
            cancelled: true,
            failureKind: FolderAnalysisFailureKind.cancelled,
            failureReason: '已取消分析',
            updatedAtMs: _now().millisecondsSinceEpoch,
          ),
        );
        return;
      }
      final classified = classifyFolderAnalysisFailure(
        error,
        stage: state.stage,
      );
      await updateTask(
        state.copyWith(
          stage: classified.kind == FolderAnalysisFailureKind.cancelled
              ? FolderAnalysisStage.cancelled
              : FolderAnalysisStage.failed,
          cancelled: classified.kind == FolderAnalysisFailureKind.cancelled,
          failureKind: classified.kind,
          failureReason: classified.reason,
          updatedAtMs: _now().millisecondsSinceEpoch,
        ),
      );
    } finally {
      if (runToken == _folderTaskRunToken) {
        _folderTaskRunning = false;
        _largeTagConfirmCompleter = null;
        notifyListeners();
      }
    }
  }

  /// Clears only the saved official folder snapshot.
  Future<void> clearFolderSnapshot() async {
    _syncStorageBinding();
    _ensureNotSwitchingStyle();
    final styleEpoch = _styleEpoch;
    final expectedStore = _store;
    final expectedDb = _boundDb;
    _folderEpoch++;
    _folderClearDepth++;
    try {
      final saved = await _store.clearFolderSnapshot();
      if (styleEpoch != _styleEpoch ||
          _styleTransitionDepth > 0 ||
          (_tracksDefaultStorage && !identical(_boundDb, expectedDb)) ||
          !identical(_store, expectedStore)) {
        throw StateError('偏好风格已切换，已忽略过期操作');
      }
      _folderEpoch++;
      _stored = saved;
      _storageIssue = null;
      _seenUntaggedFolderIdsInMemory = const <int>{};
      await _clearFolderTagCheckpointBestEffort();
      _clearWholeFolderScope();
      if (_stored.enabled && _dataset != null) {
        _recomputeRanking();
      }
    } on RecommendStorageException catch (error) {
      if (styleEpoch == _styleEpoch &&
          identical(_store, expectedStore) &&
          (!_tracksDefaultStorage || identical(_boundDb, expectedDb))) {
        _storageIssue = error;
      }
      rethrow;
    } finally {
      if (_folderClearDepth > 0) {
        _folderClearDepth--;
      }
      notifyListeners();
    }
  }

  /// Persists confirmed normalized imported tags (never raw pasted text).
  Future<void> applyImportedTags({
    required Iterable<String> orderedTags,
    required Iterable<String> excludedTags,
  }) async {
    _syncStorageBinding();
    _ensureNotSwitchingStyle();
    final styleEpoch = _styleEpoch;
    await ensureOptInLoaded();
    if (styleEpoch != _styleEpoch || _styleTransitionDepth > 0) {
      throw StateError('偏好风格已切换，已阻止过期导入');
    }
    if (!_stored.enabled) {
      throw StateError('请先开启阅读偏好');
    }
    await _ensureTagMatching();
    if (styleEpoch != _styleEpoch || _styleTransitionDepth > 0) {
      throw StateError('偏好风格已切换，已阻止过期导入');
    }
    try {
      final saved = await _store.saveImportedTags(
        orderedTags: orderedTags,
        excludedTags: excludedTags,
        canonicalizer: _engine.canonicalizer,
      );
      if (styleEpoch != _styleEpoch || _styleTransitionDepth > 0) {
        throw StateError('偏好风格已切换，已阻止过期导入');
      }
      _stored = saved;
      _storageIssue = null;
      if (_dataset != null) {
        _recomputeRanking();
      }
      notifyListeners();
    } on RecommendStorageException catch (error) {
      if (styleEpoch == _styleEpoch) {
        _storageIssue = error;
        notifyListeners();
      }
      rethrow;
    }
  }

  /// Clears only the confirmed imported tags.
  Future<void> clearImportedTags() async {
    _syncStorageBinding();
    _ensureNotSwitchingStyle();
    final styleEpoch = _styleEpoch;
    try {
      final saved = await _store.clearImportedTags();
      if (styleEpoch != _styleEpoch || _styleTransitionDepth > 0) {
        throw StateError('偏好风格已切换，已忽略过期操作');
      }
      _stored = saved;
      _storageIssue = null;
      if (_stored.enabled && _dataset != null) {
        _recomputeRanking();
      }
      notifyListeners();
    } on RecommendStorageException catch (error) {
      if (styleEpoch == _styleEpoch) {
        _storageIssue = error;
        notifyListeners();
      }
      rethrow;
    }
  }

  /// Updates whether the active style includes local implicit reading history
  /// and completed download signals.
  Future<void> setIncludeImplicitHistory(bool include) async {
    _syncStorageBinding();
    _ensureNotSwitchingStyle();
    final expectedStore = _store;
    final expectedDb = _boundDb;
    final epoch = _stateEpoch;
    final styleEpoch = _styleEpoch;
    try {
      final saved = await _store.setIncludeImplicitHistory(include);
      _syncStorageBinding();
      if (epoch != _stateEpoch ||
          styleEpoch != _styleEpoch ||
          (_tracksDefaultStorage && !identical(_boundDb, expectedDb)) ||
          !identical(_store, expectedStore)) {
        return;
      }
      _stored = saved;
      _storageIssue = null;
      _recomputeRanking();
      notifyListeners();
    } on RecommendStorageException catch (error) {
      _syncStorageBinding();
      if (epoch == _stateEpoch &&
          styleEpoch == _styleEpoch &&
          identical(_store, expectedStore) &&
          (!_tracksDefaultStorage || identical(_boundDb, expectedDb))) {
        _storageIssue = error;
        notifyListeners();
      }
      rethrow;
    }
  }

  /// Clears ALL persisted reading preference data (feedback, folder snapshot,
  /// imported tags) and disables the experiment back to default OFF.
  Future<void> clearAndDisable() async {
    _syncStorageBinding();
    _ensureNotSwitchingStyle();
    final expectedStore = _store;
    final expectedDb = _boundDb;
    final styleEpoch = ++_styleEpoch;
    _stateEpoch++;
    _folderEpoch++;
    _claimSnackToken();
    _styleTransitionDepth++;
    notifyListeners();
    try {
      final saved = await _store.clearAndDisable();
      if (styleEpoch != _styleEpoch ||
          (_tracksDefaultStorage && !identical(_boundDb, expectedDb)) ||
          !identical(_store, expectedStore)) {
        throw StateError('风格状态已变化，已忽略本次操作');
      }
      _stored = saved;
      _storageIssue = null;
      _optInLoaded = true;
      _folderTaskRunToken++;
      _folderTaskCancelRequested = true;
      _folderTaskRunning = false;
      final pendingConfirm = _largeTagConfirmCompleter;
      if (pendingConfirm != null && !pendingConfirm.isCompleted) {
        pendingConfirm.complete(null);
      }
      _largeTagConfirmCompleter = null;
      await _clearFolderTagCheckpointBestEffort();
      await _clearComicTagCacheBestEffort();
      await _clearDiscoveryDismissedBestEffort();
      await dismissFolderAnalysisTask();
      _clearWholeFolderScope();
      _clearInMemoryComputation();
    } on RecommendStorageException catch (error) {
      if (styleEpoch == _styleEpoch &&
          identical(_store, expectedStore) &&
          (!_tracksDefaultStorage || identical(_boundDb, expectedDb))) {
        _storageIssue = error;
      }
      rethrow;
    } finally {
      _invalidateInflightOptInLoad();
      if (_styleTransitionDepth > 0) {
        _styleTransitionDepth--;
      }
      notifyListeners();
    }
  }

  void _recomputeRanking() {
    final dataset = _dataset;
    if (!_stored.enabled || dataset == null) {
      _ranking = null;
      _rankedItems = const <RecommendRankedEntry>[];
      _activeFolderMatchedCount = 0;
      _totalFolderMissingTagCount = 0;
      return;
    }

    final feedbackRecords = <TagFeedbackRecord>[];
    for (final entry in _stored.feedback.values) {
      if (!entry.isValid) continue;
      final localWork = dataset.taggedById[entry.workId];
      final mergedTags = localWork != null
          ? normalizeRecommendTagList(<String>[
              ...entry.tags,
              ...localWork.tags,
            ], maxCount: maxRecommendTagsPerWork)
          : entry.tags;
      if (mergedTags.isEmpty && entry.vote != TagFeedbackVote.dislike) continue;
      feedbackRecords.add(entry.toEngineRecord(mergedTags: mergedTags));
    }

    final folderRecords = <TagFolderRecord>[];
    var activeMatched = 0;
    var staleMissing = 0;
    final folder = _stored.folderSnapshot;
    if (folder != null) {
      final capturedAt = folder.capturedAtMs > 0
          ? DateTime.fromMillisecondsSinceEpoch(folder.capturedAtMs)
          : null;
      final fetchedTags = folder.fetchedTags;
      final feedbackMap = _stored.feedback;
      for (final workId in folder.taggedWorkIds) {
        final localWork = dataset.taggedById[workId];
        final fetched = fetchedTags.isEmpty ? null : fetchedTags[workId];
        final List<String> resolvedTags;
        if (localWork != null && localWork.hasTags) {
          resolvedTags = (fetched != null && fetched.isNotEmpty)
              ? normalizeRecommendTagList(<String>[
                  ...localWork.tags,
                  ...fetched,
                ], maxCount: maxRecommendTagsPerWork)
              : localWork.tags;
        } else if (fetched != null && fetched.isNotEmpty) {
          resolvedTags = fetched;
        } else {
          final feedbackEntry = feedbackMap[workId];
          if (feedbackEntry != null &&
              feedbackEntry.isValid &&
              feedbackEntry.tags.isNotEmpty) {
            resolvedTags = feedbackEntry.tags;
          } else {
            staleMissing++;
            continue;
          }
        }
        activeMatched++;
        folderRecords.add(
          TagFolderRecord(
            workId: workId,
            tags: resolvedTags,
            capturedAt: capturedAt,
          ),
        );
      }
      _activeFolderMatchedCount = activeMatched;
      _totalFolderMissingTagCount = folder.missingTagCount + staleMissing;
    } else {
      _activeFolderMatchedCount = 0;
      _totalFolderMissingTagCount = 0;
    }

    // Per-style opt-in for local implicit reading history & completed download
    // signals (true for default style, false by default for named styles).
    final useImplicitHistory = _stored.includeImplicitHistory;
    final readingRecords = <TagReadingRecord>[];
    final candidates = <TagWorkCandidate>[];
    for (final work in dataset.taggedWorks) {
      if (!work.hasTags) continue;
      candidates.add(work.toEngineCandidate());
      if (useImplicitHistory) {
        final reading = work.toEngineReadingRecord();
        if (reading != null) {
          readingRecords.add(reading);
        }
      }
    }

    final importedWeights = buildImportedOrderedTagWeights(
      _stored.importedTags.orderedTags,
      excludedTags: _stored.importedTags.excludedTags,
      canonicalizer: _engine.canonicalizer,
    );

    final result = _engine.recommend(
      candidates: candidates,
      feedback: feedbackRecords,
      folderItems: folderRecords,
      readingHistory: useImplicitHistory
          ? readingRecords
          : const <TagReadingRecord>[],
      importedTagWeights: importedWeights,
      excludedTags: _stored.importedTags.excludedTags,
      orderedTags: _stored.importedTags.orderedTags,
      // Download metadata retains actual site spelling; custom tags are only a
      // fallback. Do not use the folded key as an HTTP query or display label.
      preferredTagLabels: <String>[
        for (final work in dataset.taggedWorks) ...work.shelfItem.downloadTags,
        for (final work in dataset.taggedWorks) ...work.tags,
      ],
      referenceTime: _now(),
    );

    final entries = <RecommendRankedEntry>[];
    for (final ranked in result.items) {
      final localWork = dataset.taggedById[ranked.workId];
      if (localWork == null || !localWork.hasTags) {
        continue;
      }
      entries.add(
        RecommendRankedEntry(
          localWork: localWork,
          ranked: ranked,
          activeVote: _stored.feedback[ranked.workId]?.vote,
          chineseExplanation: formatRecommendChineseExplanation(
            ranked,
            result.profile,
          ),
        ),
      );
    }

    _ranking = result;
    _rankedItems = List<RecommendRankedEntry>.unmodifiable(entries);
  }

  Future<bool> _waitForRateLimitAutoRetry({
    required Duration wait,
    required int attempt,
    required int maxAttempts,
    required bool Function() isCancelled,
    required void Function(int remainingSeconds) onCountdown,
  }) async {
    if (isCancelled()) return false;
    var remaining = wait;
    var lastSeconds = -1;
    const step = Duration(milliseconds: 100);
    while (remaining > Duration.zero) {
      if (isCancelled()) return false;
      final seconds = (remaining.inMilliseconds / 1000).ceil();
      if (seconds != lastSeconds) {
        lastSeconds = seconds;
        onCountdown(seconds);
      }
      final slice = remaining > step ? step : remaining;
      await _sleep(slice);
      remaining -= slice;
    }
    if (isCancelled()) return false;
    onCountdown(0);
    return true;
  }

  /// Resets in-memory state (and optionally replaces dependencies) for tests.
  @visibleForTesting
  void resetForTest({
    RecommendStore? store,
    RecommendLocalDataSource? localDataSource,
    OfficialFolderSource? folderSource,
    DateTime Function()? now,
  }) {
    if (store != null) {
      _store = store;
    } else if (_tracksDefaultStorage) {
      _store = RecommendStore();
    }
    if (localDataSource != null) {
      _localDataSource = localDataSource;
    } else if (_tracksDefaultStorage) {
      _localDataSource = ShelfBackedRecommendLocalDataSource();
    }
    if (folderSource != null) {
      _folderSource = folderSource;
    } else if (_tracksDefaultStorage) {
      _folderSource = const AccountOfficialFolderSource();
    }
    _tagMatchingEpoch++;
    _tagMatchingLoad = null;
    _engine = _initialEngine;
    _now = now ?? DateTime.now;
    _boundDb = null;
    _optInLoaded = false;
    _invalidateInflightOptInLoad();
    _stored = RecommendStoredState.disabledEmpty;
    _storageIssue = null;
    _feedbackSnackEpoch = 0;
    _stateEpoch++;
    _folderEpoch++;
    _styleEpoch++;
    _styleTransitionDepth = 0;
    _folderClearDepth = 0;
    _folderTaskRunToken++;
    _folderTaskRunning = false;
    _folderTaskCancelRequested = false;
    _largeTagConfirmCompleter = null;
    _folderTask = null;
    _folderTaskLoaded = false;
    _clearWholeFolderScope();
    _clearInMemoryComputation();
    // Reset invalidates every old capture and must also drain/remove its
    // resumability data so a delayed callback cannot repopulate it.
    unawaited(_clearFolderTagCheckpointBestEffort());
    unawaited(
      (_folderTaskStore?.clear() ?? Future<void>.value()).catchError(
        (Object _) {},
      ),
    );
    notifyListeners();
  }
}

void _replaceRecommendSnackBar(
  ScaffoldMessengerState messenger,
  SnackBar snackBar,
) {
  messenger
    ..clearSnackBars()
    ..removeCurrentSnackBar()
    ..showSnackBar(snackBar);
}

/// Adds one or more [tags] to the active Reading Preferences style's excluded
/// tags (removing any conflicting entries from ordered tags) and displays a
/// concise SnackBar with an undo action.
Future<bool> addExcludedTagsToRecommendWithUndo(
  BuildContext context, {
  required Iterable<String> tags,
  TagRecommendController? controller,
}) async {
  final target = controller ?? labTagRecommendController;
  final messenger = ScaffoldMessenger.maybeOf(context);
  final token = target._claimSnackToken();
  try {
    await target.ensureOptInLoaded();
    if (!target.isEnabled || target.storageIssue != null) {
      return false;
    }
    final styleEpoch = target.styleEpoch;
    final canonicalizer = await target.ensureTagCanonicalizer();
    if (!target.isEnabled ||
        target.storageIssue != null ||
        target.styleEpoch != styleEpoch) {
      return false;
    }
    final previousImported = target.snapshot.stored.importedTags;
    final previousOrdered = List<String>.of(previousImported.orderedTags);
    final previousExcluded = List<String>.of(previousImported.excludedTags);
    final plan = previousImported.planExcludeTags(
      tags: tags,
      canonicalizer: canonicalizer,
    );
    if (!plan.hasValidInput) {
      return false;
    }
    if (plan.allAlreadyExcluded) {
      if (context.mounted &&
          messenger != null &&
          messenger.mounted &&
          token == target._feedbackSnackEpoch) {
        _replaceRecommendSnackBar(
          messenger,
          const SnackBar(
            content: Text('该标签已在阅读偏好排除列表中'),
            duration: Duration(seconds: 2),
            persist: false,
          ),
        );
      }
      return false;
    }
    if (plan.isBlockedByCap) {
      if (context.mounted &&
          messenger != null &&
          messenger.mounted &&
          token == target._feedbackSnackEpoch) {
        _replaceRecommendSnackBar(
          messenger,
          const SnackBar(
            content: Text(
              '排除标签已达上限（$maxRecommendExcludedTags 个），为避免丢失原有记录，请先恢复部分已排除标签',
            ),
            duration: Duration(seconds: 3),
            persist: false,
          ),
        );
      }
      return false;
    }
    await target.applyImportedTags(
      orderedTags: plan.tags.orderedTags,
      excludedTags: plan.tags.excludedTags,
    );
    if (!context.mounted ||
        messenger == null ||
        !messenger.mounted ||
        token != target._feedbackSnackEpoch) {
      return true;
    }
    final added = plan.admittedTags;
    final skipped = plan.skippedExcludedCount;
    final label = skipped > 0
        ? '已将 ${added.length} 个标签加入阅读偏好排除，因已达上限（$maxRecommendExcludedTags 个）跳过 $skipped 个'
        : added.length == 1
        ? '已将「${added.first}」加入阅读偏好排除'
        : '已将 ${added.length} 个标签加入阅读偏好排除';
    final accessibleNavigation =
        context
            .getInheritedWidgetOfExactType<MediaQuery>()
            ?.data
            .accessibleNavigation ??
        false;
    _replaceRecommendSnackBar(
      messenger,
      SnackBar(
        content: Text(label),
        duration: const Duration(seconds: 3),
        persist: accessibleNavigation,
        showCloseIcon: accessibleNavigation,
        action: SnackBarAction(
          label: '撤销',
          onPressed: () {
            if (token != target._feedbackSnackEpoch ||
                target.styleEpoch != styleEpoch) {
              return;
            }
            final undoToken = target._claimSnackToken();
            unawaited(
              target
                  .applyImportedTags(
                    orderedTags: previousOrdered,
                    excludedTags: previousExcluded,
                  )
                  .then((_) {
                    if (!messenger.mounted ||
                        undoToken != target._feedbackSnackEpoch) {
                      return;
                    }
                    _replaceRecommendSnackBar(
                      messenger,
                      const SnackBar(
                        content: Text('已撤销'),
                        duration: Duration(seconds: 2),
                        persist: false,
                      ),
                    );
                  })
                  .catchError((Object error) {
                    if (!messenger.mounted ||
                        undoToken != target._feedbackSnackEpoch) {
                      return;
                    }
                    _replaceRecommendSnackBar(
                      messenger,
                      SnackBar(
                        content: Text('撤销失败：$error'),
                        duration: const Duration(seconds: 3),
                        persist: false,
                      ),
                    );
                  }),
            );
          },
        ),
      ),
    );
    return true;
  } catch (error) {
    if (context.mounted &&
        messenger != null &&
        messenger.mounted &&
        token == target._feedbackSnackEpoch) {
      _replaceRecommendSnackBar(
        messenger,
        SnackBar(
          content: Text('保存排除标签失败：$error'),
          duration: const Duration(seconds: 3),
          persist: false,
        ),
      );
    }
    return false;
  }
}

/// Convenience wrapper adding a single [tag] to Reading Preferences excluded
/// tags with an undo SnackBar.
Future<bool> addExcludedTagToRecommendWithUndo(
  BuildContext context, {
  required String tag,
  TagRecommendController? controller,
}) => addExcludedTagsToRecommendWithUndo(
  context,
  tags: <String>[tag],
  controller: controller,
);

/// Toggles explicit like/dislike feedback for a tagged work and displays a
/// concise SnackBar with an undo action (respecting `accessibleNavigation`).
Future<void> toggleRecommendFeedbackWithUndo(
  BuildContext context, {
  required int workId,
  required TagFeedbackVote targetVote,
  required Iterable<String> tags,
  TagRecommendController? controller,
}) async {
  final target = controller ?? labTagRecommendController;
  final messenger = ScaffoldMessenger.maybeOf(context);
  final token = target._claimSnackToken();
  try {
    final result = await target.toggleFeedback(
      workId: workId,
      targetVote: targetVote,
      tags: tags,
    );
    if (!context.mounted || messenger == null || !messenger.mounted) {
      return;
    }
    if (token != target._feedbackSnackEpoch) {
      return;
    }
    final activeVote = result.currentEntry?.vote;
    final String label;
    if (activeVote == TagFeedbackVote.like) {
      label = '已标记喜欢';
    } else if (activeVote == TagFeedbackVote.dislike) {
      label = '已标记不喜欢';
    } else {
      label = '已取消偏好反馈';
    }
    final accessibleNavigation =
        context
            .getInheritedWidgetOfExactType<MediaQuery>()
            ?.data
            .accessibleNavigation ??
        false;
    _replaceRecommendSnackBar(
      messenger,
      SnackBar(
        content: Text(label),
        duration: const Duration(seconds: 3),
        persist: accessibleNavigation,
        showCloseIcon: accessibleNavigation,
        action: SnackBarAction(
          label: '撤销',
          onPressed: () {
            if (token != target._feedbackSnackEpoch) {
              return;
            }
            final undoToken = target._claimSnackToken();
            unawaited(
              target
                  .undoFeedbackMutation(result)
                  .then((_) {
                    if (!messenger.mounted ||
                        undoToken != target._feedbackSnackEpoch) {
                      return;
                    }
                    _replaceRecommendSnackBar(
                      messenger,
                      const SnackBar(
                        content: Text('已撤销'),
                        duration: Duration(seconds: 2),
                        persist: false,
                      ),
                    );
                  })
                  .catchError((Object error) {
                    if (!messenger.mounted ||
                        undoToken != target._feedbackSnackEpoch) {
                      return;
                    }
                    final msg = error is RecommendStorageException
                        ? error.userMessage
                        : '撤销失败，请重试';
                    _replaceRecommendSnackBar(
                      messenger,
                      SnackBar(
                        content: Text(msg),
                        duration: const Duration(seconds: 3),
                        persist: false,
                      ),
                    );
                  }),
            );
          },
        ),
      ),
    );
  } on RecommendStorageException catch (error) {
    if (!context.mounted || messenger == null || !messenger.mounted) {
      return;
    }
    if (token != target._feedbackSnackEpoch) {
      return;
    }
    _replaceRecommendSnackBar(
      messenger,
      SnackBar(
        content: Text(error.userMessage),
        duration: const Duration(seconds: 4),
        persist: false,
      ),
    );
  } catch (_) {
    if (!context.mounted || messenger == null || !messenger.mounted) {
      return;
    }
    if (token != target._feedbackSnackEpoch) {
      return;
    }
    _replaceRecommendSnackBar(
      messenger,
      const SnackBar(
        content: Text('保存偏好反馈失败，请重试'),
        duration: Duration(seconds: 2),
        persist: false,
      ),
    );
  }
}

const Duration _folderPageResumeCacheTtl = Duration(minutes: 30);

class _SharedTagCacheBatcher {
  final ComicTagCache? sharedCache;
  final String siteOrigin;
  final int Function() nowMs;
  final Map<int, ({List<String> tags, int? pageCount, int? favoriteCount})>
  _pendingSharedCacheMetadata =
      <int, ({List<String> tags, int? pageCount, int? favoriteCount})>{};

  _SharedTagCacheBatcher({
    required this.sharedCache,
    required this.siteOrigin,
    required this.nowMs,
  });

  Future<void> record({
    required int id,
    required List<String> normalizedTags,
    required int? pageCount,
    required int? favoriteCount,
    required bool confirmedEmpty,
    required bool transientError,
  }) async {
    if (sharedCache == null ||
        siteOrigin.isEmpty ||
        transientError ||
        (normalizedTags.isEmpty && !confirmedEmpty)) {
      return;
    }
    _pendingSharedCacheMetadata[id] = (
      tags: normalizedTags,
      pageCount: pageCount,
      favoriteCount: favoriteCount,
    );
    if (_pendingSharedCacheMetadata.length >= folderTagCheckpointBatchSize) {
      await flush();
    }
  }

  Future<void> flush() async {
    final cache = sharedCache;
    if (cache == null ||
        siteOrigin.isEmpty ||
        _pendingSharedCacheMetadata.isEmpty) {
      return;
    }
    final batch =
        Map<int, ({List<String> tags, int? pageCount, int? favoriteCount})>.of(
          _pendingSharedCacheMetadata,
        );
    _pendingSharedCacheMetadata.clear();
    try {
      await cache.putMetadataBatch(siteOrigin, batch, nowMs: nowMs());
    } catch (_) {
      // Disposable shared tag cache write failure must not abort folder scan.
    }
  }
}

class _FolderPageResumeCache {
  final String scopeKey;
  final String styleId;
  final int folderId;
  final int? maxBooks;
  final DateTime createdAt;
  final Map<int, FetchComicResult> pages = <int, FetchComicResult>{};

  _FolderPageResumeCache({
    required this.scopeKey,
    required this.styleId,
    required this.folderId,
    required this.maxBooks,
    required this.createdAt,
  });

  bool matches({
    required String scopeKey,
    required String styleId,
    required int folderId,
    required int? maxBooks,
    required DateTime now,
  }) {
    if (this.scopeKey != scopeKey ||
        this.styleId != styleId ||
        this.folderId != folderId ||
        this.maxBooks != maxBooks) {
      return false;
    }
    final age = now.difference(createdAt);
    return !age.isNegative && age <= _folderPageResumeCacheTtl;
  }
}
