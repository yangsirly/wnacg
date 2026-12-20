import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:wnacg/backend/cache.dart'
    show
        ImageDownloadMetric,
        ImageLoadPriority,
        ImageRequestCancelToken,
        ImageRequestCancelledException;
import 'package:wnacg/basic/methods.dart';

import 'images.dart';

/// Propagates tab/container visibility into kept-alive descendants (such as
/// `IndexedStack` tabs in `AppScreen`) so inactive feeds immediately pause and
/// cancel queued prefetch work without losing scroll state.
class FeedVisibilityScope extends InheritedWidget {
  final bool isActive;
  final ValueListenable<bool>? activeListenable;

  const FeedVisibilityScope({
    required this.isActive,
    this.activeListenable,
    required super.child,
    super.key,
  });

  static bool isActiveOf(BuildContext context) {
    final scope =
        context.dependOnInheritedWidgetOfExactType<FeedVisibilityScope>();
    if (scope == null) {
      return true;
    }
    return scope.activeListenable?.value ?? scope.isActive;
  }

  static ValueListenable<bool>? listenableOf(BuildContext context) {
    final scope =
        context.dependOnInheritedWidgetOfExactType<FeedVisibilityScope>();
    return scope?.activeListenable;
  }

  @override
  bool updateShouldNotify(FeedVisibilityScope oldWidget) {
    return oldWidget.isActive != isActive ||
        oldWidget.activeListenable != activeListenable;
  }
}

/// Optional tuning knobs for feed prefetching. Production uses defaults
/// (`enabled: true`) with zero user configuration required.
class FeedPrefetchConfig {
  final bool enabled;
  final DateTime Function() clock;
  final int maxAutoPrefetchAttemptsPerPage;
  final int maxSessionPrefetchBytes;
  final int maxDecodedWarmEntries;

  const FeedPrefetchConfig({
    this.enabled = true,
    this.clock = DateTime.now,
    this.maxAutoPrefetchAttemptsPerPage = 2,
    this.maxSessionPrefetchBytes = 24 * 1024 * 1024,
    this.maxDecodedWarmEntries = 8,
  });
}

/// Direction of the user's most recent scroll gesture.
enum FeedScrollDirection {
  idle,
  forward,
  reverse,
}

/// Geometry and scroll-motion snapshot reported by [ComicList].
class FeedScrollSnapshot {
  final double pixels;
  final double maxScrollExtent;
  final double viewportDimension;
  final double delta;
  final bool isOverscrollForward;
  final int firstVisibleIndex;
  final int lastVisibleIndex;
  final int crossAxisCount;
  final int? coverCacheWidth;

  const FeedScrollSnapshot({
    required this.pixels,
    required this.maxScrollExtent,
    required this.viewportDimension,
    required this.delta,
    required this.isOverscrollForward,
    required this.firstVisibleIndex,
    required this.lastVisibleIndex,
    required this.crossAxisCount,
    required this.coverCacheWidth,
  });

  double get remainingExtent =>
      math.max(0.0, maxScrollExtent - pixels);

  FeedScrollDirection get direction {
    if (delta > 0.5 || isOverscrollForward) {
      return FeedScrollDirection.forward;
    }
    if (delta < -0.5) {
      return FeedScrollDirection.reverse;
    }
    return FeedScrollDirection.idle;
  }
}

/// Adaptive network speed & failure estimator built exclusively from real
/// page and cover requests (never emits synthetic probe / speed-test traffic).
class FeedNetworkEstimator {
  static const double _ewmaAlpha = 0.35;
  static const List<int> _pageBackoffMs = <int>[2000, 5000, 12000, 25000];
  static const List<int> _coverBackoffMs = <int>[1500, 4000, 10000];

  final DateTime Function() _clock;

  double _pageLatencyMs = 450.0;
  double _coverLatencyMs = 250.0;
  int _pageSamples = 0;
  int _coverSamples = 0;
  int _consecutivePageFailures = 0;
  int _consecutiveCoverFailures = 0;
  DateTime? _pageBackoffUntil;
  DateTime? _coverBackoffUntil;

  FeedNetworkEstimator({DateTime Function() clock = DateTime.now})
      : _clock = clock;

  double get ewmaPageLatencyMs => _pageLatencyMs;
  double get ewmaCoverLatencyMs => _coverLatencyMs;
  int get consecutivePageFailures => _consecutivePageFailures;
  int get consecutiveCoverFailures => _consecutiveCoverFailures;

  bool get isPageInBackoff {
    final until = _pageBackoffUntil;
    return until != null && _clock().isBefore(until);
  }

