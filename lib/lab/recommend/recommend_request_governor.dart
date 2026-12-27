// Central sequential request governor for personalized recommendation upstream
// calls.
//
// Guarantees:
// - Strictly sequential FIFO execution (zero concurrent recommendation
//   requests, zero background polling).
// - Enforces a minimum inter-request interval (300ms default in production;
//   injectable for deterministic tests).
// - Shared origin-scoped circuit breaker that trips immediately on HTTP 429,
//   Retry-After, SiteChallengeException, or SiteCrossOriginException and blocks
//   subsequent recommendation calls to that origin until cooldown expires.
// - Optional per-tap automatic request budget (<= 12-14 total requests across
//   tag pages, older-stratum probes, and automatic detail enrichment).

import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' show ClientException;
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/site.dart' as site;

import 'comic_tag_cache.dart' show normalizeComicTagCacheOrigin;
import 'recommend_helpers.dart' show clampRetryAfter, formatRetryAfterLabel;
import 'recommend_retry_after.dart' show folderAnalysisRetryAfter;

/// Default minimum sequential idle spacing between finishing one recommendation
/// upstream request and starting the next.
const Duration defaultRecommendGovernorMinInterval = Duration(
  milliseconds: 500,
);

/// Default cooldown window when an origin trips the circuit breaker without an
/// explicit `Retry-After` header.
const Duration defaultRecommendGovernorCircuitCooldown = Duration(seconds: 60);

/// Default consecutive transient failure threshold (HTTP 5xx without
/// `Retry-After`, timeout, or network socket/HTTP/TLS/client errors) before
/// opening an origin's transient-failure circuit breaker.
const int defaultRecommendGovernorTransientFailureThreshold = 3;

/// Default bounded cooldown window when an origin trips the circuit breaker due
/// to consecutive transient upstream failures (shorter than the 60s rate-limit
/// cooldown for faster recovery after brief blips).
const Duration defaultRecommendGovernorTransientCooldown = Duration(
  seconds: 20,
);

/// Maximum `Retry-After` cooldown accepted from upstream headers.
const Duration maxRecommendGovernorCircuitCooldown = Duration(minutes: 5);

/// Default total upstream request budget for one automatic wide discovery tap
/// (tag pages + older-stratum probes + automatic detail enrichment).
const int defaultAutoWideTapRequestBudget = 12;

/// Hard upper bound for one automatic wide discovery tap budget.
const int maxAutoWideTapRequestBudget = 14;

/// Default bounded per-tap upstream request budget for manual targeted rerank,
/// strictly lower than [defaultManualFullRerankTapBudget].
const int defaultManualTargetedRerankTapBudget = 16;

/// Default bounded per-tap upstream request budget for manual full-candidate
/// rerank (`enrichAllCandidates`), preventing a single tap from issuing 150
/// unbudgeted detail requests.
const int defaultManualFullRerankTapBudget = 24;

/// Hard upper bound for one manual full-candidate rerank tap budget.
const int maxManualFullRerankTapBudget = 36;

/// Reason an origin-scoped circuit breaker tripped.
enum RecommendCircuitTripReason { rateLimited, siteBlocked, transientFailure }

/// Raised immediately when an origin's circuit breaker is open.
class RecommendGovernorCircuitOpenException implements Exception {
  final String origin;
  final RecommendCircuitTripReason reason;
  final Duration? retryAfter;
  final Object? cause;

  const RecommendGovernorCircuitOpenException({
    required this.origin,
    required this.reason,
    this.retryAfter,
    this.cause,
  });

  bool get isRateLimited => reason == RecommendCircuitTripReason.rateLimited;
  bool get isSiteBlocked => reason == RecommendCircuitTripReason.siteBlocked;
  bool get isTransientFailure =>
      reason == RecommendCircuitTripReason.transientFailure;

  @override
  String toString() =>
      'RecommendGovernorCircuitOpenException(${reason.name}, origin=$origin)';
}

/// Raised when a caller's per-tap automatic request budget is exhausted.
class RecommendGovernorBudgetExhaustedException implements Exception {
  final int used;
  final int limit;

