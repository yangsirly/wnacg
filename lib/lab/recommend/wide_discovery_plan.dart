// Bounded wide tag-discovery planning for wnacg Lab.
//
// Attribution:
// - Original independent Dart implementation with zero new dependencies.
// - Conceptual inspiration for broad tag-page discovery acknowledges
//   HongShi2333/jmcomic-next @ 50428f13efd23e359897972442afb0ebdd0c7dfd
//   (GPL-3.0) as read-only reference; no upstream source code was copied.

import 'package:wnacg/basic/entities.dart' show FetchComicResult;

import 'discovery_session.dart';
import 'recommend_helpers.dart';
import 'recommend_request_governor.dart';
import 'tag_engine.dart' show defaultCanonicalizeTag;
import 'wide_discovery_rank.dart' show WideDiscoverySessionConfig;

/// Maximum number of distinct label spellings a wide plan keeps.
const int maxDiscoveryWideLabels = 50;

/// Maximum number of actual loader calls made by one [WideDiscoveryPlan.next].
const int maxDiscoveryWideRequestsPerBatch = maxDiscoverySelectedTags;

/// Maximum retries spent on failed pages per tag over the whole session.
const int maxDiscoveryWideRetriesPerTag = 3;

/// Maximum loader attempts for one tag page (initial attempt plus retries).
const int maxDiscoveryWideAttemptsPerPage = 3;

/// Bounded, in-memory planner for explicit wide tag discovery.
///
/// The planner only calls the supplied loader from [next]. Each call performs
/// at most [maxDiscoveryWideRequestsPerBatch] requests: on the first call it
/// requests page 1 of up to the first three distinct labels when available,
/// falling back to a seeded deeper page of an already-loaded label when fewer
/// than three usable labels exist. Later calls alternate as-yet-unqueried
/// labels with known middle/deeper pages, rotating through the positive tag
/// pool.
class WideDiscoveryPlan {
  final int _seed;
  final List<String> _tags;
  final String Function(String tag) _tagKey;
  WideDiscoverySessionConfig _sessionConfig;
  late final List<_WideTagState> _states;
  late final Map<String, _WideTagState> _stateByTag;
  final Map<({String tag, int page}), Object> _pendingRetries =
      <({String tag, int page}), Object>{};

  int _newTagCursor = 0;
  int _deepTagCursor = 0;
  bool _coldStarted = false;

  WideDiscoveryPlan(
    List<String> tags, {
    int seed = 0,
    WideDiscoverySessionConfig sessionConfig =
        WideDiscoverySessionConfig.defaults,
    String Function(String tag)? tagKey,
  }) : _seed = seed,
       _tagKey = tagKey ?? defaultCanonicalizeTag,
       _sessionConfig = sessionConfig,
       _tags = List<String>.unmodifiable(
         sanitizeRecommendTags(tags, maxCount: maxDiscoveryWideLabels),
       ) {
    _states = <_WideTagState>[
      for (final tag in _tags) _WideTagState(tag, _tagKey(tag)),
    ];
    _stateByTag = <String, _WideTagState>{
      for (final state in _states) state.tag: state,
    };
  }

  /// Deduplicated label spellings retained for this session, in input order.
  List<String> get tags => _tags;

  /// Active session-scoped steering configuration.
  WideDiscoverySessionConfig get sessionConfig => _sessionConfig;

  /// Updates the active steering configuration without resetting per-tag
  /// pagination or retry state.
  void updateSessionConfig(WideDiscoverySessionConfig nextConfig) {
    _sessionConfig = nextConfig;
  }

  bool _isMuted(_WideTagState state) =>
      state.canonicalKey.isNotEmpty &&
      _sessionConfig.mutedTagKeys.contains(state.canonicalKey);

  bool _isBoosted(_WideTagState state) =>
      state.canonicalKey.isNotEmpty &&
      !_isMuted(state) &&
      _sessionConfig.boostedTagKeys.contains(state.canonicalKey);

