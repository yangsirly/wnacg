import 'dart:async';
import 'dart:math' as math;

import 'package:wnacg/backend/cache.dart'
    show
        defaultMaxPrefetchDownloads,
        ImageDownloadMetric,
        ImageLoadPriority,
        ImageRequestCancelToken,
        ImageRequestCancelledException;
import 'package:wnacg/basic/entities.dart'
    show CacheImageResult, ComicPagesResult;
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/feed_network.dart';

enum ReaderPrefetchDirection { idle, forward, reverse }

/// Small reader-local limits; the shared cache still reserves visible permits.
class ReaderPrefetchConfig {
  final bool enabled;
  final int maxForwardPages;
  final int maxReversePages;
  final int maxPendingRequests;
  final int maxSessionPrefetchBytes;
  final int maxPrefetchConcurrency;
  final int approachEndPageCount;

  const ReaderPrefetchConfig({
    this.enabled = true,
    this.maxForwardPages = 3,
    this.maxReversePages = 2,
    this.maxPendingRequests = 2,
    this.maxSessionPrefetchBytes = 16 * 1024 * 1024,
    this.maxPrefetchConcurrency = 2,
    this.approachEndPageCount = 2,
  })  : assert(maxForwardPages > 0 && maxForwardPages <= 6),
        assert(maxReversePages > 0 && maxReversePages <= 2),
        assert(maxPendingRequests > 0 && maxPendingRequests <= 2),
        assert(maxSessionPrefetchBytes > 0),
        assert(maxPrefetchConcurrency > 0 && maxPrefetchConcurrency <= 2),
        assert(approachEndPageCount > 0 && approachEndPageCount <= 3);
}

/// Matches the existing methods.cacheImage API, including per-waiter cancel.
typedef ReaderImageCache = Future<CacheImageResult> Function(
  String url, {
  bool ignoreFormat,
  ImageLoadPriority priority,
  ImageRequestCancelToken? cancelToken,
  int? maxPrefetchConcurrency,
  void Function(ImageDownloadMetric metric)? onMetric,
});
typedef ReaderNextChapterPagesLoader = Future<ComicPagesResult> Function();

/// Pure, nearest-first plan. No scan of the chapter, decoding, or I/O.
List<int> readerPrefetchPlan({
  required int pageCount,
  required int currentIndex,
  required ReaderPrefetchDirection direction,
  double speedPxPerSecond = 0,
  ReaderPrefetchConfig config = const ReaderPrefetchConfig(),
}) {
  if (!config.enabled ||
      pageCount <= 0 ||
      currentIndex < 0 ||
      currentIndex >= pageCount ||
      direction == ReaderPrefetchDirection.idle) {
    return const <int>[];
  }
  final reverse = direction == ReaderPrefetchDirection.reverse;
  final adaptiveCount = speedPxPerSecond >= 1800
      ? 3
      : speedPxPerSecond >= 700
          ? 2
          : 1;
  final maxPages = reverse ? config.maxReversePages : config.maxForwardPages;
  final count = math.min<int>(adaptiveCount, maxPages);
  return <int>[
    for (var offset = 1; offset <= count; offset++)
      if (currentIndex + (reverse ? -offset : offset) >= 0 &&
          currentIndex + (reverse ? -offset : offset) < pageCount)
        currentIndex + (reverse ? -offset : offset),
  ];
}

/// One controller per reader/chapter, driven by page/motion and visibility events.
///
/// Canonical in-flight deduplication, URL validation and HTTP priority remain in
/// cache.dart. No UI/image decoding, history, AI, probes, or background timers.
class ReaderPrefetchController {
  final ReaderPrefetchConfig config;
  final FeedNetworkPolicy networkPolicy;
  final ReaderImageCache _cacheImage;
  final int Function() _cacheEpoch;
  final bool Function()? _allowPrefetch;
  final DateTime Function() _clock;
  final bool _listenToCache;
  final Map<String, ImageRequestCancelToken> _requests = {};
  // Bounded success/failure suppression; failures retry only in a new epoch.
  final Set<String> _settledUrls = {};
  // Avoid reparsing the nearby URLs on repeated page-change callbacks.
  final Map<String, String?> _validatedUrls = {};

  bool _active = true;
  bool _disposed = false;
  int _generation = 0;
  int? _epoch;
  int _sessionBytes = 0;
  int _visiblePending = 0;
  double _speed = 0;
  ReaderPrefetchDirection _direction = ReaderPrefetchDirection.idle;
  DateTime? _lastMotionAt;
  bool _nextAllowed = false;
  bool _observingNext = false;
  Future<ComicPagesResult>? _nextPages;
  String? _nextFirstUrl;

