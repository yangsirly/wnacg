import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/login_state.dart' as login_config;
import 'package:wnacg/lab/recommend/discovery_state_store.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart' show TagFeedbackVote;

import 'discover_models.dart';
import 'discover_store.dart';

/// Immutable, read-only snapshot of active Recommend preferences bridged to
/// Discover filtering and ranking.
///
/// Always [empty] when Recommend is disabled, reset, corrupt, or suspended
/// across an account/session switch.
class BridgedRecommendPreferences {
  static const BridgedRecommendPreferences empty =
      BridgedRecommendPreferences._(
        active: false,
        excludedTags: <String>{},
        tagWeights: <String, double>{},
        dismissedWorkIds: <int>{},
        dislikedWorkIds: <int>{},
      );

  final bool active;

  /// Active Recommend excluded tags from the active style.
  final Set<String> excludedTags;

  /// Active style tag affinity weights (`tag -> signed weight`).
  final Map<String, double> tagWeights;

  /// Persisted dismissed work IDs from `lab_discovery_state_v1`.
  final Set<int> dismissedWorkIds;

  /// Active explicit disliked work IDs from Recommend feedback/profile.
  final Set<int> dislikedWorkIds;

  const BridgedRecommendPreferences._({
    required this.active,
    required this.excludedTags,
    required this.tagWeights,
    required this.dismissedWorkIds,
    required this.dislikedWorkIds,
  });

  factory BridgedRecommendPreferences({
    bool active = true,
    Iterable<String> excludedTags = const <String>[],
    Map<String, double> tagWeights = const <String, double>{},
    Iterable<int> dismissedWorkIds = const <int>[],
    Iterable<int> dislikedWorkIds = const <int>[],
  }) {
    if (!active) {
      return empty;
    }
    final cleanedTags = <String>{
      for (final raw in excludedTags)
        if (raw.trim().isNotEmpty) raw.trim(),
    };
    final cleanedWeights = <String, double>{};
    for (final entry in tagWeights.entries) {
      final key = entry.key.trim();
      final value = entry.value;
      if (key.isEmpty || !value.isFinite || value == 0.0) {
        continue;
      }
      cleanedWeights[key] = value;
    }
    final cleanedDismissed = <int>{
      for (final id in dismissedWorkIds)
        if (id > 0) id,
    };
    final cleanedDisliked = <int>{
      for (final id in dislikedWorkIds)
        if (id > 0) id,
    };
    if (cleanedTags.isEmpty &&
        cleanedWeights.isEmpty &&
        cleanedDismissed.isEmpty &&
        cleanedDisliked.isEmpty) {
      return empty;
    }
    return BridgedRecommendPreferences._(
      active: true,
      excludedTags: Set<String>.unmodifiable(cleanedTags),
      tagWeights: Map<String, double>.unmodifiable(cleanedWeights),
      dismissedWorkIds: Set<int>.unmodifiable(cleanedDismissed),
      dislikedWorkIds: Set<int>.unmodifiable(cleanedDisliked),
    );
  }

  bool get isEmpty => !active;
  bool get hasExclusions =>
      active &&
      (excludedTags.isNotEmpty ||
          dismissedWorkIds.isNotEmpty ||
          dislikedWorkIds.isNotEmpty);
  bool get hasTagWeights => active && tagWeights.isNotEmpty;
  bool get needsTagMetadata =>
      active && (excludedTags.isNotEmpty || tagWeights.isNotEmpty);

  /// Converts bridged exclusions into transient, non-persisted [DiscoverRule]s.
  ///
  /// Excluded tags use [DiscoverRuleTarget.tag] so works with unknown local
  /// metadata are always retained, and Discover keep-exceptions continue to
  /// take precedence over all exclusions.
  List<DiscoverRule> toExclusionRules() {
    if (!hasExclusions) {
      return const <DiscoverRule>[];
    }
    final rules = <DiscoverRule>[
      for (final tag in excludedTags)
        DiscoverRule(
          id: 'bridge:recommend_tag:$tag',
          kind: DiscoverRuleKind.exclude,
          keyword: tag,
          note: '阅读偏好排除',
          target: DiscoverRuleTarget.tag,
        ),
      for (final id in dismissedWorkIds)
        DiscoverRule(
          id: 'bridge:recommend_dismissed:$id',
          kind: DiscoverRuleKind.exclude,
          keyword: '$id',
          note: '发现已忽略',
          target: DiscoverRuleTarget.workDislike,
        ),
      for (final id in dislikedWorkIds)
        if (!dismissedWorkIds.contains(id))
          DiscoverRule(
            id: 'bridge:recommend_disliked:$id',
            kind: DiscoverRuleKind.exclude,
            keyword: '$id',
            note: '阅读偏好不喜欢',
            target: DiscoverRuleTarget.workDislike,
          ),
    ];
    return List<DiscoverRule>.unmodifiable(rules);
  }

