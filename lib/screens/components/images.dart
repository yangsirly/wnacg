import 'dart:async' show Completer, Timer, unawaited;
import 'dart:collection';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import '../../backend/cache.dart'
    show
        ImageDownloadMetric,
        ImageLoadPriority,
        ImageRequestCancelToken,
        ImageRequestCancelledException,
        evictUnusableCachedImage;
import '../../backend/storage.dart';
import '../../basic/commons.dart';
import '../../basic/entities.dart';
import '../../basic/methods.dart';
import '../../configs/host.dart' as host_config;
import '../../configs/reader_background.dart' show ReaderCanvasScope;
import '../../configs/reader_color_filter.dart'
    show
        readerColorFilterListenable,
        resolveReaderPageColorFilter,
        resolveReaderPageCustomColorFilter;
import '../file_photo_view_screen.dart';
import 'ai_reader.dart';
import 'feed_prefetch_controller.dart' show FeedVisibilityScope;
import 'reader_trim_detector.dart'
    show ReaderTrimEdges, detectReaderTrimFromRgba;

export 'reader_trim_detector.dart'
    show ReaderTrimEdges, detectPairedWhiteMargins, detectReaderTrimMargins;

const coverWidth = 300;
const coverHeight = 400;

const String offlineDownloadUrlPrefix = 'wnacg-download://';

/// Maximum single-axis dimension when decoding pages inside Gallery / Two-Page
/// readers. Normal pages up to 4096px (and <= 16MP) decode at 100% native
/// resolution; only oversized strips/scans are proportionally capped to stay
/// within Android GPU `GL_MAX_TEXTURE_SIZE` and prevent single-page OOMs.
const int maxGalleryDecodeDimension = 4096;
const int maxGalleryDecodePixels = 16 * 1024 * 1024;

/// Pixel-area budget for a single Webtoon page decode. Unlike the Gallery
/// guard, this deliberately does not cap the long axis: long strips remain
/// continuous and readable while only exceptionally large pixel areas shrink.
const int maxWebtoonDecodePixels = 16 * 1024 * 1024;

@visibleForTesting
int? webtoonDecodeCacheWidth(int intrinsicWidth, int intrinsicHeight) {
  if (intrinsicWidth <= 0 ||
      intrinsicHeight <= 0 ||
      intrinsicWidth * intrinsicHeight <= maxWebtoonDecodePixels) {
    return null;
  }
  final scale = math.sqrt(
    maxWebtoonDecodePixels / (intrinsicWidth * intrinsicHeight),
  );
  var targetWidth = math.max(1, (intrinsicWidth * scale).floor());
  while (targetWidth > 1 &&
      targetWidth * (intrinsicHeight * targetWidth / intrinsicWidth).ceil() >
          maxWebtoonDecodePixels) {
    targetWidth--;
  }
  return targetWidth;
}

class _ResolvedImageMemoryEntry {
  final String url;
  final CacheImageResult result;

  const _ResolvedImageMemoryEntry({required this.url, required this.result});
}

const int _maxResolvedImageMemoryEntries = 256;
const int _maxReaderTrimCacheEntries = 128;
const int _maxReaderTrimPendingJobs = 16;
final LinkedHashMap<String, ReaderTrimEdges?> _readerTrimCache =
    LinkedHashMap<String, ReaderTrimEdges?>();
int _readerTrimJobs = 0;
int _readerTrimCacheEpoch = 0;
final Queue<Completer<void>> _readerTrimWaiters = Queue<Completer<void>>();

Future<T?> _withReaderTrimSlot<T>(Future<T?> Function() task) async {
  var ownsSlot = false;
  if (_readerTrimJobs >= 2) {
    if (_readerTrimWaiters.length >= _maxReaderTrimPendingJobs) return null;
    final waiter = Completer<void>();
    _readerTrimWaiters.addLast(waiter);
    await waiter.future;
    ownsSlot = true;
  } else {
    _readerTrimJobs++;
    ownsSlot = true;
  }
  try {
    return await task();
  } finally {
    if (ownsSlot && _readerTrimWaiters.isNotEmpty) {
      _readerTrimWaiters.removeFirst().complete();
    } else if (ownsSlot) {
      _readerTrimJobs--;
    }
  }
}

ReaderTrimEdges? Function(Map<String, Object>)? _debugReaderTrimRgbaScanner;

@visibleForTesting
set debugReaderTrimRgbaScanner(
  ReaderTrimEdges? Function(Map<String, Object>)? scanner,
) {
  _debugReaderTrimRgbaScanner = scanner;
}

@visibleForTesting
Future<ReaderTrimEdges?> debugDetectReaderTrimForPath(String path) =>
    _detectReaderTrim(path);

Future<ReaderTrimEdges?> _detectReaderTrim(String path) async {
  if (_readerTrimCache.containsKey(path)) {
    final cached = _readerTrimCache.remove(path);
    _readerTrimCache[path] = cached;
    return cached;
  }
  final cacheEpoch = _readerTrimCacheEpoch;
  final detected = await _withReaderTrimSlot<ReaderTrimEdges>(() async {
    ui.Codec? codec;
    ui.Image? image;
    try {
      final buffer = await ui.ImmutableBuffer.fromFilePath(path);
      codec = await ui.instantiateImageCodecWithSize(
        buffer,
        getTargetSize: (width, height) => ui.TargetImageSize(
          width: math.min(width, 64),
          height: math.min(height, 128),
        ),
      );
      final frame = await codec.getNextFrame();
      image = frame.image;
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (data == null || image.width <= 0 || image.height <= 0) return null;
      final rgba = data.buffer.asUint8List(
        data.offsetInBytes,
        data.lengthInBytes,
      );
      final scanner = _debugReaderTrimRgbaScanner ?? detectReaderTrimFromRgba;
      return scanner(<String, Object>{
        'rgba': rgba,
        'width': image.width,
        'height': image.height,
      });
    } catch (_) {
      return null;
    } finally {
      image?.dispose();
      codec?.dispose();
    }
  });
  if (cacheEpoch != _readerTrimCacheEpoch) return null;
  if (detected == null &&
      !_readerTrimCache.containsKey(path) &&
      _readerTrimWaiters.length >= _maxReaderTrimPendingJobs) {
    return null;
  }
  _readerTrimCache.remove(path);
  _readerTrimCache[path] = detected;
  while (_readerTrimCache.length > _maxReaderTrimCacheEntries) {
    _readerTrimCache.remove(_readerTrimCache.keys.first);
  }
  return detected;
}

/// Non-destructively detects four-edge scanner borders for a cached or offline
/// page URL using the bounded LRU cache directly on the root isolate.
Future<ReaderTrimEdges?> detectReaderTrimForUrl(String url) async {
  try {
    final cached = _lookupResolvedImage(url, ignoreFormat: true);
    String? localPath;
    if (cached != null &&
        await _isResolvedImageValidOnDiskAsync(cached.localPath)) {
      localPath = cached.localPath;
    } else {
      final epoch = methods.imageCacheEpoch;
      final resolved = await methods.cacheImage(url, decodeDimensions: false);
      _rememberResolvedImage(url, resolved, expectedEpoch: epoch);
      localPath = resolved.localPath;
    }
    if (localPath.isEmpty) return null;
    return await _detectReaderTrim(localPath);
  } catch (_) {
    return null;
  }
}

final LinkedHashMap<String, _ResolvedImageMemoryEntry>
_resolvedImageMemoryCache = LinkedHashMap<String, _ResolvedImageMemoryEntry>();
bool _imageCacheInvalidationRegistered = false;
int _resolvedImageMemoryCacheEpoch = -1;

void _ensureImageCacheInvalidationRegistered() {
  if (!_imageCacheInvalidationRegistered) {
    _imageCacheInvalidationRegistered = true;
    methods.addImageCacheInvalidationListener(clearResolvedImageMemoryCache);
  }
  final currentEpoch = methods.imageCacheEpoch;
  if (_resolvedImageMemoryCacheEpoch != currentEpoch) {
    _resolvedImageMemoryCacheEpoch = currentEpoch;
    _clearResolvedImageMemoryEntries();
  }
}