  const RecommendGovernorBudgetExhaustedException({
    required this.used,
    required this.limit,
  });

  @override
  String toString() =>
      'RecommendGovernorBudgetExhaustedException($used/$limit)';
}

/// Raised when an operation is cancelled before or during governor pacing.
class RecommendGovernorCancelledException implements Exception {
  const RecommendGovernorCancelledException();

  @override
  String toString() => 'RecommendGovernorCancelledException';
}

/// Mutable per-tap automatic upstream request budget shared across tag-page
/// fetches, older-stratum probes, and automatic detail enrichment.
class RecommendTapBudget {
  final int limit;
  int _used = 0;

  RecommendTapBudget({int limit = defaultAutoWideTapRequestBudget})
    : limit = limit < 0
          ? 0
          : (limit > maxAutoWideTapRequestBudget
                ? maxAutoWideTapRequestBudget
                : limit);

  /// Bounded per-tap budget for manual full-candidate rerank slices.
  RecommendTapBudget.manual({int limit = defaultManualFullRerankTapBudget})
    : limit = limit < 0
          ? 0
          : (limit > maxManualFullRerankTapBudget
                ? maxManualFullRerankTapBudget
                : limit);

  int get used => _used;
  int get remaining => limit > _used ? limit - _used : 0;
  bool get isExhausted => _used >= limit;

  bool tryConsume() {
    if (_used >= limit) {
      return false;
    }
    _used++;
    return true;
  }
}

class _OriginCircuitState {
  final RecommendCircuitTripReason reason;
  final DateTime opensUntil;
  final Duration? retryAfter;

  const _OriginCircuitState({
    required this.reason,
    required this.opensUntil,
    this.retryAfter,
  });
}

/// Central sequential request governor and origin-scoped circuit breaker for
/// all recommendation upstream requests.
class RecommendRequestGovernor {
  final Duration minInterval;
  final Duration defaultCooldown;
  final int transientFailureThreshold;
  final Duration transientCooldown;
  final DateTime Function() _now;
  final Future<void> Function(Duration delay) _sleep;

  Future<void> _tail = Future<void>.value();
  DateTime? _lastRequestFinishedAt;
  final Map<String, _OriginCircuitState> _circuits =
      <String, _OriginCircuitState>{};
  final Map<String, int> _transientFailureStreaks = <String, int>{};

  RecommendRequestGovernor({
    this.minInterval = defaultRecommendGovernorMinInterval,
    this.defaultCooldown = defaultRecommendGovernorCircuitCooldown,
    int transientFailureThreshold =
        defaultRecommendGovernorTransientFailureThreshold,
    Duration transientCooldown = defaultRecommendGovernorTransientCooldown,
    DateTime Function()? now,
    Future<void> Function(Duration delay)? sleep,
  }) : transientFailureThreshold = transientFailureThreshold < 1
           ? 1
           : transientFailureThreshold,
       transientCooldown = transientCooldown.isNegative
           ? Duration.zero
           : transientCooldown,
       _now = now ?? DateTime.now,
       _sleep = sleep ?? Future<void>.delayed;

  String _normalizeOriginKey(String origin) {
    final normalized = normalizeComicTagCacheOrigin(origin);
    if (normalized.isNotEmpty) {
      return normalized;
    }
    final trimmed = origin.trim().toLowerCase();
    return trimmed.isEmpty ? '__default__' : trimmed;
  }

  _OriginCircuitState? _activeCircuit(String originKey) {
    final state = _circuits[originKey];
    if (state == null) {
      return null;
    }
    if (!_now().isBefore(state.opensUntil)) {
      _circuits.remove(originKey);
      return null;
    }
    return state;
  }

  /// True while [origin] is paused due to a recent HTTP 429, `Retry-After`,
  /// site challenge/cross-origin block, or consecutive transient failures.
  bool isCircuitOpen(String origin) =>
      _activeCircuit(_normalizeOriginKey(origin)) != null;

  /// Active circuit trip reason for [origin], or `null` if closed.
  RecommendCircuitTripReason? circuitTripReason(String origin) =>
      _activeCircuit(_normalizeOriginKey(origin))?.reason;