  ReaderPrefetchController({
    this.config = const ReaderPrefetchConfig(),
    FeedNetworkPolicy? networkPolicy,
    ReaderImageCache? cacheImage,
    int Function()? cacheEpoch,
    bool Function()? allowPrefetch,
    DateTime Function()? clock,
  })  : networkPolicy = networkPolicy ?? feedNetwork,
        _cacheImage = cacheImage ?? methods.cacheImage,
        _cacheEpoch = cacheEpoch ?? (() => methods.imageCacheEpoch),
        _allowPrefetch = allowPrefetch,
        _clock = clock ?? DateTime.now,
        _listenToCache = cacheEpoch == null {
    this.networkPolicy.addListener(_onPolicyChanged);
    if (_listenToCache) {
      methods.addImageCacheInvalidationListener(_onCacheInvalidated);
    }
  }

  bool get isActive => _active && !_disposed;
  ReaderPrefetchDirection get direction => _direction;
  double get speedPxPerSecond => _speed;
  int get pendingCount => _requests.length;
  int get sessionPrefetchedBytes => _sessionBytes;

  /// Reuse for next-chapter navigation before disposing this controller.
  /// May fail like methods.comicPages; the caller owns foreground retry/error UI.
  Future<ComicPagesResult>? get nextChapterPages => _nextPages;

  int get _capacity {
    final maximum = math.min<int>(
      config.maxPendingRequests,
      defaultMaxPrefetchDownloads,
    );
    return math.max<int>(0, maximum - _visiblePending);
  }
  bool get _permitted =>
      isActive && config.enabled && (_allowPrefetch?.call() ?? networkPolicy.eager);
  bool get _hasBudget => _sessionBytes < config.maxSessionPrefetchBytes;

  /// Positive delta means increasing page order, independent of physical RTL.
  /// Motion alone never initiates I/O; a flip immediately cancels old waiters.
  void updateMotion({required double deltaPixels, Duration? elapsed}) {
    if (!isActive || !deltaPixels.isFinite || deltaPixels.abs() < 0.5) return;
    final now = _clock();
    final previous = _lastMotionAt;
    _lastMotionAt = now;
    _setDirection(deltaPixels > 0
        ? ReaderPrefetchDirection.forward
        : ReaderPrefetchDirection.reverse);
    final duration = elapsed ?? (previous == null ? null : now.difference(previous));
    if (duration == null) return;
    final micros = duration.inMicroseconds;
    if (micros <= 0 || micros > 6000000) {
      _speed = 0;
      return;
    }
    final speed = deltaPixels.abs() * Duration.microsecondsPerSecond / micros;
    _speed = _speed == 0 ? speed : 0.4 * speed + 0.6 * _speed;
  }

  /// Call on meaningful page/range changes, never from build or every frame.
  /// Reuse a chapter-local URL list. Visible pressure reduces the two-slot cap.
  /// An explicit false [approachingEnd] suppresses optional next-chapter work;
  /// true still cannot bypass the actual last-N-pages check.
  void prefetchPages({
    required List<String> pageUrls,
    required int currentIndex,
    ReaderPrefetchDirection? direction,
    int pendingImageRequests = 0,
    bool approachingEnd = true,
    ReaderNextChapterPagesLoader? nextChapterLoader,
  }) {
    if (_disposed) return;
    _syncCacheEpoch();
    _visiblePending = math.max<int>(0, pendingImageRequests);
    _setDirection(direction ?? _direction);
    _nextAllowed = false;
    if (!_permitted || _capacity == 0 || !_hasBudget) {
      cancelQueued();
      return;
    }
    final indices = readerPrefetchPlan(
      pageCount: pageUrls.length,
      currentIndex: currentIndex,
      direction: _direction,
      speedPxPerSecond: _speed,
      config: config,
    );
    final validIndex = currentIndex >= 0 && currentIndex < pageUrls.length;
    final endWindow = math.min<int>(
      3,
      math.max<int>(1, config.approachEndPageCount),
    );
    _nextAllowed = validIndex &&
        _direction == ReaderPrefetchDirection.forward &&
        approachingEnd &&
        currentIndex >= pageUrls.length - endWindow &&
        nextChapterLoader != null;
    final desired = <String>{
      for (final index in indices)
        if (_validatedImageUrl(pageUrls[index]) case final String url) url,
      if (_nextAllowed && _nextFirstUrl != null) _nextFirstUrl!,
    };
    if (validIndex) desired.remove(pageUrls[currentIndex].trim());
    final retained = desired
        .where(_requests.containsKey)
        .take(_capacity)
        .toSet();
    for (final url in _requests.keys.toList(growable: false)) {
      if (!retained.contains(url)) _requests.remove(url)?.cancel();
    }
    for (final url in desired) {
      _schedule(url);
    }
    if (_nextAllowed && _requests.length < _capacity && !_observingNext) {
      _nextPages ??= Future<ComicPagesResult>.sync(nextChapterLoader!);
      _observingNext = true;
      unawaited(_warmNext(_nextPages!, _generation, _cacheEpoch()));
    }
  }