  /// Whether another explicit [next] call can still make progress.
  bool get canLoadMore {
    if (_tags.isEmpty) {
      return false;
    }
    for (final key in _pendingRetries.keys) {
      final state = _stateByTag[key.tag];
      if (state != null &&
          !_isMuted(state) &&
          _isRetryablePending(state, key.page)) {
        return true;
      }
    }
    if (_peekUnqueriedTagIndex() != null) {
      return true;
    }
    for (final state in _states) {
      if (!_isMuted(state) && _hasDeeperPage(state)) {
        return true;
      }
    }
    return false;
  }

  /// Number of distinct failed tag pages still eligible for an explicit retry.
  int get failedCount {
    var count = 0;
    for (final key in _pendingRetries.keys) {
      final state = _stateByTag[key.tag];
      if (state != null &&
          !_isMuted(state) &&
          _isRetryablePending(state, key.page)) {
        count++;
      }
    }
    return count;
  }

  /// Performs one explicit user action and returns the settled outcomes.
  ///
  /// With [retryOnly] true, only pending failed tag pages are retried. The
  /// [isCurrent] guard is checked before every load and after each await;
  /// stale results are discarded and no further loads are started.
  Future<List<DiscoveryTagFetchOutcome>> next(
    DiscoveryTagPageLoader loader, {
    required bool Function() isCurrent,
    bool retryOnly = false,
    int? maxRequests,
    RecommendRequestGovernor? governor,
    String siteOrigin = '',
    RecommendTapBudget? tapBudget,
  }) async {
    final outcomes = <DiscoveryTagFetchOutcome>[];
    final effectiveMax = maxRequests == null
        ? maxDiscoveryWideRequestsPerBatch
        : (maxRequests < maxDiscoveryWideRequestsPerBatch
              ? maxRequests
              : maxDiscoveryWideRequestsPerBatch);
    if (_tags.isEmpty || !isCurrent() || effectiveMax <= 0) {
      return outcomes;
    }
    final effectiveLoader = _wrapLoader(
      loader,
      isCurrent: isCurrent,
      governor: governor,
      siteOrigin: siteOrigin,
      tapBudget: tapBudget,
    );
    _pruneAllPending();
    if (retryOnly) {
      await _runRetryBatch(effectiveLoader, isCurrent, outcomes, effectiveMax);
      return outcomes;
    }
    if (!_coldStarted) {
      await _runColdBatch(effectiveLoader, isCurrent, outcomes, effectiveMax);
    } else {
      await _runRegularBatch(
        effectiveLoader,
        isCurrent,
        outcomes,
        effectiveMax,
      );
    }
    return outcomes;
  }

  DiscoveryTagPageLoader _wrapLoader(
    DiscoveryTagPageLoader loader, {
    required bool Function() isCurrent,
    RecommendRequestGovernor? governor,
    String siteOrigin = '',
    RecommendTapBudget? tapBudget,
  }) {
    if (governor == null && tapBudget == null) {
      return loader;
    }
    return (String tag, int page) {
      if (governor != null) {
        return governor.run(
          origin: siteOrigin,
          action: () => loader(tag, page),
          isCurrent: isCurrent,
          tapBudget: tapBudget,
        );
      }
      if (tapBudget != null && !tapBudget.tryConsume()) {
        throw RecommendGovernorBudgetExhaustedException(
          used: tapBudget.used,
          limit: tapBudget.limit,
        );
      }
      return loader(tag, page);
    };
  }

  bool _isCircuitOpenOutcome(DiscoveryTagFetchOutcome outcome) =>
      outcome.error is RecommendGovernorCircuitOpenException;