void _suppressPendingImageProviderError(ImageProvider<Object> provider) {
  try {
    final imageCache = PaintingBinding.instance.imageCache;
    if (!imageCache.statusForKey(provider).pending) {
      return;
    }
    final stream = provider.resolve(ImageConfiguration.empty);
    late ImageStreamListener listener;
    listener = ImageStreamListener(
      (ImageInfo info, bool _) {
        info.dispose();
        stream.removeListener(listener);
      },
      onError: (Object _, StackTrace? _) {
        stream.removeListener(listener);
      },
    );
    stream.addListener(listener);
  } catch (_) {
    // Ignore when called outside an initialized Flutter binding.
  }
}

void _evictDecodedImageCache(String localPath, {String? url, int? cacheWidth}) {
  try {
    final imageCache = PaintingBinding.instance.imageCache;
    final fileProvider = FileImage(File(localPath));
    _suppressPendingImageProviderError(fileProvider);
    imageCache.evict(fileProvider);
    if (cacheWidth != null) {
      final resizedProvider = ResizeImage.resizeIfNeeded(
        cacheWidth,
        null,
        fileProvider,
      );
      unawaited(resizedProvider.evict());
    }
    if (url != null) {
      final comicProvider = ComicImageProvider(url: url);
      _suppressPendingImageProviderError(comicProvider);
      imageCache.evict(comicProvider);
    }
  } catch (_) {
    // Ignore when called outside an initialized Flutter binding.
  }
}

Future<void> _evictDecodedImageCacheAsync(
  String localPath, {
  String? url,
  int? cacheWidth,
}) async {
  try {
    final fileProvider = FileImage(File(localPath));
    _suppressPendingImageProviderError(fileProvider);
    await fileProvider.evict();
    if (cacheWidth != null) {
      await ResizeImage.resizeIfNeeded(cacheWidth, null, fileProvider).evict();
    }
    if (url != null) {
      final comicProvider = ComicImageProvider(url: url);
      _suppressPendingImageProviderError(comicProvider);
      await comicProvider.evict();
    }
  } catch (_) {
    // Ignore when called outside an initialized Flutter binding.
  }
}

const int _corruptVerifyMaxDecodeWidth = 256;

int _boundedVerifyDecodeWidth(int? decodeWidth) {
  if (decodeWidth != null && decodeWidth > 0) {
    return math.min(decodeWidth, _corruptVerifyMaxDecodeWidth);
  }
  return _corruptVerifyMaxDecodeWidth;
}

String? _currentHostOrNull() {
  try {
    return host_config.host;
  } catch (_) {
    return null;
  }
}

String? _diskEvictionKey(String url, {String? hostOverride}) {
  final trimmed = url.trim();
  if (trimmed.isEmpty || isOfflineDownloadUrl(trimmed)) {
    return null;
  }
  final activeHost = hostOverride ?? _currentHostOrNull();
  var normalized = trimmed;
  if (trimmed.startsWith('//')) {
    normalized = 'https:$trimmed';
  } else if (!trimmed.toLowerCase().startsWith('http://') &&
      !trimmed.toLowerCase().startsWith('https://')) {
    final base = activeHost != null ? Uri.tryParse(activeHost) : null;
    final parsed = Uri.tryParse(trimmed);
    if (base != null && parsed != null) {
      normalized = base.resolveUri(parsed).toString();
    } else if (activeHost != null) {
      normalized = '$activeHost|$trimmed';
    }
  }
  try {
    return '${dataDir.path}|$normalized';
  } catch (_) {
    return activeHost != null ? '$activeHost|$normalized' : normalized;
  }
}

final Map<String, Future<bool>> _pendingDiskEvictions =
    <String, Future<bool>>{};

/// Invalidates any in-memory resolved image path entries pointing to
/// [localPath] and evicts Flutter's decoded [ImageCache] entries.
Future<void> invalidateResolvedImagePath(
  String localPath, {
  String? url,
  int? cacheWidth,
}) async {
  final normalized = localPath.trim();
  if (normalized.isEmpty) {
    return;
  }
  if (_resolvedImageMemoryCache.isNotEmpty) {
    final keysToRemove = <String>[];
    for (final entry in _resolvedImageMemoryCache.entries) {
      if (entry.value.result.localPath == normalized) {
        keysToRemove.add(entry.key);
      }
    }
    for (final key in keysToRemove) {
      _resolvedImageMemoryCache.remove(key);
    }
  }
  await _evictDecodedImageCacheAsync(
    normalized,
    url: url,
    cacheWidth: cacheWidth,
  );
}

/// Serializes safe disk eviction for a confirmed unreadable online cache entry
/// across [ComicImage], [ComicImageProvider], and detail previews.
Future<bool> evictCorruptedCachedImage({
  required String url,
  String? host,
  String? expectedLocalPath,
  int? decodeWidth,
}) {
  final trimmed = url.trim();
  if (trimmed.isEmpty || isOfflineDownloadUrl(trimmed)) {
    return SynchronousFuture<bool>(false);
  }
  final currentHost = host ?? _currentHostOrNull();
  if (currentHost == null || currentHost.isEmpty) {
    return SynchronousFuture<bool>(false);
  }
  final evictionKey =
      _diskEvictionKey(trimmed, hostOverride: currentHost) ??
      '$currentHost|$trimmed';
  final previous = _pendingDiskEvictions[evictionKey];
  final verifyWidth = _boundedVerifyDecodeWidth(decodeWidth);
  Future<bool> run() async {
    if (previous != null) {
      try {
        await previous;
      } catch (_) {}
    }
    try {
      return await evictUnusableCachedImage(
        host: currentHost,
        url: trimmed,
        expectedLocalPath: expectedLocalPath,
        decodeWidth: verifyWidth,
      );
    } catch (_) {
      return false;
    }
  }

  final tracked = run();
  _pendingDiskEvictions[evictionKey] = tracked;
  unawaited(
    tracked.whenComplete(() {
      if (identical(_pendingDiskEvictions[evictionKey], tracked)) {
        _pendingDiskEvictions.remove(evictionKey);
      }
    }),
  );
  return tracked;
}

Future<bool>? _pendingDiskEvictionFor(String url) {
  final evictionKey = _diskEvictionKey(url);
  if (evictionKey == null) {
    return null;
  }
  return _pendingDiskEvictions[evictionKey];
}

Future<void> _awaitPendingDiskEviction(String url) async {
  final pending = _pendingDiskEvictionFor(url);
  if (pending != null) {
    try {
      await pending;
    } catch (_) {}
  }
}

void _clearResolvedImageMemoryEntries() {
  if (_resolvedImageMemoryCache.isEmpty) {
    return;
  }
  final entries = _resolvedImageMemoryCache.values.toList(growable: false);
  _resolvedImageMemoryCache.clear();
  for (final entry in entries) {
    _evictDecodedImageCache(entry.result.localPath, url: entry.url);
  }
}

Future<bool> _isResolvedImageValidOnDiskAsync(String localPath) async {
  try {
    if (!await File(localPath).exists()) {
      return false;
    }
    final dot = localPath.lastIndexOf('.');
    if (dot > 0) {
      final metaPath = '${localPath.substring(0, dot)}.meta.json';
      if (!await File(metaPath).exists()) {
        return false;
      }
    }
    return true;
  } catch (_) {
    return false;
  }
}

bool _isMemoryCacheableUrl(String url) {
  final lower = url.trimLeft().toLowerCase();
  return lower.startsWith('http://') || lower.startsWith('https://');
}

String? _resolvedImageCacheKey(String url) {
  if (!_isMemoryCacheableUrl(url)) {
    return null;
  }
  try {
    return '${dataDir.path}|$url';
  } catch (_) {
    return null;
  }
}

CacheImageResult? _lookupResolvedImage(
  String url, {
  required bool ignoreFormat,
}) {
  _ensureImageCacheInvalidationRegistered();
  final key = _resolvedImageCacheKey(url);
  if (key == null) {
    return null;
  }
  final entry = _resolvedImageMemoryCache.remove(key);
  if (entry == null) {
    return null;
  }
  if (!ignoreFormat && (entry.result.width <= 0 || entry.result.height <= 0)) {
    _resolvedImageMemoryCache[key] = entry;
    return null;
  }
  _resolvedImageMemoryCache[key] = entry;
  return entry.result;
}