  /// Returns a transient [DiscoverRuleSet] combining [rules] with bridged
  /// exclusions, without mutating or persisting [rules].
  DiscoverRuleSet mergeExclusionsInto(DiscoverRuleSet rules) {
    if (!hasExclusions) {
      return rules;
    }
    return DiscoverRuleSet(<DiscoverRule>[
      ...rules.rules,
      ...toExclusionRules(),
    ]);
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    return other is BridgedRecommendPreferences &&
        other.active == active &&
        setEquals(other.excludedTags, excludedTags) &&
        mapEquals(other.tagWeights, tagWeights) &&
        setEquals(other.dismissedWorkIds, dismissedWorkIds) &&
        setEquals(other.dislikedWorkIds, dislikedWorkIds);
  }

  @override
  int get hashCode => Object.hash(
    active,
    Object.hashAllUnordered(excludedTags),
    Object.hashAllUnordered(
      tagWeights.entries.map((entry) => Object.hash(entry.key, entry.value)),
    ),
    Object.hashAllUnordered(dismissedWorkIds),
    Object.hashAllUnordered(dislikedWorkIds),
  );
}

/// Lightweight snapshot of the active account/origin session used to enforce
/// privacy boundaries on bridged preferences.
class BridgeSessionSnapshot {
  final String origin;
  final bool isLoggedIn;
  final int loginSessionVersion;
  final String customKey;
  final String? accountScope;
  final bool isVerifying;

  const BridgeSessionSnapshot({
    required this.origin,
    required this.isLoggedIn,
    required this.loginSessionVersion,
    this.customKey = '',
    this.accountScope,
    this.isVerifying = false,
  });
}

String? _normalizeAccountScope(String? raw) {
  final trimmed = raw?.trim();
  if (trimmed == null || trimmed.isEmpty) {
    return null;
  }
  return trimmed;
}

BridgeSessionSnapshot defaultBridgeSessionReader() {
  final origin = currentDiscoverOrigin();
  var loggedIn = false;
  var verifying = false;
  var version = 0;
  String? accountScope;
  try {
    final state = login_config.loginState;
    loggedIn = state == login_config.LoginState.success;
    verifying = state == login_config.LoginState.logging;
    version = login_config.loginSessionVersion;
  } catch (_) {
    loggedIn = false;
    verifying = false;
    version = 0;
  }
  try {
    accountScope = account.activeAccountScope();
  } catch (_) {
    accountScope = null;
  }
  return BridgeSessionSnapshot(
    origin: origin,
    isLoggedIn: loggedIn,
    loginSessionVersion: version,
    accountScope: accountScope,
    isVerifying: verifying,
  );
}

class _BridgeControllerSignature {
  final bool isEnabled;
  final int styleEpoch;
  final Object? storageIssue;
  final Object storedState;
  final Object? ranking;

  const _BridgeControllerSignature({
    required this.isEnabled,
    required this.styleEpoch,
    required this.storageIssue,
    required this.storedState,
    required this.ranking,
  });

  factory _BridgeControllerSignature.capture(
    TagRecommendController controller,
  ) {
    final snapshot = controller.snapshot;
    return _BridgeControllerSignature(
      isEnabled: snapshot.isEnabled,
      styleEpoch: controller.styleEpoch,
      storageIssue: snapshot.storageIssue,
      storedState: snapshot.stored,
      ranking: snapshot.ranking,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    return other is _BridgeControllerSignature &&
        other.isEnabled == isEnabled &&
        other.styleEpoch == styleEpoch &&
        identical(other.storageIssue, storageIssue) &&
        identical(other.storedState, storedState) &&
        identical(other.ranking, ranking);
  }

  @override
  int get hashCode => Object.hash(
    isEnabled,
    styleEpoch,
    identityHashCode(storageIssue),
    identityHashCode(storedState),
    identityHashCode(ranking),
  );
}

class _BridgeSessionSignal {
  final String origin;
  final bool isLoggedIn;
  final int loginSessionVersion;
  final String customKey;
  final String? accountScope;
  final bool isVerifying;
  final bool suspended;
  final bool allowed;