  /// Remaining cooldown duration for [origin], or `null` if closed.
  Duration? remainingCooldown(String origin) {
    final state = _activeCircuit(_normalizeOriginKey(origin));
    if (state == null) {
      return null;
    }
    final diff = state.opensUntil.difference(_now());
    return diff.isNegative ? Duration.zero : diff;
  }

  /// Resets the consecutive transient failure counter for [origin] after a
  /// successful upstream call.
  void recordSuccess(String origin) {
    _transientFailureStreaks.remove(_normalizeOriginKey(origin));
  }

  bool _isTransientUpstreamFailure(Object error) {
    if (error is site.SiteHttpException) {
      return error.statusCode >= 500 && error.statusCode < 600;
    }
    if (error is account.AccountException) {
      final status = error.statusCode;
      return status != null && status >= 500 && status < 600;
    }
    return error is TimeoutException ||
        error is SocketException ||
        error is HttpException ||
        error is HandshakeException ||
        error is ClientException;
  }

  /// Records an upstream error against [origin] and trips the circuit breaker
  /// immediately on HTTP 429, `Retry-After`, or a site challenge/block, or
  /// after [transientFailureThreshold] consecutive transient upstream failures.
  ///
  /// Returns the resulting [RecommendGovernorCircuitOpenException] (with
  /// [RecommendGovernorCircuitOpenException.cause] set to [error]) when this
  /// error opens the circuit breaker, or `null` otherwise.
  RecommendGovernorCircuitOpenException? recordError(
    String origin,
    Object error, {
    Duration? rateLimitCooldownOverride,
  }) {
    final originKey = _normalizeOriginKey(origin);
    final retryAfter = folderAnalysisRetryAfter(error);
    final isHttp429 =
        (error is site.SiteHttpException && error.statusCode == 429) ||
        (error is account.AccountException && error.statusCode == 429);
    if (isHttp429 || retryAfter != null) {
      _transientFailureStreaks.remove(originKey);
      var cooldown = defaultCooldown;
      if (retryAfter != null && retryAfter > Duration.zero) {
        cooldown = retryAfter > maxRecommendGovernorCircuitCooldown
            ? maxRecommendGovernorCircuitCooldown
            : retryAfter;
      } else if (rateLimitCooldownOverride != null &&
          rateLimitCooldownOverride > Duration.zero &&
          rateLimitCooldownOverride < cooldown) {
        cooldown = rateLimitCooldownOverride;
      }
      _circuits[originKey] = _OriginCircuitState(
        reason: RecommendCircuitTripReason.rateLimited,
        opensUntil: _now().add(cooldown),
        retryAfter: retryAfter,
      );
      return RecommendGovernorCircuitOpenException(
        origin: originKey,
        reason: RecommendCircuitTripReason.rateLimited,
        retryAfter: retryAfter,
        cause: error,
      );
    }
    if (error is site.SiteChallengeException ||
        error is site.SiteCrossOriginException ||
        (error is account.AccountException &&
            (error.stage == account.AccountFailureStage.challengeOrBlocked ||
                error.kind == account.AccountErrorKind.crossOriginBlocked))) {
      _transientFailureStreaks.remove(originKey);
      _circuits[originKey] = _OriginCircuitState(
        reason: RecommendCircuitTripReason.siteBlocked,
        opensUntil: _now().add(defaultCooldown),
      );
      return RecommendGovernorCircuitOpenException(
        origin: originKey,
        reason: RecommendCircuitTripReason.siteBlocked,
        cause: error,
      );
    }
    if (_isTransientUpstreamFailure(error)) {
      final streak = (_transientFailureStreaks[originKey] ?? 0) + 1;
      if (streak >= transientFailureThreshold) {
        _transientFailureStreaks.remove(originKey);
        _circuits[originKey] = _OriginCircuitState(
          reason: RecommendCircuitTripReason.transientFailure,
          opensUntil: _now().add(transientCooldown),
        );
        return RecommendGovernorCircuitOpenException(
          origin: originKey,
          reason: RecommendCircuitTripReason.transientFailure,
          cause: error,
        );
      } else {
        _transientFailureStreaks[originKey] = streak;
      }
    }
    return null;
  }