void _rememberResolvedImage(
  String url,
  CacheImageResult result, {
  int? expectedEpoch,
}) {
  _ensureImageCacheInvalidationRegistered();
  if (expectedEpoch != null && expectedEpoch != methods.imageCacheEpoch) {
    return;
  }
  final key = _resolvedImageCacheKey(url);
  if (key == null) {
    return;
  }
  final existing = _resolvedImageMemoryCache.remove(key);
  final effectiveResult =
      existing != null &&
          existing.result.localPath == result.localPath &&
          existing.result.width > 0 &&
          existing.result.height > 0 &&
          (result.width <= 0 || result.height <= 0)
      ? existing.result
      : result;
  _resolvedImageMemoryCache[key] = _ResolvedImageMemoryEntry(
    url: url,
    result: effectiveResult,
  );
  while (_resolvedImageMemoryCache.length > _maxResolvedImageMemoryEntries) {
    _resolvedImageMemoryCache.remove(_resolvedImageMemoryCache.keys.first);
  }
}

void _evictResolvedImage(String url, {int? cacheWidth}) {
  final key = _resolvedImageCacheKey(url);
  if (key != null) {
    final removed = _resolvedImageMemoryCache.remove(key);
    if (removed != null) {
      _evictDecodedImageCache(
        removed.result.localPath,
        url: removed.url,
        cacheWidth: cacheWidth,
      );
    }
  }
}

void _evictResolvedImageIfPathMatches(
  String url,
  String localPath, {
  int? cacheWidth,
}) {
  final key = _resolvedImageCacheKey(url);
  if (key != null) {
    final existing = _resolvedImageMemoryCache[key];
    if (existing != null && existing.result.localPath == localPath) {
      _resolvedImageMemoryCache.remove(key);
    }
  }
  _evictDecodedImageCache(localPath, url: url, cacheWidth: cacheWidth);
}

/// Clears the bounded in-memory resolved image path cache.
void clearResolvedImageMemoryCache() {
  _resolvedImageMemoryCacheEpoch = methods.imageCacheEpoch;
  _clearResolvedImageMemoryEntries();
  _readerTrimCacheEpoch++;
  _readerTrimCache.clear();
}

/// Looks up a previously resolved cover image in the bounded in-memory cache.
CacheImageResult? lookupResolvedCoverImage(String url) {
  return _lookupResolvedImage(url, ignoreFormat: true);
}

/// Stores a resolved cover image path in the bounded in-memory cache if
/// [expectedEpoch] still matches the current image cache epoch.
void rememberResolvedCoverImage(
  String url,
  CacheImageResult result, {
  required int expectedEpoch,
}) {
  _rememberResolvedImage(url, result, expectedEpoch: expectedEpoch);
}

/// Computes the display-sized decode cache width used by resized cover tiles.
int? computeCoverDisplayCacheWidth(
  BuildContext context, {
  required double? width,
  required double? height,
}) {
  return _displayDecodeCacheWidth(context, width: width, height: height);
}

/// Warms Flutter's decoded [ImageCache] for a prefetched cover file if the
/// cache has comfortable memory headroom and the entry is not already cached.
///
/// Returns `true` when a decode warm was kicked off or already resident,
/// `false` if skipped due to memory pressure or unavailable binding.
bool warmDecodedCoverImage(String localPath, {required int? cacheWidth}) {
  try {
    final imageCache = PaintingBinding.instance.imageCache;
    if (imageCache.maximumSize <= 0 || imageCache.maximumSizeBytes <= 0) {
      return false;
    }
    if (imageCache.currentSizeBytes >= (imageCache.maximumSizeBytes * 0.75) ||
        imageCache.currentSize >= (imageCache.maximumSize * 0.85)) {
      return false;
    }
    final ImageProvider<Object> baseProvider = FileImage(File(localPath));
    final ImageProvider<Object> provider = cacheWidth != null
        ? ResizeImage.resizeIfNeeded(cacheWidth, null, baseProvider)
        : baseProvider;
    final status = imageCache.statusForKey(provider);
    if (status.keepAlive || status.live || status.pending) {
      return true;
    }
    final stream = provider.resolve(ImageConfiguration.empty);
    late ImageStreamListener listener;
    listener = ImageStreamListener(
      (ImageInfo info, bool _) {
        info.dispose();
        stream.removeListener(listener);
      },
      onError: (Object _, StackTrace? _) {
        stream.removeListener(listener);
      },
    );
    stream.addListener(listener);
    return true;
  } catch (_) {
    return false;
  }
}

@visibleForTesting
bool debugHasResolvedImageInMemoryCache(String url) {
  _ensureImageCacheInvalidationRegistered();
  final key = _resolvedImageCacheKey(url);
  if (key == null) {
    return false;
  }
  return _resolvedImageMemoryCache.containsKey(key);
}

/// Computes the decode target size for Gallery / Two-Page reader images.
///
/// Images within [maxGalleryDecodeDimension] and [maxGalleryDecodePixels]
/// decode at full native resolution with zero quality loss.
ui.TargetImageSize targetGalleryDecodeSize(
  int intrinsicWidth,
  int intrinsicHeight,
) {
  if (intrinsicWidth <= 0 || intrinsicHeight <= 0) {
    return const ui.TargetImageSize();
  }
  final maxSide = math.max(intrinsicWidth, intrinsicHeight);
  final pixels = intrinsicWidth * intrinsicHeight;
  if (maxSide <= maxGalleryDecodeDimension &&
      pixels <= maxGalleryDecodePixels) {
    return const ui.TargetImageSize();
  }
  final dimScale = maxSide > maxGalleryDecodeDimension
      ? maxGalleryDecodeDimension / maxSide
      : 1.0;
  final pixelScale = pixels > maxGalleryDecodePixels
      ? math.sqrt(maxGalleryDecodePixels / pixels)
      : 1.0;
  final scale = math.min(dimScale, pixelScale);
  final targetWidth = math.max(1, (intrinsicWidth * scale).round());
  final targetHeight = math.max(1, (intrinsicHeight * scale).round());
  return ui.TargetImageSize(width: targetWidth, height: targetHeight);
}

int? _displayDecodeCacheWidth(
  BuildContext context, {
  required double? width,
  required double? height,
}) {
  if (width == null ||
      height == null ||
      !width.isFinite ||
      !height.isFinite ||
      width <= 0 ||
      height <= 0) {
    return null;
  }
  final dpr = MediaQuery.devicePixelRatioOf(context);
  final target = (math.max(width, height) * dpr * 1.25).round();
  return target.clamp(64, 1536);
}

bool isOfflineDownloadUrl(String url) {
  return url.trimLeft().toLowerCase().startsWith(offlineDownloadUrlPrefix);
}

/// Bounded, backed-off, deduplicated retry policy for transient reader image
/// load failures. Never retries cancelled, offline, or non-retryable policy
/// errors, and leaves manual retry immediately available.
class ImageAutoRetryPolicy {
  static const List<Duration> defaultBackoffDelays = <Duration>[
    Duration(milliseconds: 1000),
    Duration(milliseconds: 2500),
    Duration(milliseconds: 6000),
  ];

  final List<Duration> backoffDelays;

  const ImageAutoRetryPolicy({this.backoffDelays = defaultBackoffDelays});

  int get maxRetries => backoffDelays.length;

  Duration? delayForAttempt(int attemptIndex) {
    if (attemptIndex < 0 || attemptIndex >= backoffDelays.length) {
      return null;
    }
    return backoffDelays[attemptIndex];
  }
}

bool isRetryableImageError(Object? error, {String? url}) {
  if (url != null && isOfflineDownloadUrl(url)) {
    return false;
  }
  if (error == null) {
    return true;
  }
  if (error is ImageRequestCancelledException) {
    return false;
  }
  if (error is FormatException ||
      error is UnsupportedError ||
      error is ArgumentError) {
    return false;
  }
  final lower = error.toString().toLowerCase();
  if (lower.contains('not allowed') ||
      lower.contains('blocked') ||
      lower.contains('invalid image') ||
      lower.contains('missing or ambiguous location') ||
      lower.contains('too many redirects')) {
    return false;
  }
  final statusMatch = RegExp(
    r'unexpected http status (\d{3})',
  ).firstMatch(lower);
  if (statusMatch != null) {
    final code = int.tryParse(statusMatch.group(1) ?? '');
    if (code != null &&
        code >= 400 &&
        code < 500 &&
        code != 408 &&
        code != 429) {
      return false;
    }
  }
  return true;
}