  bool get isCoverInBackoff {
    final until = _coverBackoffUntil;
    return until != null && _clock().isBefore(until);
  }

  bool get isFastNetwork =>
      _consecutivePageFailures == 0 &&
      _consecutiveCoverFailures == 0 &&
      _pageLatencyMs <= 380.0 &&
      _coverLatencyMs <= 220.0;

  bool get isWeakNetwork =>
      _consecutivePageFailures > 0 ||
      _consecutiveCoverFailures >= 2 ||
      _pageLatencyMs >= 1100.0 ||
      _coverLatencyMs >= 700.0;

  bool get hasRecentFailure =>
      _consecutivePageFailures > 0 || _consecutiveCoverFailures >= 2;

  int get coverPrefetchConcurrency => isWeakNetwork ? 1 : 2;

  int get forwardCoverLookahead {
    if (isWeakNetwork) {
      return 4;
    }
    if (isFastNetwork) {
      return 12;
    }
    return 8;
  }

  int get reverseCoverLookahead {
    if (isWeakNetwork) {
      return 2;
    }
    if (isFastNetwork) {
      return 6;
    }
    return 4;
  }

  int get crossPageCoverWarmCount => crossPageCoverWarmCountForColumns(4);

  int crossPageCoverWarmCountForColumns(int crossAxisCount) {
    final rowCount = crossAxisCount.clamp(2, 6);
    if (hasRecentFailure) {
      return 2;
    }
    if (isFastNetwork) {
      return math.max(rowCount, 8);
    }
    return rowCount;
  }

  void recordPageSuccess(Duration elapsed) {
    final sampleMs = elapsed.inMilliseconds.clamp(20, 15000).toDouble();
    _pageLatencyMs = _pageSamples == 0
        ? sampleMs
        : (_ewmaAlpha * sampleMs) + ((1.0 - _ewmaAlpha) * _pageLatencyMs);
    _pageSamples++;
    _consecutivePageFailures = 0;
    _pageBackoffUntil = null;
  }

  void recordPageFailure() {
    _consecutivePageFailures = math.min(_consecutivePageFailures + 1, 6);
    final idx =
        math.min(_consecutivePageFailures - 1, _pageBackoffMs.length - 1);
    _pageBackoffUntil =
        _clock().add(Duration(milliseconds: _pageBackoffMs[idx]));
  }

  void recordCoverMetric(ImageDownloadMetric metric) {
    if (!metric.fromNetwork) {
      return;
    }
    final sampleMs = metric.elapsed.inMilliseconds.clamp(10, 10000).toDouble();
    _coverLatencyMs = _coverSamples == 0
        ? sampleMs
        : (_ewmaAlpha * sampleMs) + ((1.0 - _ewmaAlpha) * _coverLatencyMs);
    _coverSamples++;
    if (_consecutiveCoverFailures > 0) {
      _consecutiveCoverFailures--;
    }
    if (_consecutiveCoverFailures == 0) {
      _coverBackoffUntil = null;
    }
  }

  void recordCoverFailure() {
    _consecutiveCoverFailures = math.min(_consecutiveCoverFailures + 1, 6);
    final idx =
        math.min(_consecutiveCoverFailures - 1, _coverBackoffMs.length - 1);
    _coverBackoffUntil =
        _clock().add(Duration(milliseconds: _coverBackoffMs[idx]));
  }

  /// Computes how many pixels before the bottom next-page prefetch should start
  /// so the page arrives before the user hits the bottom under the observed RTT
  /// and scroll speed, bounded strictly within `[1.15, 3.0]` viewport heights.
  ///
  /// When [loadedPages] >= 2 and [estimatedPageHeight] is known, caps the lead
  /// to ~55% of a single page height so scrolling just past row 1 of page 2 on
  /// short 4-column screens does not prematurely trigger page 3.
  double pagePrefetchLeadPx({
    required double viewportDimension,
    required double velocityPxPerSec,
    int loadedPages = 1,
    double? estimatedPageHeight,
  }) {
    final vp = viewportDimension > 0 ? viewportDimension : 600.0;
    final latencySec = _pageLatencyMs / 1000.0;
    final steadySpeed = math.max(velocityPxPerSec.abs(), vp * 0.85);
    final predictivePx = steadySpeed * (latencySec + 0.35);
    final minLead = _consecutivePageFailures > 0 ? vp * 1.0 : vp * 1.25;
    final maxLead = _consecutivePageFailures > 0 ? vp * 1.5 : vp * 3.0;
    final viewportLead = predictivePx.clamp(minLead, maxLead);
    if (loadedPages >= 2 &&
        estimatedPageHeight != null &&
        estimatedPageHeight > 0) {
      final singlePageCap = estimatedPageHeight * 0.55;
      return math.min(viewportLead, singlePageCap);
    }
    return viewportLead;
  }