  Future<void> _runColdBatch(
    DiscoveryTagPageLoader loader,
    bool Function() isCurrent,
    List<DiscoveryTagFetchOutcome> outcomes,
    int maxRequests,
  ) async {
    final candidateIndexes = <int>[
      if (_sessionConfig.boostedTagKeys.isNotEmpty)
        for (var i = 0; i < _states.length; i++)
          if (_isBoosted(_states[i]) &&
              _states[i].attemptedPages.isEmpty &&
              !_states[i].exhausted)
            i,
      for (var i = 0; i < _states.length; i++)
        if (!_isMuted(_states[i]) &&
            !_isBoosted(_states[i]) &&
            _states[i].attemptedPages.isEmpty &&
            !_states[i].exhausted)
          i,
    ];
    final firstCap = candidateIndexes.length < maxDiscoveryWideRequestsPerBatch
        ? candidateIndexes.length
        : maxDiscoveryWideRequestsPerBatch;
    final firstCount = firstCap < maxRequests ? firstCap : maxRequests;
    final loadedIndexes = <int>[];
    for (var pos = 0; pos < firstCount; pos++) {
      if (!isCurrent()) {
        return;
      }
      final index = candidateIndexes[pos];
      final outcome = await _performRequest(
        loader: loader,
        isCurrent: isCurrent,
        request: _WideRequest(tag: _tags[index], page: 1, isRetry: false),
      );
      if (outcome == null) {
        return;
      }
      outcomes.add(outcome);
      if (_isCircuitOpenOutcome(outcome)) {
        return;
      }
      _coldStarted = true;
      _newTagCursor = (index + 1) % _tags.length;
      loadedIndexes.add(index);
    }

    if (!isCurrent() || outcomes.length >= maxRequests) {
      return;
    }
    for (final index in loadedIndexes) {
      final state = _states[index];
      if (_isMuted(state) || !_hasDeeperPage(state)) {
        continue;
      }
      final page = _pickDeeperPage(state);
      if (page == null) {
        continue;
      }
      final outcome = await _performRequest(
        loader: loader,
        isCurrent: isCurrent,
        request: _WideRequest(tag: state.tag, page: page, isRetry: false),
      );
      if (outcome != null) {
        outcomes.add(outcome);
        if (!_isCircuitOpenOutcome(outcome)) {
          _deepTagCursor = (index + 1) % _tags.length;
        }
      }
      return;
    }

    if (outcomes.length >= maxRequests) {
      return;
    }
    final nextIndex = _peekUnqueriedTagIndex();
    if (nextIndex == null || !isCurrent()) {
      return;
    }
    final outcome = await _performRequest(
      loader: loader,
      isCurrent: isCurrent,
      request: _WideRequest(tag: _tags[nextIndex], page: 1, isRetry: false),
    );
    if (outcome != null) {
      outcomes.add(outcome);
      if (!_isCircuitOpenOutcome(outcome)) {
        _newTagCursor = (nextIndex + 1) % _tags.length;
      }
    }
  }

  Future<void> _runRegularBatch(
    DiscoveryTagPageLoader loader,
    bool Function() isCurrent,
    List<DiscoveryTagFetchOutcome> outcomes,
    int maxRequests,
  ) async {
    var preferNew = true;
    final visited = <({String tag, int page})>{};
    for (var slot = 0; slot < maxRequests; slot++) {
      if (!isCurrent()) {
        return;
      }
      final request = preferNew
          ? (_takeNewTagRequest() ??
                _takeDeeperRequest() ??
                _takeRetryRequest(visited))
          : (_takeDeeperRequest() ??
                _takeNewTagRequest() ??
                _takeRetryRequest(visited));
      preferNew = !preferNew;
      if (request == null) {
        return;
      }
      visited.add((tag: request.tag, page: request.page));
      final outcome = await _performRequest(
        loader: loader,
        isCurrent: isCurrent,
        request: request,
      );
      if (outcome == null) {
        return;
      }
      outcomes.add(outcome);
      if (_isCircuitOpenOutcome(outcome)) {
        return;
      }
    }
  }