class ImageAutoRetryScheduler {
  final ImageAutoRetryPolicy policy;
  Timer? _timer;
  int _attemptsUsed = 0;
  Object? _scheduledAttemptKey;

  ImageAutoRetryScheduler({this.policy = const ImageAutoRetryPolicy()});

  int get attemptsUsed => _attemptsUsed;
  int get maxRetries => policy.maxRetries;
  bool get hasPendingRetry => _timer != null;
  bool get isExhausted => _attemptsUsed >= policy.maxRetries;

  /// Schedules a single backed-off retry for [attemptKey] if eligible.
  /// Returns `true` when a new retry timer was scheduled.
  bool scheduleRetry({
    required Object attemptKey,
    required VoidCallback onRetry,
    Object? error,
    String? url,
  }) {
    if (!isRetryableImageError(error, url: url)) {
      return false;
    }
    if (_timer != null) {
      return false;
    }
    if (_scheduledAttemptKey == attemptKey) {
      return false;
    }
    final delay = policy.delayForAttempt(_attemptsUsed);
    if (delay == null) {
      return false;
    }
    _scheduledAttemptKey = attemptKey;
    _timer = Timer(delay, () {
      _timer = null;
      _attemptsUsed++;
      onRetry();
    });
    return true;
  }

  /// Cancels any pending retry timer without resetting attempts used.
  void cancelPending() {
    _timer?.cancel();
    _timer = null;
  }

  /// Cancels any pending retry timer and resets attempt history (for URL
  /// changes, manual retry, or successful frame render).
  void reset() {
    _timer?.cancel();
    _timer = null;
    _attemptsUsed = 0;
    _scheduledAttemptKey = null;
  }

  void dispose() {
    reset();
  }
}

bool shouldUseAiPageImageProvider(AiReaderState? aiState, String url) {
  if (aiState == null || !aiState.enabled || isOfflineDownloadUrl(url)) {
    return false;
  }
  final colorUrl = aiState.colorUrlFor(url);
  if (colorUrl != null && colorUrl.trim().isNotEmpty) {
    return true;
  }
  final boxes = aiState.translationBoxesFor(url);
  return boxes != null && boxes.isNotEmpty;
}

ImageProvider<Object> comicPageImageProvider(
  BuildContext context, {
  required String url,
  double scale = 1.0,
  bool upscale = false,
}) {
  if (!isOfflineDownloadUrl(url)) {
    final aiState = AiReaderScope.of(context);
    if (shouldUseAiPageImageProvider(aiState, url)) {
      return AiPageImageProvider(url: url, state: aiState!, scale: scale);
    }
  }
  return ComicImageProvider(url: url, scale: scale, upscale: upscale);
}

class _EvictingImageStreamCompleter extends MultiFrameImageStreamCompleter {
  final Future<void> Function() _onError;
  bool _handledError = false;

  _EvictingImageStreamCompleter({
    required super.codec,
    required super.scale,
    required Future<void> Function() onError,
  }) : _onError = onError;

  @override
  void reportError({
    DiagnosticsNode? context,
    required Object exception,
    StackTrace? stack,
    InformationCollector? informationCollector,
    bool silent = false,
  }) {
    if (!_handledError) {
      _handledError = true;
      unawaited(_onError());
    }
    super.reportError(
      context: context,
      exception: exception,
      stack: stack,
      informationCollector: informationCollector,
      silent: silent,
    );
  }
}

int _debugComicImageProviderResolveCount = 0;

@visibleForTesting
int get debugComicImageProviderResolveCount =>
    _debugComicImageProviderResolveCount;

@visibleForTesting
void resetComicImageProviderResolveCount() {
  _debugComicImageProviderResolveCount = 0;
}

class ComicImageProvider extends ImageProvider<ComicImageProvider> {
  final String url;
  final double scale;
  final bool upscale;

  ComicImageProvider({
    required this.url,
    this.scale = 1.0,
    this.upscale = false,
  });

  @override
  ImageStreamCompleter loadImage(
    ComicImageProvider key,
    ImageDecoderCallback decode,
  ) {
    String? resolvedLocalPath;
    var handledDiskEviction = false;
    return _EvictingImageStreamCompleter(
      codec: _loadAsync(
        key,
        decode,
        onResolvedPath: (String path) => resolvedLocalPath = path,
        onDiskEvictionHandled: () => handledDiskEviction = true,
      ),
      scale: key.scale,
      onError: () async {
        if (handledDiskEviction) {
          return;
        }
        handledDiskEviction = true;
        _evictResolvedImage(url);
        try {
          PaintingBinding.instance.imageCache.evict(key);
        } catch (_) {
          // Ignore when called outside an initialized Flutter binding.
        }
        await evictCorruptedCachedImage(
          url: url,
          expectedLocalPath: resolvedLocalPath,
        );
      },
    );
  }

  @override
  Future<ComicImageProvider> obtainKey(ImageConfiguration configuration) {
    _debugComicImageProviderResolveCount += 1;
    return SynchronousFuture<ComicImageProvider>(this);
  }

  Future<ui.Codec> _loadAsync(
    ComicImageProvider key,
    ImageDecoderCallback decode, {
    required void Function(String path) onResolvedPath,
    required VoidCallback onDiskEvictionHandled,
  }) async {
    assert(key == this);
    String? lc;
    try {
      if (_pendingDiskEvictionFor(url) != null) {
        await _awaitPendingDiskEviction(url);
      }
      final epoch = methods.imageCacheEpoch;
      final cached = _lookupResolvedImage(url, ignoreFormat: true);
      if (cached != null) {
        if (await _isResolvedImageValidOnDiskAsync(cached.localPath)) {
          lc = cached.localPath;
        } else {
          _evictResolvedImageIfPathMatches(url, cached.localPath);
        }
      }
      if (lc == null) {
        final resolved = await methods.cacheImage(url, decodeDimensions: false);
        _rememberResolvedImage(url, resolved, expectedEpoch: epoch);
        lc = resolved.localPath;
      }
      onResolvedPath(lc);
      final file = File(lc);
      final lengthInBytes = await file.length();
      if (lengthInBytes == 0) {
        throw StateError('$url is empty and cannot be loaded as an image.');
      }
      final buffer = await ui.ImmutableBuffer.fromFilePath(lc);
      return await decode(buffer, getTargetSize: targetGalleryDecodeSize);
    } catch (_) {
      _evictResolvedImage(url);
      try {
        PaintingBinding.instance.imageCache.evict(key);
      } catch (_) {
        // Ignore when called outside an initialized Flutter binding.
      }
      onDiskEvictionHandled();
      await evictCorruptedCachedImage(url: url, expectedLocalPath: lc);
      rethrow;
    }
  }

  @override
  bool operator ==(Object other) {
    if (other.runtimeType != runtimeType) return false;
    final ComicImageProvider typedOther = other as ComicImageProvider;
    return url == typedOther.url && scale == typedOther.scale;
  }

  @override
  int get hashCode => Object.hash(url, scale);

  @override
  String toString() =>
      '$runtimeType('
      ' comicId: ${describeIdentity(url)},'
      ' scale: $scale'
      ')';
}

//
@visibleForTesting
Size readerTrimmedSize(Size original, ReaderTrimEdges edges) {
  final retainedW = (1.0 - edges.left - edges.right).clamp(0.01, 1.0);
  final retainedH = (1.0 - edges.top - edges.bottom).clamp(0.01, 1.0);
  return Size(original.width * retainedW, original.height * retainedH);
}

class ComicImage extends StatefulWidget {
  final String url;
  final bool trimReaderMargins;
  final double? width;
  final double? height;
  final Function(Size size)? onTrueSize;
  final List<TextMenu>? addLongPressMenus;
  final bool ignoreFormat;
  final bool upscale;
  final bool resizeToDisplay;
  final bool? webtoonDecodeGuard;
  final bool enableLongPressMenu;
  final bool allowErrorRetry;
  final bool cancelWhenInactive;
  final int? readerPageNumber;
  final bool useReaderPageLoading;
  final void Function(ImageDownloadMetric metric)? onNetworkMetric;
  final VoidCallback? onNetworkError;
  final ColorFilter? colorFilter;
  final bool useReaderColorFilter;