  /// Distance from bottom at which a prefetched page commits into the stream
  /// seamlessly (or triggers foreground join if not prefetched yet).
  double seamlessCommitLeadPx(
    double viewportDimension, {
    int loadedPages = 1,
    double? estimatedPageHeight,
  }) {
    final vp = viewportDimension > 0 ? viewportDimension : 600.0;
    final baseLead = math.max(240.0, vp * 0.85);
    if (loadedPages >= 2 &&
        estimatedPageHeight != null &&
        estimatedPageHeight > 0) {
      return math.min(baseLead, estimatedPageHeight * 0.45);
    }
    return baseLead;
  }

  double foregroundJoinLeadPx(double viewportDimension) {
    final vp = viewportDimension > 0 ? viewportDimension : 600.0;
    return math.min(140.0, math.max(80.0, vp * 0.2));
  }

  void resetBackoffOnManualAction() {
    _consecutivePageFailures = 0;
    _pageBackoffUntil = null;
    _consecutiveCoverFailures = 0;
    _coverBackoffUntil = null;
  }
}

/// Coordinates direction-aware, budgeted, cancellable cover prefetching using
/// existing disk (`cache.dart`), memory path (`_resolvedImageMemoryCache`), and
/// resized decoded (`PaintingBinding.instance.imageCache`) caches.
class FeedCoverPrefetcher {
  final FeedNetworkEstimator estimator;
  final FeedPrefetchConfig config;

  bool _isActive = true;
  bool _disposed = false;
  int _generation = 0;
  int _sessionPrefetchedBytes = 0;
  final Map<String, ImageRequestCancelToken> _activeTokens =
      <String, ImageRequestCancelToken>{};
  final Set<String> _failedUrls = <String>{};
  final LinkedHashSet<String> _warmedDecodedUrls = LinkedHashSet<String>();
  DateTime? _lastScrollTime;
  double _lastVelocityPxPerSec = 0.0;

  FeedCoverPrefetcher({
    required this.estimator,
    this.config = const FeedPrefetchConfig(),
  });

  bool get isActive => _isActive && !_disposed;
  double get lastVelocityPxPerSec => _lastVelocityPxPerSec;
  int get activePrefetchCount => _activeTokens.length;
  int get sessionPrefetchedBytes => _sessionPrefetchedBytes;

  void setActive(bool active) {
    if (_disposed || _isActive == active) {
      return;
    }
    _isActive = active;
    if (!active) {
      cancelQueued(resetFailures: false);
    }
  }

  /// Updates instantaneous scroll velocity from consecutive scroll updates.
  double updateScrollVelocity(double deltaPixels) {
    final now = config.clock();
    final prev = _lastScrollTime;
    _lastScrollTime = now;
    if (prev == null || deltaPixels.abs() < 0.5) {
      return _lastVelocityPxPerSec;
    }
    final dtMs = now.difference(prev).inMilliseconds;
    if (dtMs <= 0 || dtMs > 600) {
      _lastVelocityPxPerSec = 0.0;
      return 0.0;
    }
    final instSpeed = (deltaPixels.abs() / dtMs) * 1000.0;
    _lastVelocityPxPerSec = _lastVelocityPxPerSec == 0.0
        ? instSpeed
        : (0.4 * instSpeed) + (0.6 * _lastVelocityPxPerSec);
    return _lastVelocityPxPerSec;
  }

  /// Cancels all queued cover prefetch tasks immediately.
  ///
  /// When [resetFailures] is true (e.g. page jump / refresh / filter change),
  /// per-generation failure suppression and byte counters are also cleared.
  void cancelQueued({bool resetFailures = false}) {
    _generation++;
    if (_activeTokens.isNotEmpty) {
      final tokens = _activeTokens.values.toList(growable: false);
      _activeTokens.clear();
      for (final token in tokens) {
        token.cancel();
      }
    }
    if (resetFailures) {
      _failedUrls.clear();
      _warmedDecodedUrls.clear();
      _sessionPrefetchedBytes = 0;
      _lastScrollTime = null;
      _lastVelocityPxPerSec = 0.0;
    }
  }