  Future<void> _runRetryBatch(
    DiscoveryTagPageLoader loader,
    bool Function() isCurrent,
    List<DiscoveryTagFetchOutcome> outcomes,
    int maxRequests,
  ) async {
    final boostedKeys = <({String tag, int page})>[];
    final normalKeys = <({String tag, int page})>[];
    for (final key in _pendingRetries.keys) {
      final state = _stateByTag[key.tag];
      if (state == null ||
          _isMuted(state) ||
          !_isRetryablePending(state, key.page)) {
        continue;
      }
      if (_isBoosted(state)) {
        boostedKeys.add(key);
      } else {
        normalKeys.add(key);
      }
    }
    final orderedKeys = <({String tag, int page})>[
      ...boostedKeys,
      ...normalKeys,
    ];
    final keys = orderedKeys.length <= maxRequests
        ? orderedKeys
        : orderedKeys.sublist(0, maxRequests);
    for (final key in keys) {
      if (!isCurrent()) {
        return;
      }
      final state = _stateByTag[key.tag];
      if (state == null ||
          _isMuted(state) ||
          !_pendingRetries.containsKey(key) ||
          !_isRetryablePending(state, key.page)) {
        continue;
      }
      final outcome = await _performRequest(
        loader: loader,
        isCurrent: isCurrent,
        request: _WideRequest(tag: key.tag, page: key.page, isRetry: true),
      );
      if (outcome == null) {
        return;
      }
      outcomes.add(outcome);
      if (_isCircuitOpenOutcome(outcome)) {
        return;
      }
    }
  }

  int? _peekUnqueriedTagIndex() {
    if (_states.isEmpty) {
      return null;
    }
    if (_sessionConfig.boostedTagKeys.isNotEmpty) {
      for (var offset = 0; offset < _states.length; offset++) {
        final index = (_newTagCursor + offset) % _states.length;
        final state = _states[index];
        if (_isBoosted(state) &&
            state.attemptedPages.isEmpty &&
            !state.exhausted) {
          return index;
        }
      }
    }
    for (var offset = 0; offset < _states.length; offset++) {
      final index = (_newTagCursor + offset) % _states.length;
      final state = _states[index];
      if (!_isMuted(state) &&
          state.attemptedPages.isEmpty &&
          !state.exhausted) {
        return index;
      }
    }
    return null;
  }

  _WideRequest? _takeNewTagRequest() {
    final index = _peekUnqueriedTagIndex();
    if (index == null) {
      return null;
    }
    _newTagCursor = (index + 1) % _states.length;
    return _WideRequest(tag: _states[index].tag, page: 1, isRetry: false);
  }

  _WideRequest? _takeDeeperRequest() {
    if (_states.isEmpty) {
      return null;
    }
    if (_sessionConfig.boostedTagKeys.isNotEmpty) {
      for (var offset = 0; offset < _states.length; offset++) {
        final index = (_deepTagCursor + offset) % _states.length;
        final state = _states[index];
        if (!_isBoosted(state)) {
          continue;
        }
        final page = _pickDeeperPage(state);
        if (page == null) {
          continue;
        }
        _deepTagCursor = (index + 1) % _states.length;
        return _WideRequest(tag: state.tag, page: page, isRetry: false);
      }
    }
    for (var offset = 0; offset < _states.length; offset++) {
      final index = (_deepTagCursor + offset) % _states.length;
      final state = _states[index];
      if (_isMuted(state)) {
        continue;
      }
      final page = _pickDeeperPage(state);
      if (page == null) {
        continue;
      }
      _deepTagCursor = (index + 1) % _states.length;
      return _WideRequest(tag: state.tag, page: page, isRetry: false);
    }
    return null;
  }

  _WideRequest? _takeRetryRequest(Set<({String tag, int page})> visited) {
    if (_sessionConfig.boostedTagKeys.isNotEmpty) {
      for (final key in _pendingRetries.keys) {
        if (visited.contains(key)) {
          continue;
        }
        final state = _stateByTag[key.tag];
        if (state == null ||
            !_isBoosted(state) ||
            !_isRetryablePending(state, key.page)) {
          continue;
        }
        return _WideRequest(tag: key.tag, page: key.page, isRetry: true);
      }
    }
    for (final key in _pendingRetries.keys) {
      if (visited.contains(key)) {
        continue;
      }
      final state = _stateByTag[key.tag];
      if (state == null ||
          _isMuted(state) ||
          !_isRetryablePending(state, key.page)) {
        continue;
      }
      return _WideRequest(tag: key.tag, page: key.page, isRetry: true);
    }
    return null;
  }