  /// Executes [action] sequentially under the governor's pacing, per-tap
  /// budget, and origin-scoped circuit breaker.
  Future<T> run<T>({
    required String origin,
    required Future<T> Function() action,
    bool Function()? isCurrent,
    RecommendTapBudget? tapBudget,
    Duration? minIntervalOverride,
    Duration? rateLimitCooldownOverride,
  }) {
    final result = _tail.then((_) async {
      if (isCurrent != null && !isCurrent()) {
        throw const RecommendGovernorCancelledException();
      }
      final originKey = _normalizeOriginKey(origin);
      final openCircuit = _activeCircuit(originKey);
      if (openCircuit != null) {
        throw RecommendGovernorCircuitOpenException(
          origin: originKey,
          reason: openCircuit.reason,
          retryAfter: openCircuit.retryAfter,
        );
      }
      if (tapBudget != null && tapBudget.isExhausted) {
        throw RecommendGovernorBudgetExhaustedException(
          used: tapBudget.used,
          limit: tapBudget.limit,
        );
      }
      final effectiveInterval = minIntervalOverride ?? minInterval;
      if (effectiveInterval > Duration.zero && _lastRequestFinishedAt != null) {
        final elapsed = _now().difference(_lastRequestFinishedAt!);
        final remaining = effectiveInterval - elapsed;
        if (remaining > Duration.zero) {
          await _sleep(remaining);
          if (isCurrent != null && !isCurrent()) {
            throw const RecommendGovernorCancelledException();
          }
          final rechecked = _activeCircuit(originKey);
          if (rechecked != null) {
            throw RecommendGovernorCircuitOpenException(
              origin: originKey,
              reason: rechecked.reason,
              retryAfter: rechecked.retryAfter,
            );
          }
        }
      }
      if (tapBudget != null && !tapBudget.tryConsume()) {
        throw RecommendGovernorBudgetExhaustedException(
          used: tapBudget.used,
          limit: tapBudget.limit,
        );
      }
      try {
        final value = await action();
        recordSuccess(originKey);
        return value;
      } catch (error) {
        final tripped = recordError(
          originKey,
          error,
          rateLimitCooldownOverride: rateLimitCooldownOverride,
        );
        if (tripped != null) {
          throw tripped;
        }
        rethrow;
      } finally {
        _lastRequestFinishedAt = _now();
      }
    });
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }
}

/// Shared production request governor used across wide discovery, detail
/// enrichment, and whole-folder tag fetching.
final RecommendRequestGovernor recommendRequestGovernor =
    RecommendRequestGovernor();

/// Formats upstream site errors into concise Chinese status messages shared
/// across wide discovery scanning and Stage-2 detail enrichment.
String sanitizeWideSiteError(
  Object error, {
  required Duration retryAfterCap,
  required String challengeMessage,
  required String crossOriginMessage,
  required String parseMessage,
  required String timeoutMessage,
  required String fallbackMessage,
}) {
  if (error is site.SiteHttpException) {
    final safeCap = retryAfterCap.isNegative ? Duration.zero : retryAfterCap;
    final clampedRetryAfter = clampRetryAfter(error.retryAfter, safeCap);
    final hasWait =
        clampedRetryAfter != null && clampedRetryAfter > Duration.zero;
    if (error.statusCode == 429) {
      if (hasWait) {
        return '上游限流（HTTP 429，建议等待 ${formatRetryAfterLabel(clampedRetryAfter)}）';
      }
      return '上游限流（HTTP 429）';
    }
    if (hasWait) {
      return '站点响应异常（HTTP ${error.statusCode}，建议等待 ${formatRetryAfterLabel(clampedRetryAfter)}）';
    }
    return '站点响应异常（HTTP ${error.statusCode}）';
  }
  if (error is site.SiteChallengeException) {
    return challengeMessage;
  }
  if (error is site.SiteCrossOriginException) {
    return crossOriginMessage;
  }
  if (error is site.SiteParseException || error is FormatException) {
    return parseMessage;
  }
  if (error is TimeoutException) {
    return timeoutMessage;
  }
  return fallbackMessage;
}
