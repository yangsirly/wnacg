import 'package:flutter/foundation.dart';

/// A measurement window retains at most this many transient work IDs. Never
/// evict and recount an old ID: after the bound, new works are not measured.
const int maxRecommendStatsWorks = 512;

typedef RecommendStatsSuggestionFilter = bool Function(int workId);

/// Local, aggregate-only view. No IDs, titles, tags, dates or account keys.
class RecommendStatsSnapshot {
  final bool enabled;
  final int exposures;
  final int openings;
  final int favorites;
  final int completions;

  const RecommendStatsSnapshot({
    required this.enabled,
    required this.exposures,
    required this.openings,
    required this.favorites,
    required this.completions,
  });

  /// Opening actions / unique generated suggestions, NOT viewport impressions
  /// or a population-wide recommendation quality estimate. Reopening can make
  /// this exceed 100%; it is deliberately not presented as a conversion rate.
  double? get openingRatio => exposures == 0 ? null : openings / exposures;

  double? get favoriteRatio => openings == 0 ? null : favorites / openings;

  double? get completionRatio => openings == 0 ? null : completions / openings;

  bool get limitReached => exposures >= maxRecommendStatsWorks;
}

/// Screen-owned, default-off counters. No persistence, clock, network, timers,
/// history scans or global instance. IDs exist only in this bounded RAM map.
///
/// Integrators must submit only newly generated/revealed, filter-accepted picks
/// after an explicit action (never build/scroll callbacks). Capture [generation]
/// before asynchronous work so reset/opt-in cannot count an older action.
class RecommendStats extends ChangeNotifier {
  final bool Function()? _isContextCurrent;
  final Set<int> _observed = <int>{};
  bool _enabled = false;
  bool _disposed = false;
  int _generation = 0;
  int _openings = 0;
  int _favorites = 0;
  int _completions = 0;
  RecommendStatsAttribution? _currentOpen;

  static const int _opened = 1;
  static const int _favorited = 2;
  static const int _completed = 4;

  RecommendStats({bool Function()? isContextCurrent})
    : _isContextCurrent = isContextCurrent;

  int get generation => _generation;

  RecommendStatsSnapshot get snapshot => RecommendStatsSnapshot(
    enabled: _enabled,
    exposures: _observed.length,
    openings: _openings,
    favorites: _favorites,
    completions: _completions,
  );

  bool get _canRecord =>
      !_disposed && _enabled && (_isContextCurrent?.call() ?? true);

  /// Switches the in-memory measurement window without mixing hosts, sessions,
  /// or taste styles. The explicit enabled setting is retained.
  void setScope(String scope) {
    if (_disposed || scope == _scope) return;
    _scope = scope;
    _clear();
    if (_enabled) notifyListeners();
  }

  String _scope = '';

  /// Turning OFF deletes counters and attribution immediately. Turning ON
  /// starts empty; previously generated results are never backfilled.
  void setEnabled(bool enabled) {
    if (_disposed || enabled == _enabled) return;
    _clear();
    _enabled = enabled;
    notifyListeners();
  }

  /// Delete counts and all transient IDs; retain the explicit opt-in setting.
  void reset() {
    if (_disposed) return;
    _clear();
    notifyListeners();
  }

  void _clear() {
    _generation++;
    _observed.clear();
    _currentOpen = null;
    _openings = 0;
    _favorites = 0;
    _completions = 0;
  }

  void observeSuggestions(
    Iterable<int> workIds, {
    required int generation,
    RecommendStatsSuggestionFilter? isAccepted,
  }) {
    if (!_canRecord || generation != _generation) return;
    final previousCount = _observed.length;
    // Bound work as well as retained memory, even for an accidental huge input.
    for (final id in workIds.take(maxRecommendStatsWorks)) {
      if (_observed.length >= maxRecommendStatsWorks) break;
      if (id > 0 && (isAccepted?.call(id) ?? true)) {
        _observed.add(id);
      }
    }
    if (previousCount != _observed.length) notifyListeners();
  }

  /// Count a unique opened work only if it was measured in this window.
  /// At most one live recommendation open path can own confirmation signals.
  RecommendStatsAttribution? openSuggestion(int workId) {
    _currentOpen = null;
    if (!_canRecord || !_observed.contains(workId)) return null;
    final attribution = RecommendStatsAttribution._(this, workId);
    _currentOpen = attribution;
    _mark(attribution, workId, _opened);
    return attribution;
  }

  bool _accepts(RecommendStatsAttribution attribution) =>
      _canRecord && identical(_currentOpen, attribution);

  bool _mark(RecommendStatsAttribution attribution, int workId, int flag) {
    if (!_accepts(attribution) || attribution._workId != workId) return false;
    if ((attribution._flags & flag) != 0) return false;
    attribution._flags |= flag;
    if (flag == _opened) _openings++;
    if (flag == _favorited) _favorites++;
    if (flag == _completed) _completions++;
    notifyListeners();
    return true;
  }

  @override
  void dispose() {
    _clear();
    _enabled = false;
    _disposed = true;
    super.dispose();
  }
}

/// Capability for one current recommendation -> detail -> reader path. Never
/// look it up globally by ID or attach it to related/search/history opens.
class RecommendStatsAttribution {
  final RecommendStats _owner;
  final int _workId;
  int _flags = 0;

  RecommendStatsAttribution._(this._owner, this._workId);

  bool get isActive => _owner._accepts(this);

  /// Only after a new explicit favorite ADD has been reliably confirmed, not
  /// an optimistic tap, existing-membership probe, feedback vote or removal.
  bool confirmFavorite({required int workId}) =>
      _owner._mark(this, workId, RecommendStats._favorited);

  /// Only after a reliable explicit read-complete signal for this same work.
  /// Opening a reader, elapsed time, downloads and route pop are NOT completion.
  bool confirmCompletion({required int workId}) =>
      _owner._mark(this, workId, RecommendStats._completed);

  void close() {
    if (identical(_owner._currentOpen, this)) _owner._currentOpen = null;
  }
}