  bool _hasDeeperPage(_WideTagState state) {
    if (state.exhausted) {
      return false;
    }
    final maxPage = state.observedMaxPage;
    if (maxPage == null || maxPage < 2) {
      return false;
    }
    if (state.attemptedPages.length >= maxDiscoveryPagesPerTag) {
      return false;
    }
    var blocked = 0;
    for (final page in state.attemptedPages) {
      if (page >= 2 && page <= maxPage) {
        blocked++;
      }
    }
    return (maxPage - 1) - blocked > 0;
  }

  /// Attempts at most one deterministic older-stratum deep-page request from
  /// already-observed multi-page tags (preferring bands around 45%–85% and
  /// 75%–100% of `observedMaxPage`), without assuming page index equals date.
  Future<DiscoveryTagFetchOutcome?> loadOlderStratum(
    DiscoveryTagPageLoader loader, {
    required bool Function() isCurrent,
    int minMaxPage = 4,
    RecommendRequestGovernor? governor,
    String siteOrigin = '',
    RecommendTapBudget? tapBudget,
  }) async {
    if (_tags.isEmpty || !isCurrent()) {
      return null;
    }
    loader = _wrapLoader(
      loader,
      isCurrent: isCurrent,
      governor: governor,
      siteOrigin: siteOrigin,
      tapBudget: tapBudget,
    );
    if (_sessionConfig.boostedTagKeys.isNotEmpty) {
      for (var offset = 0; offset < _states.length; offset++) {
        final index = (_deepTagCursor + offset) % _states.length;
        final state = _states[index];
        if (!_isBoosted(state)) {
          continue;
        }
        final maxPage = state.observedMaxPage;
        if (maxPage == null || maxPage < minMaxPage) {
          continue;
        }
        final page = _pickDeeperPage(state, preferOlder: true);
        if (page == null) {
          continue;
        }
        _deepTagCursor = (index + 1) % _states.length;
        return _performRequest(
          loader: loader,
          isCurrent: isCurrent,
          request: _WideRequest(tag: state.tag, page: page, isRetry: false),
        );
      }
    }
    for (var offset = 0; offset < _states.length; offset++) {
      final index = (_deepTagCursor + offset) % _states.length;
      final state = _states[index];
      if (_isMuted(state)) {
        continue;
      }
      final maxPage = state.observedMaxPage;
      if (maxPage == null || maxPage < minMaxPage) {
        continue;
      }
      final page = _pickDeeperPage(state, preferOlder: true);
      if (page == null) {
        continue;
      }
      _deepTagCursor = (index + 1) % _states.length;
      return _performRequest(
        loader: loader,
        isCurrent: isCurrent,
        request: _WideRequest(tag: state.tag, page: page, isRetry: false),
      );
    }
    return null;
  }