  const _BridgeSessionSignal({
    required this.origin,
    required this.isLoggedIn,
    required this.loginSessionVersion,
    required this.customKey,
    required this.accountScope,
    required this.isVerifying,
    required this.suspended,
    required this.allowed,
  });

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    return other is _BridgeSessionSignal &&
        other.origin == origin &&
        other.isLoggedIn == isLoggedIn &&
        other.loginSessionVersion == loginSessionVersion &&
        other.customKey == customKey &&
        other.accountScope == accountScope &&
        other.isVerifying == isVerifying &&
        other.suspended == suspended &&
        other.allowed == allowed;
  }

  @override
  int get hashCode => Object.hash(
    origin,
    isLoggedIn,
    loginSessionVersion,
    customKey,
    accountScope,
    isVerifying,
    suspended,
    allowed,
  );
}

/// Read-only local bridge exposing active Recommend excluded tags, active style
/// tag weights, and dismissed work IDs to Discover filtering and ranking.
///
/// Guarantees:
/// - Read-only: never modifies `lab_tag_recommend_v1`, `lab_discovery_state_v1`,
///   or `lab_discover_rules_v1:<source>`.
/// - Zero network requests and zero background timers.
/// - Automatically returns [BridgedRecommendPreferences.empty] whenever
///   Recommend is disabled, reset, corrupt, or switched across account sessions.
class RecommendPreferenceBridge extends ChangeNotifier {
  final TagRecommendController _controller;
  final DiscoveryStateStore _discoveryStateStore;
  final BridgeSessionSnapshot Function() _sessionReader;
  final bool _subscribeGlobalEvents;

  String? _boundOrigin;
  bool _boundWasLoggedIn = false;
  int _boundLoginVersion = 0;
  String _boundCustomKey = '';
  String? _boundAccountScope;
  bool _suspendedForSessionSwitch = false;
  int _lastObservedStyleEpoch = -1;
  bool _lastObservedEnabled = false;
  _BridgeControllerSignature? _lastControllerSignature;
  bool _listenersAttached = false;
  bool _disposed = false;
  _BridgeSessionSignal? _lastSessionSignal;

  RecommendPreferenceBridge({
    TagRecommendController? controller,
    DiscoveryStateStore? discoveryStateStore,
    BridgeSessionSnapshot Function()? sessionReader,
    bool subscribeGlobalEvents = true,
  }) : _controller = controller ?? labTagRecommendController,
       _discoveryStateStore = discoveryStateStore ?? DiscoveryStateStore(),
       _sessionReader = sessionReader ?? defaultBridgeSessionReader,
       _subscribeGlobalEvents = subscribeGlobalEvents {
    _attachListeners();
  }

  /// Reactive listenable emitting whenever bridged preferences or session
  /// boundary state change.
  Listenable get changes => this;

  void _notifySafe() {
    if (_disposed) {
      return;
    }
    notifyListeners();
  }

  void _attachListeners() {
    if (_listenersAttached) {
      return;
    }
    _listenersAttached = true;
    _lastObservedStyleEpoch = _controller.styleEpoch;
    _lastObservedEnabled = _controller.isEnabled;
    _lastControllerSignature = _BridgeControllerSignature.capture(_controller);
    _controller.addListener(_onControllerChanged);
    DiscoveryStateStore.changes.addListener(_onDiscoveryStateChanged);
    if (_subscribeGlobalEvents) {
      login_config.loginEvent.addListener(_onSessionEvent);
      host_config.hostEvent.addListener(_onSessionEvent);
    }
  }