  void _setDirection(ReaderPrefetchDirection value) {
    if (value == _direction) return;
    cancelQueued();
    _direction = value;
  }

  void _schedule(String url) {
    if (!_permitted ||
        !_hasBudget ||
        _requests.length >= _capacity ||
        _requests.containsKey(url) ||
        _settledUrls.contains(url)) {
      return;
    }
    final token = ImageRequestCancelToken();
    _requests[url] = token;
    unawaited(_run(url, token, _generation, _cacheEpoch()));
  }

  bool _current(ImageRequestCancelToken token, int generation, int epoch) =>
      _permitted && !token.isCancelled && generation == _generation && epoch == _cacheEpoch();

  Future<void> _run(String url, ImageRequestCancelToken token, int generation, int epoch) async {
    try {
      await _cacheImage(
        url,
        ignoreFormat: false,
        priority: ImageLoadPriority.prefetch,
        cancelToken: token,
        maxPrefetchConcurrency: math.min<int>(
          2,
          math.max<int>(1, config.maxPrefetchConcurrency),
        ),
        onMetric: (metric) {
          if (_current(token, generation, epoch) && metric.fromNetwork) {
            _sessionBytes += math.max(0, metric.bytes);
          }
        },
      );
      if (_current(token, generation, epoch)) _settle(url);
    } on ImageRequestCancelledException {
      // Cancels this waiter, never a joined ordinary visible image request.
    } catch (_) {
      if (_current(token, generation, epoch)) _settle(url);
    } finally {
      if (identical(_requests[url], token)) _requests.remove(url);
    }
  }

  void _settle(String url) {
    _settledUrls.add(url);
    if (_settledUrls.length > 128) _settledUrls.remove(_settledUrls.first);
  }

  Future<void> _warmNext(Future<ComicPagesResult> future, int generation, int epoch) async {
    try {
      final result = await future;
      if (!_permitted || !_nextAllowed || generation != _generation || epoch != _cacheEpoch()) return;
      if (result.pages.isNotEmpty) {
        _nextFirstUrl = _validatedImageUrl(result.pages.first.url);
        if (_nextFirstUrl case final String url) _schedule(url);
      }
    } catch (_) {
      // Optional metadata failure is contained; foreground may reuse/retry it.
    } finally {
      _observingNext = false;
    }
  }

  String? _validatedImageUrl(String raw) {
    if (_validatedUrls.containsKey(raw)) return _validatedUrls[raw];
    final url = raw.trim();
    // Parsing/host policy belongs to cache.dart, not a second URL allowlist.
    final uri = Uri.tryParse(url);
    final validated = uri != null &&
            (uri.scheme == 'https' || uri.scheme == 'http') &&
            uri.host.isNotEmpty &&
            uri.userInfo.isEmpty
        ? url
        : null;
    if (_validatedUrls.length >= 128) _validatedUrls.remove(_validatedUrls.keys.first);
    _validatedUrls[raw] = validated;
    return validated;
  }

  void _onPolicyChanged() {
    if (!_permitted) cancelQueued();
  }

  void _syncCacheEpoch() {
    final epoch = _cacheEpoch();
    if (_epoch != null && _epoch != epoch) _onCacheInvalidated();
    _epoch = epoch;
  }

  void _onCacheInvalidated() {
    cancelQueued();
    _settledUrls.clear();
    _epoch = _cacheEpoch();
    // The session byte budget does not reset when the user clears the cache.
  }

  void cancelQueued() {
    if (_disposed) return;
    _generation++;
    _nextAllowed = false;
    final tokens = _requests.values.toList(growable: false);
    _requests.clear();
    for (final token in tokens) {
      token.cancel();
    }
  }

  void setActive(bool active) {
    if (_disposed || _active == active) return;
    _active = active;
    if (!active) {
      cancelQueued();
      _lastMotionAt = null;
      _speed = 0;
    }
  }

  void dispose() {
    if (_disposed) return;
    cancelQueued();
    _disposed = true;
    networkPolicy.removeListener(_onPolicyChanged);
    if (_listenToCache) {
      methods.removeImageCacheInvalidationListener(_onCacheInvalidated);
    }
    _settledUrls.clear();
    _validatedUrls.clear();
    _nextPages = null;
  }
}