  int? _pickDeeperPage(_WideTagState state, {bool preferOlder = false}) {
    if (!_hasDeeperPage(state)) {
      return null;
    }
    final maxPage = state.observedMaxPage!;
    if (maxPage < 4) {
      final middle = (maxPage + 1) ~/ 2;
      final lower = middle < 2 ? 2 : middle;
      return _pickPageInRange(state, lower, maxPage) ??
          _pickPageInRange(state, 2, maxPage);
    }

    int clampBand(double ratio) {
      final raw = (maxPage * ratio).round();
      if (raw < 2) return 2;
      if (raw > maxPage) return maxPage;
      return raw;
    }

    // Stratified bands ordered to explicitly surface >= 3 month old and
    // legacy (years-old) candidates without assuming page == exact date.
    final bands = <({int lower, int upper})>[
      (lower: clampBand(0.45), upper: clampBand(0.85)), // older stratum
      (lower: clampBand(0.75), upper: maxPage), // legacy / archive
      (lower: clampBand(0.15), upper: clampBand(0.45)), // mid stratum
      (lower: 2, upper: clampBand(0.15)), // recent-deep
    ];
    if (preferOlder) {
      final primaryBand = state.olderBandCursor % 2;
      final bandOrder = <int>[primaryBand, 1 - primaryBand, 2, 3];
      for (final bandIndex in bandOrder) {
        final band = bands[bandIndex];
        final picked = _pickPageInRange(state, band.lower, band.upper);
        if (picked != null) {
          state.olderBandCursor =
              (bandIndex < 2 ? (bandIndex + 1) : (state.olderBandCursor + 1)) %
              2;
          state.deeperBandCursor = (bandIndex + 1) % bands.length;
          return picked;
        }
      }
      return _pickPageInRange(state, 2, maxPage);
    }
    final startBand = state.deeperBandCursor % bands.length;
    for (var offset = 0; offset < bands.length; offset++) {
      final bandIndex = (startBand + offset) % bands.length;
      final band = bands[bandIndex];
      final picked = _pickPageInRange(state, band.lower, band.upper);
      if (picked != null) {
        state.deeperBandCursor = (bandIndex + 1) % bands.length;
        return picked;
      }
    }
    return _pickPageInRange(state, 2, maxPage);
  }

  int? _pickPageInRange(_WideTagState state, int lower, int upper) {
    if (lower > upper) {
      return null;
    }
    final blocked = <int>[];
    for (final page in state.attemptedPages) {
      if (page >= lower && page <= upper) {
        blocked.add(page);
      }
    }
    blocked.sort();
    final available = (upper - lower + 1) - blocked.length;
    if (available <= 0) {
      return null;
    }
    final index = _seededIndex(
      state.tag,
      state.attemptedPages.length,
      available,
    );
    var candidate = lower + index;
    for (final page in blocked) {
      if (page <= candidate) {
        candidate++;
      } else {
        break;
      }
    }
    return candidate <= upper ? candidate : null;
  }

  int _seededIndex(String tag, int salt, int count) {
    var hash = 0x811c9dc5 ^ (_seed & 0xffffffff);
    hash = (hash * 0x01000193) & 0xffffffff;
    for (final unit in tag.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0xffffffff;
    }
    hash ^= salt & 0xffffffff;
    hash = (hash * 0x01000193) & 0xffffffff;
    return (hash & 0x7fffffff) % count;
  }

  Future<DiscoveryTagFetchOutcome?> _performRequest({
    required DiscoveryTagPageLoader loader,
    required bool Function() isCurrent,
    required _WideRequest request,
  }) async {
    final state = _stateByTag[request.tag];
    if (state == null) {
      return null;
    }
    final page = request.page;
    final key = (tag: request.tag, page: page);
    final previousAttempts = state.attempts[page] ?? 0;
    if (previousAttempts == 0) {
      if (request.isRetry ||
          state.attemptedPages.length >= maxDiscoveryPagesPerTag) {
        return null;
      }
      state.attemptedPages.add(page);
      state.attempts[page] = 1;
    } else {
      if (!request.isRetry ||
          !_pendingRetries.containsKey(key) ||
          !_isRetryablePending(state, page)) {
        return null;
      }
      state.retryAttemptsUsed++;
      state.attempts[page] = previousAttempts + 1;
    }

    void rollbackAttempt() {
      if (previousAttempts == 0) {
        state.attemptedPages.remove(page);
        state.attempts.remove(page);
      } else {
        if (state.retryAttemptsUsed > 0) {
          state.retryAttemptsUsed--;
        }
        state.attempts[page] = previousAttempts;
      }
    }

    FetchComicResult? result;
    Object? error;
    try {
      result = await loader(request.tag, page);
    } on RecommendGovernorCancelledException {
      rollbackAttempt();
      return null;
    } on RecommendGovernorBudgetExhaustedException {
      rollbackAttempt();
      return null;
    } on RecommendGovernorCircuitOpenException catch (caught) {
      rollbackAttempt();
      return DiscoveryTagFetchOutcome(
        tag: request.tag,
        page: page,
        error: caught,
      );
    } catch (caught) {
      error = caught;
    }
    if (!isCurrent()) {
      rollbackAttempt();
      return null;
    }

    if (error == null) {
      if (result == null) {
        error = StateError(
          'Tag page loader returned no result for "${request.tag}" page $page',
        );
      } else if (_isBadResponse(result, page)) {
        error = FormatException(
          'Invalid tag page response for "${request.tag}" page $page '
          '(currentPage=${result.currentPage}, maxPage=${result.maxPage})',
        );
      }
    }

    if (error == null) {
      final settled = result!;
      _pendingRetries.remove(key);
      _applySuccessfulResponse(state, page, settled);
      _prunePendingForTag(state);
      return DiscoveryTagFetchOutcome(
        tag: request.tag,
        page: page,
        result: settled,
      );
    }

    if (_isRetryablePending(state, page)) {
      _pendingRetries.remove(key);
      _pendingRetries[key] = error;
    } else {
      _pendingRetries.remove(key);
    }
    _prunePendingForTag(state);
    return DiscoveryTagFetchOutcome(tag: request.tag, page: page, error: error);
  }