  const ComicImage({
    required this.url,
    this.trimReaderMargins = false,
    this.width,
    this.height,
    this.onTrueSize,
    this.addLongPressMenus,
    this.ignoreFormat = false,
    this.upscale = false,
    this.resizeToDisplay = false,
    this.webtoonDecodeGuard,
    this.enableLongPressMenu = true,
    this.allowErrorRetry = false,
    this.cancelWhenInactive = false,
    this.readerPageNumber,
    this.useReaderPageLoading = false,
    this.onNetworkMetric,
    this.onNetworkError,
    this.colorFilter,
    this.useReaderColorFilter = false,
    super.key,
  });

  @override
  State<StatefulWidget> createState() => _ComicImageState();
}

class _ComicImageState extends State<ComicImage> {
  final ImageAutoRetryScheduler _autoRetry = ImageAutoRetryScheduler();
  Future<CacheImageResult>? _future;
  CacheImageResult? _original;
  int _sourceGeneration = 0;
  int _imageReloadToken = 0;
  int? _displayCacheWidth;
  String? _evictedDecodeErrorPath;
  bool _feedActive = true;
  bool _feedVisibilitySynced = false;
  bool _pausedByInactivity = false;
  ValueListenable<bool>? _feedActiveListenable;
  ImageRequestCancelToken? _loadCancelToken;
  AiReaderState? _aiState;
  ImageProvider<Object>? _aiProvider;
  String? _aiProviderUrl;
  AiReaderState? _aiProviderState;
  ImageStream? _aiSizeStream;
  ImageStreamListener? _aiSizeListener;
  Size? _lastReportedSize;
  ReaderTrimEdges? _readerTrimEdges;
  String? _readerTrimPath;

  bool get _useWebtoonDecodeGuard =>
      widget.webtoonDecodeGuard ??
      (widget.useReaderPageLoading ||
          widget.readerPageNumber != null ||
          widget.upscale);

  bool get _needsResolvedDimensions =>
      widget.onTrueSize != null ||
      widget.trimReaderMargins ||
      _useWebtoonDecodeGuard;

  int? _cacheWidthFor(CacheImageResult image) {
    final display = _displayCacheWidth;
    if (!_useWebtoonDecodeGuard) {
      return display;
    }
    final cap = webtoonDecodeCacheWidth(image.width, image.height);
    if (cap == null) {
      return display;
    }
    return display == null ? cap : math.min(display, cap);
  }

  bool _isCurrent(int generation) => mounted && generation == _sourceGeneration;

  void _invalidateLoad({bool resetAutoRetry = false}) {
    // Offline reads, disk checks, and disk evictions can settle after cancellation.
    _sourceGeneration++;
    _future = null;
    _original = null;
    _evictedDecodeErrorPath = null;
    if (resetAutoRetry) {
      _autoRetry.reset();
    } else {
      _autoRetry.cancelPending();
    }
    final token = _loadCancelToken;
    _loadCancelToken = null;
    token?.cancel();
  }

  void _scheduleAutoRetry(Object attemptKey, {Object? error}) {
    if (!widget.allowErrorRetry ||
        !mounted ||
        (widget.cancelWhenInactive && !_feedActive)) {
      return;
    }
    final generation = _sourceGeneration;
    final url = widget.url;
    _autoRetry.scheduleRetry(
      attemptKey: attemptKey,
      url: url,
      error: error,
      onRetry: () {
        if (!_isCurrent(generation) ||
            widget.url != url ||
            !widget.allowErrorRetry ||
            (widget.cancelWhenInactive && !_feedActive)) {
          return;
        }
        _retryLoad(resetAutoRetry: false);
      },
    );
  }

  void _assignFuture(Future<CacheImageResult> future) {
    // Prevent unhandled async errors if FutureBuilder detaches (e.g. dispose
    // or inactivity pause) while a cancellation/failure settles; FutureBuilder
    // still receives all errors while mounted.
    future.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    _future = future;
  }

  void _detachFeedActiveListenable() {
    _feedActiveListenable?.removeListener(_onFeedActiveListenableChanged);
    _feedActiveListenable = null;
  }

  void _syncFeedVisibilityFromContext() {
    _feedVisibilitySynced = true;
    if (widget.cancelWhenInactive) {
      final nextListenable = FeedVisibilityScope.listenableOf(context);
      if (!identical(_feedActiveListenable, nextListenable)) {
        _detachFeedActiveListenable();
        _feedActiveListenable = nextListenable;
        _feedActiveListenable?.addListener(_onFeedActiveListenableChanged);
      }
      final nextActive =
          nextListenable?.value ?? FeedVisibilityScope.isActiveOf(context);
      _applyFeedActive(nextActive);
    } else {
      _detachFeedActiveListenable();
      _applyFeedActive(true);
    }
  }