  /// Schedules cover prefetching for [desiredUrls] in closest-first order,
  /// pruning any previously queued prefetch URLs that fell out of window.
  void scheduleCovers(
    List<String> desiredUrls, {
    required int? cacheWidth,
  }) {
    if (!config.enabled || !isActive) {
      return;
    }
    if (estimator.isCoverInBackoff) {
      return;
    }

    // Build deduplicated desired set preserving closest-first order.
    final ordered = <String>[];
    final desiredSet = <String>{};
    for (final raw in desiredUrls) {
      final url = raw.trim();
      if (url.isEmpty ||
          isOfflineDownloadUrl(url) ||
          !_isHttpUrl(url) ||
          _failedUrls.contains(url)) {
        continue;
      }
      if (desiredSet.add(url)) {
        ordered.add(url);
      }
    }

    // Cancel any queued prefetch that is no longer within the active lookahead
    // window (e.g. user flung past or reversed scroll direction).
    if (_activeTokens.isNotEmpty) {
      final staleUrls = <String>[];
      for (final existingUrl in _activeTokens.keys) {
        if (!desiredSet.contains(existingUrl)) {
          staleUrls.add(existingUrl);
        }
      }
      for (final stale in staleUrls) {
        final token = _activeTokens.remove(stale);
        token?.cancel();
      }
    }

    if (ordered.isEmpty) {
      return;
    }

    final gen = _generation;
    final epoch = methods.imageCacheEpoch;
    final concurrency = estimator.coverPrefetchConcurrency;

    for (final url in ordered) {
      if (_activeTokens.containsKey(url)) {
        continue;
      }
      // Fast path: already in bounded in-memory resolved cache -> zero I/O.
      final memHit = lookupResolvedCoverImage(url);
      if (memHit != null) {
        _warmDecodedIfAllowed(url, memHit.localPath, cacheWidth: cacheWidth);
        continue;
      }
      if (_sessionPrefetchedBytes >= config.maxSessionPrefetchBytes) {
        break;
      }

      final token = ImageRequestCancelToken();
      _activeTokens[url] = token;

      unawaited(
        _runCoverPrefetch(
          url: url,
          token: token,
          generation: gen,
          expectedEpoch: epoch,
          maxPrefetchConcurrency: concurrency,
          cacheWidth: cacheWidth,
        ),
      );
    }
  }

  Future<void> _runCoverPrefetch({
    required String url,
    required ImageRequestCancelToken token,
    required int generation,
    required int expectedEpoch,
    required int maxPrefetchConcurrency,
    required int? cacheWidth,
  }) async {
    try {
      final result = await methods.cacheImage(
        url,
        ignoreFormat: true,
        priority: ImageLoadPriority.prefetch,
        cancelToken: token,
        maxPrefetchConcurrency: maxPrefetchConcurrency,
        onMetric: (metric) {
          if (_disposed || generation != _generation || token.isCancelled) {
            return;
          }
          if (metric.fromNetwork) {
            _sessionPrefetchedBytes += metric.bytes;
            estimator.recordCoverMetric(metric);
          }
        },
      );
      if (_disposed ||
          !_isActive ||
          generation != _generation ||
          token.isCancelled) {
        return;
      }
      rememberResolvedCoverImage(
        url,
        result,
        expectedEpoch: expectedEpoch,
      );
      _warmDecodedIfAllowed(url, result.localPath, cacheWidth: cacheWidth);
    } on ImageRequestCancelledException {
      // Expected on tab switch / scroll-past / jump / dispose.
    } catch (_) {
      if (_disposed || generation != _generation || token.isCancelled) {
        return;
      }
      _failedUrls.add(url);
      if (_failedUrls.length > 256) {
        _failedUrls.remove(_failedUrls.first);
      }
      estimator.recordCoverFailure();
    } finally {
      if (identical(_activeTokens[url], token)) {
        _activeTokens.remove(url);
      }
    }
  }

  void _warmDecodedIfAllowed(
    String url,
    String localPath, {
    required int? cacheWidth,
  }) {
    if (_warmedDecodedUrls.contains(url)) {
      return;
    }
    final warmed = warmDecodedCoverImage(localPath, cacheWidth: cacheWidth);
    if (!warmed) {
      return;
    }
    _warmedDecodedUrls.add(url);
    while (_warmedDecodedUrls.length > config.maxDecodedWarmEntries) {
      _warmedDecodedUrls.remove(_warmedDecodedUrls.first);
    }
  }

  static bool _isHttpUrl(String url) {
    final lower = url.toLowerCase();
    return lower.startsWith('http://') || lower.startsWith('https://');
  }

  void dispose() {
    _disposed = true;
    _isActive = false;
    cancelQueued(resetFailures: true);
  }
}