  @override
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    if (_listenersAttached) {
      _listenersAttached = false;
      _controller.removeListener(_onControllerChanged);
      DiscoveryStateStore.changes.removeListener(_onDiscoveryStateChanged);
      if (_subscribeGlobalEvents) {
        login_config.loginEvent.removeListener(_onSessionEvent);
        host_config.hostEvent.removeListener(_onSessionEvent);
      }
    }
    super.dispose();
  }

  void _onControllerChanged() {
    final nextSignature = _BridgeControllerSignature.capture(_controller);
    final enabled = _controller.isEnabled;
    final styleEpoch = _controller.styleEpoch;
    if (!enabled) {
      // Disabled or reset: clear session binding so a later explicit opt-in
      // binds cleanly to whatever session is active then.
      _boundOrigin = null;
      _boundWasLoggedIn = false;
      _boundLoginVersion = 0;
      _boundCustomKey = '';
      _boundAccountScope = null;
      _suspendedForSessionSwitch = false;
      _lastSessionSignal = null;
    } else if (!_lastObservedEnabled || styleEpoch != _lastObservedStyleEpoch) {
      // Explicit enable or style mutation in the current session re-binds.
      _bindCurrentSession();
      _lastSessionSignal = null;
    }
    _lastObservedEnabled = enabled;
    _lastObservedStyleEpoch = styleEpoch;
    if (nextSignature == _lastControllerSignature) {
      return;
    }
    _lastControllerSignature = nextSignature;
    _notifySafe();
  }

  void _onDiscoveryStateChanged() {
    _notifySafe();
  }

  void _onSessionEvent() {
    final current = _sessionReader();
    final allowed = _evaluateSessionBoundaryFor(current);
    final signal = _BridgeSessionSignal(
      origin: current.origin,
      isLoggedIn: current.isLoggedIn,
      loginSessionVersion: current.loginSessionVersion,
      customKey: current.customKey,
      accountScope: _normalizeAccountScope(current.accountScope),
      isVerifying: current.isVerifying,
      suspended: _suspendedForSessionSwitch,
      allowed: allowed,
    );
    if (signal == _lastSessionSignal) {
      return;
    }
    _lastSessionSignal = signal;
    _notifySafe();
  }

  void _bindCurrentSession() {
    final current = _sessionReader();
    if (current.isVerifying) {
      _boundOrigin = null;
      _boundWasLoggedIn = false;
      _boundLoginVersion = 0;
      _boundCustomKey = '';
      _boundAccountScope = null;
      _suspendedForSessionSwitch = false;
      return;
    }
    _boundOrigin = current.origin;
    _boundWasLoggedIn = current.isLoggedIn;
    _boundLoginVersion = current.loginSessionVersion;
    _boundCustomKey = current.customKey;
    _boundAccountScope = current.isLoggedIn
        ? _normalizeAccountScope(current.accountScope)
        : null;
    _suspendedForSessionSwitch = false;
  }

  bool _evaluateSessionBoundary() {
    final current = _sessionReader();
    final allowed = _evaluateSessionBoundaryFor(current);
    _lastSessionSignal = _BridgeSessionSignal(
      origin: current.origin,
      isLoggedIn: current.isLoggedIn,
      loginSessionVersion: current.loginSessionVersion,
      customKey: current.customKey,
      accountScope: _normalizeAccountScope(current.accountScope),
      isVerifying: current.isVerifying,
      suspended: _suspendedForSessionSwitch,
      allowed: allowed,
    );
    return allowed;
  }

  bool _evaluateSessionBoundaryFor(BridgeSessionSnapshot current) {
    if (_suspendedForSessionSwitch) {
      return false;
    }
    if (current.isVerifying) {
      // Transient LoginState.logging verification: fail closed without
      // latching suspension so the same account resumes once verified.
      return false;
    }
    final currentScope = _normalizeAccountScope(current.accountScope);
    if (_boundOrigin == null) {
      _boundOrigin = current.origin;
      _boundWasLoggedIn = current.isLoggedIn;
      _boundLoginVersion = current.loginSessionVersion;
      _boundCustomKey = current.customKey;
      _boundAccountScope = current.isLoggedIn ? currentScope : null;
      return true;
    }
    if (current.customKey != _boundCustomKey) {
      _suspendedForSessionSwitch = true;
      return false;
    }
    if (_boundWasLoggedIn && !current.isLoggedIn) {
      // Logged out from a previously logged-in session.
      _suspendedForSessionSwitch = true;
      return false;
    }

    final hasMatchingVerifiedScope =
        _boundAccountScope != null &&
        currentScope != null &&
        currentScope == _boundAccountScope;

    if (current.origin != _boundOrigin) {
      final isSameMirrorFamily = host_config.areSameWnacgMirrorFamily(
        _boundOrigin,
        current.origin,
      );
      final canRotateMirror =
          isSameMirrorFamily &&
          ((!_boundWasLoggedIn && !current.isLoggedIn) ||
              (!_boundWasLoggedIn && current.isLoggedIn) ||
              (_boundWasLoggedIn &&
                  current.isLoggedIn &&
                  hasMatchingVerifiedScope));
      if (canRotateMirror) {
        _boundOrigin = current.origin;
      } else {
        _suspendedForSessionSwitch = true;
        return false;
      }
    }

    if (_boundWasLoggedIn && current.isLoggedIn) {
      if (hasMatchingVerifiedScope) {
        // Same verified account across mirror rotation or reloadLogin.
        _boundLoginVersion = current.loginSessionVersion;
      } else if (_boundAccountScope != null) {
        // Switched to a different account or lost verified account scope.
        _suspendedForSessionSwitch = true;
        return false;
      } else {
        // Legacy snapshot omitting accountScope: fall back to
        // loginSessionVersion check so callers remain fail-closed.
        if (current.loginSessionVersion != _boundLoginVersion) {
          _suspendedForSessionSwitch = true;
          return false;
        }
        if (currentScope != null) {
          _boundAccountScope = currentScope;
        }
      }
    } else if (!_boundWasLoggedIn && current.isLoggedIn) {
      // Initial cold-start login hydration on the same origin or mirror family.
      _boundWasLoggedIn = true;
      _boundLoginVersion = current.loginSessionVersion;
      _boundAccountScope = currentScope;
    }
    return true;
  }

  /// Loads bridged excluded tags and dismissed work IDs for Updates/Rank feed
  /// filtering without hydrating local reading history or downloads.
  Future<BridgedRecommendPreferences> loadForFiltering() =>
      load(includeWeights: false);

  /// Loads bridged excluded tags, active style tag weights, and dismissed work
  /// IDs for Discover's opt-in recommendation ranking.
  Future<BridgedRecommendPreferences> loadForRanking() =>
      load(includeWeights: true);

  /// Refreshes the underlying [DiscoveryStateStore] cache after external
  /// storage writes (such as cloud sync or local backup restore).
  Future<void> reloadDiscoveryStateAfterExternalStorageWrite() async {
    await _discoveryStateStore.reloadAfterExternalStorageWrite();
    _notifySafe();
  }

  /// Loads the current read-only snapshot of bridged Recommend preferences.
  Future<BridgedRecommendPreferences> load({
    required bool includeWeights,
  }) async {
    if (!_evaluateSessionBoundary()) {
      return BridgedRecommendPreferences.empty;
    }
    try {
      await _controller.ensureOptInLoaded();
    } catch (_) {
      return BridgedRecommendPreferences.empty;
    }
    if (!_evaluateSessionBoundary() ||
        !_controller.isEnabled ||
        _controller.storageIssue != null) {
      return BridgedRecommendPreferences.empty;
    }

    if (includeWeights && _controller.snapshot.ranking == null) {
      try {
        await _controller.loadView();
      } catch (_) {
        // Local dataset unavailable in minimal environment; degrade gracefully
        // to whatever exclusions/profile are already available.
      }
      if (!_evaluateSessionBoundary() ||
          !_controller.isEnabled ||
          _controller.storageIssue != null) {
        return BridgedRecommendPreferences.empty;
      }
    }

    final snap = _controller.snapshot;
    final profile = snap.ranking?.profile;

    final excludedTags = <String>{
      ...snap.stored.importedTags.excludedTags,
      if (profile != null) ...profile.excludedTags,
    };

    final dislikedIds = <int>{
      for (final entry in snap.stored.feedback.values)
        if (entry.workId > 0 && entry.vote == TagFeedbackVote.dislike)
          entry.workId,
      if (profile != null) ...profile.dislikedWorkIds,
    };

    var dismissedIds = const <int>{};
    try {
      final discoveryState = await _discoveryStateStore.load();
      if (!_discoveryStateStore.hasCorruption) {
        dismissedIds = discoveryState.dismissedIds;
      }
    } catch (_) {
      // Missing/uninitialized local KV degrades safely to empty dismissals.
    }

    if (!_evaluateSessionBoundary() || !_controller.isEnabled) {
      return BridgedRecommendPreferences.empty;
    }

    final tagWeights = <String, double>{};
    if (includeWeights && profile != null && !profile.isColdStart) {
      for (final entry in profile.tagAffinities.values) {
        if (!entry.score.isFinite || entry.score == 0.0) {
          continue;
        }
        if (profile.excludedTags.contains(entry.canonicalTag)) {
          continue;
        }
        final key = entry.displayTag.trim().isNotEmpty
            ? entry.displayTag.trim()
            : entry.canonicalTag;
        if (key.isEmpty) {
          continue;
        }
        tagWeights[key] = entry.score;
      }
    }

    return BridgedRecommendPreferences(
      active: true,
      excludedTags: excludedTags,
      tagWeights: tagWeights,
      dismissedWorkIds: dismissedIds,
      dislikedWorkIds: dislikedIds,
    );
  }
}

RecommendPreferenceBridge recommendPreferenceBridge =
    RecommendPreferenceBridge();

/// Replaces the global [recommendPreferenceBridge] for isolated tests.
@visibleForTesting
void configureRecommendPreferenceBridgeForTest(
  RecommendPreferenceBridge bridge,
) {
  recommendPreferenceBridge.dispose();
  recommendPreferenceBridge = bridge;
}

/// Restores the default [recommendPreferenceBridge] after tests.
@visibleForTesting
void resetRecommendPreferenceBridgeForTest() {
  recommendPreferenceBridge.dispose();
  recommendPreferenceBridge = RecommendPreferenceBridge();
}