  void _onFeedActiveListenableChanged() {
    final listenable = _feedActiveListenable;
    if (!mounted || listenable == null || !widget.cancelWhenInactive) {
      return;
    }
    final changed = _applyFeedActive(listenable.value);
    if (!changed) {
      return;
    }
    if (_feedActive) {
      _syncSource();
    }
    if (SchedulerBinding.instance.schedulerPhase !=
        SchedulerPhase.persistentCallbacks) {
      setState(() {});
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          setState(() {});
        }
      });
    }
  }

  bool _applyFeedActive(bool nextActive) {
    if (_feedActive == nextActive) {
      return false;
    }
    _feedActive = nextActive;
    if (!_feedActive) {
      if (_original == null) {
        _invalidateLoad();
        _pausedByInactivity = true;
      }
      return true;
    }
    if (_pausedByInactivity) {
      _pausedByInactivity = false;
      _future = null;
    }
    return true;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _aiState = isOfflineDownloadUrl(widget.url)
        ? null
        : AiReaderScope.of(context);
    _syncFeedVisibilityFromContext();
    if (widget.cancelWhenInactive && !_feedActive && _pausedByInactivity) {
      return;
    }
    _syncSource();
  }

  @override
  void didUpdateWidget(covariant ComicImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final urlChanged = oldWidget.url != widget.url;
    final trimChanged = oldWidget.trimReaderMargins != widget.trimReaderMargins;
    if (oldWidget.cancelWhenInactive != widget.cancelWhenInactive) {
      if (widget.cancelWhenInactive) {
        _feedVisibilitySynced = false;
      } else {
        _feedVisibilitySynced = true;
        _detachFeedActiveListenable();
        _feedActive = true;
        if (_pausedByInactivity) {
          _pausedByInactivity = false;
          _future = null;
        }
      }
    }
    if (urlChanged ||
        oldWidget.ignoreFormat != widget.ignoreFormat ||
        trimChanged) {
      _readerTrimEdges = null;
      _readerTrimPath = null;
      _invalidateLoad(resetAutoRetry: true);
      _pausedByInactivity = false;
      _lastReportedSize = null;
    }
    if (urlChanged && isOfflineDownloadUrl(widget.url)) {
      _aiState = null;
    }
    if (urlChanged &&
        isOfflineDownloadUrl(oldWidget.url) &&
        !isOfflineDownloadUrl(widget.url)) {
      _aiProvider = null;
      _aiProviderUrl = null;
      _aiProviderState = null;
      _detachAiSizeStream();
      return;
    }
    if (!_feedVisibilitySynced) {
      return;
    }
    _syncSource();
  }

  @override
  void dispose() {
    _detachFeedActiveListenable();
    _invalidateLoad(resetAutoRetry: true);
    _autoRetry.dispose();
    _detachAiSizeStream();
    super.dispose();
  }

  void _syncSource() {
    final aiState = _aiState;
    if (shouldUseAiPageImageProvider(aiState, widget.url)) {
      var providerChanged = false;
      if (_aiProvider == null ||
          _aiProviderUrl != widget.url ||
          !identical(_aiProviderState, aiState)) {
        final nextProvider = AiPageImageProvider(
          url: widget.url,
          state: aiState!,
        );
        if (_aiProvider != nextProvider) {
          _aiProvider = nextProvider;
          providerChanged = true;
        }
        _aiProviderUrl = widget.url;
        _aiProviderState = aiState;
      }
      if (widget.onTrueSize != null) {
        if (providerChanged || _aiSizeStream == null) {
          _attachAiSizeStream(_aiProvider!);
        }
      } else {
        _detachAiSizeStream();
      }
      return;
    }
    _aiProvider = null;
    _aiProviderUrl = null;
    _aiProviderState = null;
    _detachAiSizeStream();
    if (_future == null) {
      final cached = _lookupResolvedImage(
        widget.url,
        ignoreFormat: widget.ignoreFormat || !_needsResolvedDimensions,
      );
      if (cached != null) {
        _original = cached;
        _pausedByInactivity = false;
        _assignFuture(
          _verifyOrReloadCached(widget.url, cached, _sourceGeneration),
        );
        if (!widget.trimReaderMargins &&
            cached.width > 0 &&
            cached.height > 0) {
          _reportTrueSize(
            Size(cached.width.toDouble(), cached.height.toDouble()),
            defer: true,
          );
        }
      } else if (widget.cancelWhenInactive && !_feedActive) {
        _pausedByInactivity = true;
      } else {
        _pausedByInactivity = false;
        _assignFuture(_init(_sourceGeneration));
      }
    }
  }

  void _attachAiSizeStream(ImageProvider<Object> provider) {
    _detachAiSizeStream();
    final size = widget.width != null && widget.height != null
        ? Size(widget.width!, widget.height!)
        : null;
    final stream = provider.resolve(
      createLocalImageConfiguration(context, size: size),
    );
    final listener = ImageStreamListener((
      ImageInfo info,
      bool synchronousCall,
    ) {
      final imageSize = Size(
        info.image.width.toDouble(),
        info.image.height.toDouble(),
      );
      info.dispose();
      if (!mounted || !identical(_aiSizeStream, stream)) {
        return;
      }
      _reportTrueSize(imageSize, defer: synchronousCall);
    }, onError: (Object error, StackTrace? stackTrace) {});
    _aiSizeStream = stream;
    _aiSizeListener = listener;
    stream.addListener(listener);
  }

  void _detachAiSizeStream() {
    if (_aiSizeStream != null && _aiSizeListener != null) {
      _aiSizeStream!.removeListener(_aiSizeListener!);
    }
    _aiSizeStream = null;
    _aiSizeListener = null;
  }

  void _reportTrueSize(Size size, {bool defer = false}) {
    final callback = widget.onTrueSize;
    if (callback == null || size.width <= 0 || size.height <= 0) {
      return;
    }
    if (_lastReportedSize == size) {
      return;
    }
    _lastReportedSize = size;
    if (defer) {
      final generation = _sourceGeneration;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_isCurrent(generation) && _lastReportedSize == size) {
          widget.onTrueSize?.call(size);
        }
      });
    } else if (mounted) {
      callback(size);
    }
  }

  Future<void> _prepareReaderTrim(
    CacheImageResult image,
    int generation,
  ) async {
    if (!widget.trimReaderMargins) {
      _readerTrimEdges = null;
      _readerTrimPath = null;
      _reportTrueSize(Size(image.width.toDouble(), image.height.toDouble()));
      return;
    }
    final path = image.localPath;
    final edges = await _detectReaderTrim(path);
    if (!_isCurrent(generation) || path != image.localPath) return;
    _readerTrimEdges = edges;
    _readerTrimPath = edges == null ? null : path;
    final originalSize = Size(image.width.toDouble(), image.height.toDouble());
    _reportTrueSize(
      edges == null ? originalSize : readerTrimmedSize(originalSize, edges),
    );
  }

  Future<CacheImageResult> _verifyOrReloadCached(
    String url,
    CacheImageResult cached,
    int generation,
  ) async {
    final valid = await _isResolvedImageValidOnDiskAsync(cached.localPath);
    if (valid || !_isCurrent(generation)) {
      if (valid && _isCurrent(generation) && widget.trimReaderMargins) {
        await _prepareReaderTrim(cached, generation);
      }
      return cached;
    }
    _original = null;
    _evictResolvedImageIfPathMatches(
      url,
      cached.localPath,
      cacheWidth: _cacheWidthFor(cached),
    );
    if (widget.cancelWhenInactive && !_feedActive) {
      _pausedByInactivity = true;
      _future = null;
      if (mounted) {
        setState(() {});
      }
      throw const ImageRequestCancelledException();
    }
    if (mounted) {
      setState(() {
        _imageReloadToken++;
      });
    }
    final reloaded = await _init(generation);
    if (!_isCurrent(generation)) {
      return reloaded;
    }
    await _evictDecodedImageCacheAsync(
      reloaded.localPath,
      url: url,
      cacheWidth: _cacheWidthFor(reloaded),
    );
    if (_isCurrent(generation)) {
      setState(() {
        _imageReloadToken++;
      });
    }
    return reloaded;
  }

  Future<CacheImageResult> _init(
    int generation, {
    bool evictCorruptedDiskBeforeFetch = false,
    String? failedLocalPath,
    int? failedCacheWidth,
  }) async {
    final url = widget.url;
    final epoch = methods.imageCacheEpoch;
    final token = ImageRequestCancelToken();
    _loadCancelToken = token;
    try {
      if (evictCorruptedDiskBeforeFetch) {
        await evictCorruptedCachedImage(
          url: url,
          expectedLocalPath: failedLocalPath,
          decodeWidth: failedCacheWidth,
        );
        if (failedLocalPath != null) {
          await _evictDecodedImageCacheAsync(
            failedLocalPath,
            url: url,
            cacheWidth: failedCacheWidth,
          );
        }
      } else if (_pendingDiskEvictionFor(url) != null) {
        await _awaitPendingDiskEviction(url);
      }
      if (!_isCurrent(generation) || token.isCancelled) {
        throw const ImageRequestCancelledException();
      }
      final cache = await methods.cacheImage(
        url,
        ignoreFormat: widget.ignoreFormat,
        decodeDimensions: _needsResolvedDimensions,
        priority: ImageLoadPriority.visible,
        cancelToken: token,
        onMetric: widget.onNetworkMetric,
      );
      if (!_isCurrent(generation) || token.isCancelled) {
        return cache;
      }
      if (evictCorruptedDiskBeforeFetch) {
        await _evictDecodedImageCacheAsync(
          cache.localPath,
          url: url,
          cacheWidth: _cacheWidthFor(cache),
        );
        if (!_isCurrent(generation) || token.isCancelled) {
          return cache;
        }
      }
      _original = cache;
      _rememberResolvedImage(url, cache, expectedEpoch: epoch);
      await _prepareReaderTrim(cache, generation);
      return cache;
    } on ImageRequestCancelledException {
      rethrow;
    } catch (error) {
      if (!_isCurrent(generation) || token.isCancelled) {
        throw const ImageRequestCancelledException();
      }
      widget.onNetworkError?.call();
      _scheduleAutoRetry((generation, _imageReloadToken), error: error);
      rethrow;
    } finally {
      if (identical(_loadCancelToken, token)) {
        _loadCancelToken = null;
      }
    }
  }

  void _handleDecodedImageError(int generation, CacheImageResult failedImage) {
    if (!_isCurrent(generation)) {
      return;
    }
    final cacheWidth = _cacheWidthFor(failedImage);
    _evictResolvedImageIfPathMatches(
      widget.url,
      failedImage.localPath,
      cacheWidth: cacheWidth,
    );
    if (_evictedDecodeErrorPath == failedImage.localPath) {
      return;
    }
    _evictedDecodeErrorPath = failedImage.localPath;
    unawaited(
      evictCorruptedCachedImage(
        url: widget.url,
        expectedLocalPath: failedImage.localPath,
        decodeWidth: cacheWidth,
      ),
    );
    _scheduleAutoRetry((generation, _imageReloadToken));
  }

  void _manualRetryLoad() => _retryLoad(resetAutoRetry: true);

  void _retryLoad({required bool resetAutoRetry}) {
    if (!mounted) {
      return;
    }
    if (resetAutoRetry) {
      _autoRetry.reset();
    } else {
      _autoRetry.cancelPending();
    }
    final aiProvider = _aiProvider;
    if (aiProvider != null) {
      try {
        PaintingBinding.instance.imageCache.evict(aiProvider);
      } catch (_) {
        // Ignore when called outside an initialized Flutter binding.
      }
      if (widget.onTrueSize != null) {
        _attachAiSizeStream(aiProvider);
      }
      setState(() {
        _imageReloadToken++;
      });
      return;
    }
    final failedImage = _original;
    final failedPath = failedImage?.localPath;
    final failedCacheWidth = failedImage != null
        ? _cacheWidthFor(failedImage)
        : _displayCacheWidth;
    _invalidateLoad(resetAutoRetry: resetAutoRetry);
    _evictResolvedImage(widget.url, cacheWidth: failedCacheWidth);
    if (failedPath != null) {
      _evictDecodedImageCache(
        failedPath,
        url: widget.url,
        cacheWidth: failedCacheWidth,
      );
    }
    setState(() {
      _pausedByInactivity = false;
      _assignFuture(
        _init(
          _sourceGeneration,
          evictCorruptedDiskBeforeFetch: true,
          failedLocalPath: failedPath,
          failedCacheWidth: failedCacheWidth,
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!_feedVisibilitySynced) {
      _syncFeedVisibilityFromContext();
    }
    final aiState = isOfflineDownloadUrl(widget.url)
        ? null
        : AiReaderScope.of(context);
    if (_aiState != aiState ||
        (_aiProvider != null && _aiProviderUrl != widget.url) ||
        (_aiProvider == null && _future == null && !_pausedByInactivity)) {
      _aiState = aiState;
      _syncSource();
    }
    final fit = widget.upscale ? BoxFit.contain : BoxFit.cover;
    final useReaderLoading =
        widget.useReaderPageLoading || widget.readerPageNumber != null;
    _displayCacheWidth = widget.resizeToDisplay && !widget.upscale
        ? _displayDecodeCacheWidth(
            context,
            width: widget.width,
            height: widget.height,
          )
        : null;
    final generation = _sourceGeneration;
    // Replace retained FutureBuilder data and gapless frames on source changes.
    final imageKey = ValueKey<(int, int)>((generation, _imageReloadToken));
    final aiProvider = _aiProvider;
    if (aiProvider != null) {
      return KeyedSubtree(
        key: imageKey,
        child: Image(
          image: aiProvider,
          width: widget.width,
          height: widget.height,
          fit: fit,
          gaplessPlayback: true,
          frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
            if (wasSynchronouslyLoaded || frame != null) {
              _autoRetry.reset();
              return buildReaderPageColorFiltered(
                child: child,
                staticColorFilter: widget.colorFilter,
                useReaderColorFilter: widget.useReaderColorFilter,
              );
            }
            return useReaderLoading
                ? buildReaderPageLoading(
                    width: widget.width,
                    height: widget.height,
                    pageNumber: widget.readerPageNumber,
                  )
                : buildLoading(widget.width, widget.height);
          },
          errorBuilder: (context, error, stackTrace) {
            _scheduleAutoRetry((generation, _imageReloadToken), error: error);
            return buildError(
              widget.width,
              widget.height,
              onRetry: widget.allowErrorRetry ? _manualRetryLoad : null,
              readerPageNumber: widget.readerPageNumber,
            );
          },
        ),
      );
    }
    if (_future == null) {
      return useReaderLoading
          ? buildReaderPageLoading(
              width: widget.width,
              height: widget.height,
              pageNumber: widget.readerPageNumber,
            )
          : buildLoading(widget.width, widget.height);
    }
    return KeyedSubtree(
      key: imageKey,
      child: _fileFutureImage<CacheImageResult>(
        _future!,
        widget.width,
        widget.height,
        fit: fit,
        addLongPressMenus: widget.addLongPressMenus,
        initialData: _original,
        pathOf: (CacheImageResult image) => image.localPath,
        cacheWidthOf: _cacheWidthFor,
        cropEdges: _readerTrimPath == _original?.localPath
            ? _readerTrimEdges
            : null,
        onImageError: (CacheImageResult failedImage) =>
            _handleDecodedImageError(generation, failedImage),
        onImageLoaded: () {
          if (_isCurrent(generation)) {
            _autoRetry.reset();
          }
        },
        onRetry: widget.allowErrorRetry ? _manualRetryLoad : null,
        readerPageNumber: widget.readerPageNumber,
        enableLongPressMenu: widget.enableLongPressMenu,
        colorFilter: widget.colorFilter,
        useReaderColorFilter: widget.useReaderColorFilter,
        loadingBuilder: useReaderLoading
            ? (double? w, double? h) => buildReaderPageLoading(
                width: w,
                height: h,
                pageNumber: widget.readerPageNumber,
              )
            : null,
      ),
    );
  }
}

class TextMenu {
  final String text;
  final void Function() action;

  TextMenu(this.text, this.action);
}

Widget _fileFutureImage<T extends Object>(
  Future<T> future,
  double? width,
  double? height, {
  required BoxFit fit,
  required String Function(T) pathOf,
  required int? Function(T) cacheWidthOf,
  List<TextMenu>? addLongPressMenus,
  T? initialData,
  void Function(T image)? onImageError,
  VoidCallback? onImageLoaded,
  VoidCallback? onRetry,
  int? readerPageNumber,
  required bool enableLongPressMenu,
  Widget Function(double? width, double? height)? loadingBuilder,
  ReaderTrimEdges? cropEdges,
  ColorFilter? colorFilter,
  bool useReaderColorFilter = false,
}) {
  Widget buildPlaceholder() => loadingBuilder != null
      ? loadingBuilder(width, height)
      : buildLoading(width, height);

  return FutureBuilder<T>(
    future: future,
    initialData: initialData,
    builder: (BuildContext context, AsyncSnapshot<T> snapshot) {
      if (snapshot.connectionState == ConnectionState.waiting &&
          initialData == null) {
        return buildPlaceholder();
      }
      if (snapshot.hasError) {
        if (snapshot.error is ImageRequestCancelledException) {
          return buildPlaceholder();
        }
        return buildError(
          width,
          height,
          onRetry: onRetry,
          readerPageNumber: readerPageNumber,
        );
      }
      final image = snapshot.data;
      if (image != null) {
        return buildFile(
          pathOf(image),
          width,
          height,
          fit: fit,
          context: enableLongPressMenu ? context : null,
          addLongPressMenus: addLongPressMenus,
          cacheWidth: cacheWidthOf(image),
          cropEdges: cropEdges,
          onImageError: onImageError != null ? () => onImageError(image) : null,
          onImageLoaded: onImageLoaded,
          onRetry: onRetry,
          readerPageNumber: readerPageNumber,
          loadingBuilder: loadingBuilder,
          colorFilter: colorFilter,
          useReaderColorFilter: useReaderColorFilter,
        );
      }
      return buildPlaceholder();
    },
  );
}

// 通用方法

Widget buildError(
  double? width,
  double? height, {
  VoidCallback? onRetry,
  int? readerPageNumber,
}) {
  double? iconSize;
  if (width != null && height != null) {
    final minSide = width < height ? width : height;
    iconSize = math.min(minSide * 0.4, 34.0).clamp(16.0, 34.0);
  }
  final showRetryLabel =
      onRetry != null &&
      (height == null || height >= 76) &&
      (width == null || width >= 64);
  if (readerPageNumber != null && readerPageNumber > 0) {
    final label = readerPageLoadingLabel(readerPageNumber);
    return Builder(
      builder: (BuildContext context) {
        final palette = ReaderCanvasScope.maybeOf(context);
        final fgColor = palette?.placeholderForeground ?? Colors.grey;
        final bgColor =
            palette?.placeholderSurface ?? Colors.grey.withAlpha(24);
        return SizedBox(
          width: width,
          height: height,
          child: ColoredBox(
            color: bgColor,
            child: Center(
              child: Semantics(
                label: '$label加载失败',
                button: onRetry != null,
                onTap: onRetry,
                excludeSemantics: true,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: onRetry,
                  excludeFromSemantics: true,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      minWidth: 48,
                      minHeight: 48,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.error_outline,
                              size: iconSize ?? 24,
                              color: fgColor,
                            ),
                            const SizedBox(height: 2),
                            Text(
                              label,
                              maxLines: 1,
                              softWrap: false,
                              style: TextStyle(fontSize: 13, color: fgColor),
                            ),
                            if (showRetryLabel) ...[
                              const SizedBox(height: 2),
                              Text(
                                '重试',
                                maxLines: 1,
                                textScaler: TextScaler.noScaling,
                                style: TextStyle(fontSize: 11, color: fgColor),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
  final Widget content = Center(
    child: onRetry == null
        ? Icon(Icons.error_outline, size: iconSize, color: Colors.grey)
        : GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onRetry,
            child: Padding(
              padding: const EdgeInsets.all(4),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.error_outline,
                    size: iconSize ?? 24,
                    color: Colors.grey,
                  ),
                  if (showRetryLabel) ...[
                    const SizedBox(height: 2),
                    const Text(
                      '重试',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textScaler: TextScaler.noScaling,
                      style: TextStyle(fontSize: 11, color: Colors.grey),
                    ),
                  ],
                ],
              ),
            ),
          ),
  );
  return SizedBox(
    width: width,
    height: height,
    child: ColoredBox(color: Colors.grey.withAlpha(24), child: content),
  );
}

String readerPageLoadingLabel(int? pageNumber) {
  if (pageNumber != null && pageNumber >= 1) {
    return '第 $pageNumber 页';
  }
  return '加载中';
}

class ReaderPageLoading extends StatelessWidget {
  final double? width;
  final double? height;
  final int? pageNumber;

  const ReaderPageLoading({
    super.key,
    this.width,
    this.height,
    this.pageNumber,
  });

  @override
  Widget build(BuildContext context) {
    final fgColor =
        ReaderCanvasScope.maybeOf(context)?.placeholderForeground ??
        const Color(0xFF9E9E9E);
    final Widget content = Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Text(
          readerPageLoadingLabel(pageNumber),
          maxLines: 1,
          softWrap: false,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: TextStyle(
            color: fgColor,
            fontSize: 13,
            fontWeight: FontWeight.w400,
            letterSpacing: 0.4,
            height: 1.2,
            decoration: TextDecoration.none,
            fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
          ),
        ),
      ),
    );
    if (width == null && height == null) {
      return content;
    }
    return SizedBox(width: width, height: height, child: content);
  }
}

Widget buildReaderPageLoading({
  double? width,
  double? height,
  int? pageNumber,
}) {
  return ReaderPageLoading(
    width: width,
    height: height,
    pageNumber: pageNumber,
  );
}

Widget buildLoading(double? width, double? height) {
  double? iconSize;
  if (width != null && height != null) {
    final minSide = width < height ? width : height;
    iconSize = math.min(minSide * 0.36, 32.0).clamp(16.0, 32.0);
  }
  return SizedBox(
    width: width,
    height: height,
    child: ColoredBox(
      color: Colors.grey.withAlpha(24),
      child: Center(
        child: Icon(
          Icons.downloading,
          size: iconSize,
          color: Colors.grey.withAlpha(150),
        ),
      ),
    ),
  );
}

/// Wraps a decoded comic page [child] with a scoped [AnimatedBuilder] listening
/// to [readerColorFilterListenable] when [useReaderColorFilter] is enabled.
///
/// Omits [ColorFiltered] completely when no filter is active so normal color
/// mode incurs zero save-layer overhead.
Widget buildReaderPageColorFiltered({
  required Widget child,
  ColorFilter? staticColorFilter,
  bool useReaderColorFilter = false,
}) {
  if (useReaderColorFilter) {
    return AnimatedBuilder(
      animation: readerColorFilterListenable,
      child: child,
      builder: (BuildContext context, Widget? animatedChild) {
        Widget current = animatedChild!;
        final presetFilter =
            staticColorFilter ?? resolveReaderPageColorFilter();
        if (presetFilter != null) {
          current = ColorFiltered(colorFilter: presetFilter, child: current);
        }
        if (staticColorFilter == null) {
          final customFilter = resolveReaderPageCustomColorFilter();
          if (customFilter != null) {
            current = ColorFiltered(colorFilter: customFilter, child: current);
          }
        }
        return current;
      },
    );
  }
  return staticColorFilter != null
      ? ColorFiltered(colorFilter: staticColorFilter, child: child)
      : child;
}

Widget buildFile(
  String file,
  double? width,
  double? height, {
  BoxFit fit = BoxFit.cover,
  BuildContext? context,
  List<TextMenu>? addLongPressMenus,
  int? cacheWidth,
  ReaderTrimEdges? cropEdges,
  VoidCallback? onImageError,
  VoidCallback? onImageLoaded,
  VoidCallback? onRetry,
  int? readerPageNumber,
  Widget Function(double? width, double? height)? loadingBuilder,
  ColorFilter? colorFilter,
  bool useReaderColorFilter = false,
}) {
  final ImageProvider<Object> baseProvider = FileImage(File(file));
  final ImageProvider<Object> imageProvider = cacheWidth != null
      ? ResizeImage.resizeIfNeeded(cacheWidth, null, baseProvider)
      : baseProvider;
  final edges = cropEdges;
  final edgeHorizontal = edges == null ? 0.0 : edges.left + edges.right;
  final edgeVertical = edges == null ? 0.0 : edges.top + edges.bottom;
  final retainedW = 1.0 - edgeHorizontal;
  final retainedH = 1.0 - edgeVertical;
  final hasHorizontalTrim =
      edges != null && width != null && edgeHorizontal > 0 && retainedW > 0;
  final hasVerticalTrim =
      edges != null && height != null && edgeVertical > 0 && retainedH > 0;
  final shouldTrim = hasHorizontalTrim || hasVerticalTrim;
  final expandedWidth = hasHorizontalTrim ? width / retainedW : width;
  final expandedHeight = hasVerticalTrim ? height / retainedH : height;
  Widget image = Image(
    image: imageProvider,
    width: expandedWidth,
    height: expandedHeight,
    gaplessPlayback: true,
    frameBuilder:
        loadingBuilder == null &&
            onImageLoaded == null &&
            colorFilter == null &&
            !useReaderColorFilter
        ? null
        : (context, child, frame, wasSynchronouslyLoaded) {
            if (wasSynchronouslyLoaded || frame != null) {
              onImageLoaded?.call();
              return buildReaderPageColorFiltered(
                child: child,
                staticColorFilter: colorFilter,
                useReaderColorFilter: useReaderColorFilter,
              );
            }
            return loadingBuilder == null
                ? child
                : loadingBuilder(width, height);
          },
    errorBuilder: (a, b, c) {
      onImageError?.call();
      return buildError(
        width,
        height,
        onRetry: onRetry,
        readerPageNumber: readerPageNumber,
      );
    },
    fit: shouldTrim ? BoxFit.contain : fit,
  );
  if (shouldTrim) {
    final alignX = hasHorizontalTrim
        ? (2 * edges.left / edgeHorizontal) - 1
        : 0.0;
    final alignY = hasVerticalTrim ? (2 * edges.top / edgeVertical) - 1 : 0.0;
    image = SizedBox(
      width: width,
      height: height,
      child: ClipRect(
        child: OverflowBox(
          alignment: Alignment(alignX, alignY),
          minWidth: expandedWidth,
          maxWidth: expandedWidth,
          minHeight: expandedHeight,
          maxHeight: expandedHeight,
          child: image,
        ),
      ),
    );
  }
  if (context == null) return image;
  final extraMenus = addLongPressMenus;
  return GestureDetector(
    onLongPress: () async {
      if (extraMenus == null || extraMenus.isEmpty) {
        Navigator.of(context).push(
          MaterialPageRoute(builder: (context) => FilePhotoViewScreen(file)),
        );
        return;
      }
      final chooseList = <String>[
        '预览图片',
        ...extraMenus.map((value) => value.text),
      ];
      String? choose = await chooseListDialog(
        context,
        title: '请选择',
        values: chooseList,
      );
      if (choose == null || !context.mounted) {
        return;
      }
      if (choose == '预览图片') {
        Navigator.of(context).push(
          MaterialPageRoute(builder: (context) => FilePhotoViewScreen(file)),
        );
        return;
      }
      for (var value in extraMenus) {
        if (value.text == choose) {
          value.action();
          return;
        }
      }
    },
    child: image,
  );
}

class HorizontalStretchComicImage extends StatelessWidget {
  final String url;
  final Size originSize;

  const HorizontalStretchComicImage({
    required this.url,
    required this.originSize,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        var width = constraints.maxWidth;
        var height =
            constraints.maxWidth * originSize.height / originSize.width;
        return ComicImage(
          url: url,
          width: width,
          height: height,
          resizeToDisplay: true,
        );
      },
    );
  }
}