  bool _isBadResponse(FetchComicResult result, int requestedPage) {
    if (result.currentPage < 1 || result.maxPage < 1) {
      return true;
    }
    if (result.currentPage > requestedPage) {
      return true;
    }
    return false;
  }

  void _applySuccessfulResponse(
    _WideTagState state,
    int requestedPage,
    FetchComicResult result,
  ) {
    if (result.currentPage < requestedPage) {
      // Clamped back to an earlier page: stop instead of looping on it.
      state.exhausted = true;
      return;
    }
    if (result.maxPage > (state.observedMaxPage ?? 0)) {
      state.observedMaxPage = result.maxPage;
    }
    if (result.comics.isEmpty || result.maxPage < requestedPage) {
      state.exhausted = true;
    }
  }

  bool _isRetryablePending(_WideTagState state, int page) {
    final attempts = state.attempts[page] ?? 0;
    return attempts > 0 &&
        attempts < maxDiscoveryWideAttemptsPerPage &&
        state.retryAttemptsUsed < maxDiscoveryWideRetriesPerTag;
  }

  void _prunePendingForTag(_WideTagState state) {
    final retriesExhausted =
        state.retryAttemptsUsed >= maxDiscoveryWideRetriesPerTag;
    final remove = <({String tag, int page})>[];
    for (final key in _pendingRetries.keys) {
      if (key.tag != state.tag) {
        continue;
      }
      final attempts = state.attempts[key.page] ?? 0;
      if (retriesExhausted ||
          attempts <= 0 ||
          attempts >= maxDiscoveryWideAttemptsPerPage) {
        remove.add(key);
      }
    }
    for (final key in remove) {
      _pendingRetries.remove(key);
    }
  }

  void _pruneAllPending() {
    final keys = _pendingRetries.keys.toList(growable: false);
    for (final key in keys) {
      final state = _stateByTag[key.tag];
      if (state == null || !_isRetryablePending(state, key.page)) {
        _pendingRetries.remove(key);
      }
    }
  }
}

class _WideTagState {
  final String tag;
  final String canonicalKey;
  final Set<int> attemptedPages = <int>{};
  final Map<int, int> attempts = <int, int>{};
  int? observedMaxPage;
  int retryAttemptsUsed = 0;
  int deeperBandCursor = 0;
  int olderBandCursor = 0;
  bool exhausted = false;

  _WideTagState(this.tag, this.canonicalKey);
}

class _WideRequest {
  final String tag;
  final int page;
  final bool isRetry;

  const _WideRequest({
    required this.tag,
    required this.page,
    required this.isRetry,
  });
}
