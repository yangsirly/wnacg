import 'dart:async';
import 'dart:collection' show SplayTreeSet;
import 'dart:convert';
import 'dart:io' hide BytesBuilder;
import 'dart:typed_data' show BytesBuilder, Uint8List;
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/doh.dart' show createDohAwareDartHttpClient;
import 'package:wnacg/backend/site.dart'
    show
        deriveAllowedImageSiteDomains,
        isAllowedSiteImageHost,
        isValidPublicImageHostname;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';

/// Subdirectory inside [dataDir] dedicated exclusively to temporary image cache.
///
/// Official comic downloads and SQLite databases live outside this directory
/// and are never modified or deleted by cache cleanup routines.
const String imageCacheDirName = 'image_cache';

/// Default maximum total size (in bytes) of cached image payloads on disk.
const int defaultMaxCacheBytes = 256 * 1024 * 1024; // 256 MiB

/// Default maximum number of concurrent network image downloads.
const int defaultMaxConcurrentDownloads = 4;

/// Default maximum number of concurrent background prefetch image downloads.
/// Always reserves capacity for visible image requests when total permits > 1.
const int defaultMaxPrefetchDownloads = 2;

/// Priority of an image cache request.
///
/// [visible] requests always preempt queued [prefetch] requests and can use
/// reserved download permits that [prefetch] cannot consume.
enum ImageLoadPriority { visible, prefetch }

/// Cooperative cancellation token for queued background image prefetch tasks.
class ImageRequestCancelToken {
  bool _cancelled = false;
  final List<void Function()> _listeners = <void Function()>[];

  bool get isCancelled => _cancelled;

  void cancel() {
    if (_cancelled) {
      return;
    }
    _cancelled = true;
    final callbacks = List<void Function()>.of(_listeners);
    _listeners.clear();
    for (final callback in callbacks) {
      callback();
    }
  }

  void addListener(void Function() listener) {
    if (_cancelled) {
      listener();
      return;
    }
    _listeners.add(listener);
  }

  void removeListener(void Function() listener) {
    _listeners.remove(listener);
  }
}

/// Raised when a queued image request is cancelled before starting.
class ImageRequestCancelledException implements Exception {
  const ImageRequestCancelledException();

  @override
  String toString() => 'ImageRequestCancelledException';
}

/// Observed outcome of a [cacheImage] call, used for adaptive scheduling
/// without issuing synthetic probe requests.
class ImageDownloadMetric {
  final bool fromNetwork;
  final Duration elapsed;
  final int bytes;

  const ImageDownloadMetric({
    required this.fromNetwork,
    required this.elapsed,
    required this.bytes,
  });
}

/// Default maximum allowed size (in bytes) for a single image download.
const int defaultMaxImageBytes = 32 * 1024 * 1024; // 32 MiB

/// Default HTTP connection timeout.
const Duration defaultConnectionTimeout = Duration(seconds: 15);

/// Default short idle keep-alive timeout for pooled exclusive-lease clients.
const Duration defaultKeepAliveIdleTimeout = Duration(seconds: 15);

/// Default overall HTTP download timeout per image.
const Duration defaultRequestTimeout = Duration(seconds: 30);

const int _maxAllowedRedirects = 2;
const int _maxRedirectDrainBytes = 64 * 1024;
const Duration _redirectDrainTimeout = Duration(seconds: 2);
const int _maxValidationDecodeEdge = 256;

const String _defaultUserAgent =
    'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36';

const String _imageAcceptHeader =
    'image/avif,image/webp,image/apng,image/*,*/*;q=0.8';

const String _metaSuffix = '.meta.json';
const String _tempPrefix = '.tmp_';

/// Query parameter names that carry ephemeral signatures, timestamps, or cache
/// busters and should be stripped when deriving the cache identity.
const Set<String> _volatileQueryParamNames = <String>{
  'sign',
  'sig',
  'signature',
  's',
  'token',
  'tk',
  'access_token',
  'auth',
  'auth_key',
  'authkey',
  'key',
  'k',
  't',
  'ts',
  'time',
  'timestamp',
  'e',
  'exp',
  'expire',
  'expires',
  'expires_at',
  'hash',
  'md5',
  'sha1',
  'sha256',
  'st',
  'verify',
  'sec',
  'secret',
  'wssecret',
  'wstime',
  'nonce',
  'rand',
  'random',
  '_',
  'v',
  'ver',
  'version',
  'cb',
  'cachebust',
  'hdnts',
  'policy',
  'key-pair-id',
  'ossaccesskeyid',
  'awsaccesskeyid',
  'q-sign-algorithm',
  'q-ak',
  'q-sign-time',
  'q-key-time',
  'q-header-list',
  'q-url-param-list',
  'q-signature',
  'se',
  'sp',
  'sv',
  'sr',
  'sig_v',
  'hmac',
  'mac',
  'digest',
  'etag',
  'cf-ray',
  'cf_chl_tk',
};

const List<String> _volatileQueryParamPrefixes = <String>[
  'x-amz-',
  'x-oss-',
  'x-cos-',
  'x-goog-',
  'x-obs-',
  'q-sign-',
  'utm_',
  'cf_',
];

const List<String> _volatileQueryParamKeywords = <String>[
  'sign',
  'token',
  'auth',
  'expire',
  'timestamp',
  'nonce',
  'secret',
  'hmac',
];

const Set<String> _rejectedContentTypes = <String>{
  'text/html',
  'text/plain',
  'text/xml',
  'application/json',
  'application/xml',
  'application/xhtml+xml',
  'application/javascript',
  'text/javascript',
};

const Set<String> _allowedImageExtensions = <String>{
  '.jpg',
  '.jpeg',
  '.png',
  '.webp',
  '.gif',
  '.bmp',
  '.avif',
};

final RegExp _controlCharsPattern = RegExp(r'[\x00-\x1F\x7F]');
final RegExp _urlInTextPattern = RegExp(
  r'''(?:[a-zA-Z][a-zA-Z0-9+.-]*://|//)[^\s"'<>()\[\]{}]+''',
);
final RegExp _relativeQueryInTextPattern = RegExp(
  r'''(^|[\s"'(\[])(/[^\s"'<>()\[\]{}?#]+)\?[^\s"'<>()\[\]{}]+''',
);
final RegExp _keyValueInTextPattern = RegExp(
  r'''\b([A-Za-z_][A-Za-z0-9_.-]{0,48})=([^\s&;,"'<>()\[\]{}]+)''',
);

/// Error raised when validating, fetching, decoding, or storing a cached image.
///
/// Any embedded URLs, query strings, fragments, userInfo credentials, or
/// signature parameters are stripped from [message], [uri], [cause], and
/// [toString] so ephemeral tokens never leak into error reports or logs.
class ImageCacheException implements Exception {
  final String message;
  final Uri? uri;
  final Object? cause;

  ImageCacheException(String message, {Uri? uri, Object? cause})
    : message = _scrubSensitiveText(message),
      uri = uri == null ? null : _sanitizeUriForError(uri),
      cause = _sanitizeCauseForError(cause);

  @override
  String toString() {
    final buffer = StringBuffer('ImageCacheException: $message');
    if (uri != null) {
      buffer.write(' (uri: $uri)');
    }
    if (cause != null) {
      buffer.write(' [cause: $cause]');
    }
    return buffer.toString();
  }
}

HttpClient Function() _httpClientFactory = createDohAwareDartHttpClient;
DateTime Function() _clock = DateTime.now;
int _maxCacheBytes = defaultMaxCacheBytes;
int _maxImageBytes = defaultMaxImageBytes;
Duration _connectionTimeout = defaultConnectionTimeout;
Duration _requestTimeout = defaultRequestTimeout;
_AsyncSemaphore _downloadSemaphore = _AsyncSemaphore(
  defaultMaxConcurrentDownloads,
);

final Map<String, _InFlightEntry> _inFlight = <String, _InFlightEntry>{};
Future<void> _maintenanceLock = Future<void>.value();
int _tempFileSequence = 0;

// Only maintenance mutates the index. Keep one directory at a time, and
// publish updates only after disk mutations succeed.
_CacheIndex? _cacheIndex;

// Only defer hits within one second of a durable access. Scans consult the
// latest hit and capacity pressure writes back the oldest pending entry.
const _touchWindowMs = 1000;
const _maxPendingTouches = 64;
final _pendingTouches = <(String, String), _CacheEntryMeta>{};

/// Default number of cache entries checked per maintenance lock slice during
/// incremental startup expiration cleanup.
const int defaultStartupCleanBatchSize = 24;

/// Maximum number of concurrent filesystem metadata/stat operations during
/// lock-free cache directory scans and cache size calculation.
const int _cacheScanConcurrency = 32;

int? _activeExpireMs;
int _cleanupEpoch = 0;
int _clearEpoch = 0;
Future<void> Function(int batchIndex)? _onStartupCleanBatchForTest;
final List<_CacheMutationDeltaLog> _activeDeltaLogs =
    <_CacheMutationDeltaLog>[];
_HydrationTask? _activeHydration;
int _capTrimGeneration = 0;
Future<void>? _activeCapTrim;

/// Exposes the currently running background cache index hydration future for
/// deterministic unit test synchronization.
@visibleForTesting
Future<void>? get activeCacheIndexHydrationForTest => _activeHydration?.future;

/// Exposes the currently running background cache cap trim future for
/// deterministic unit test synchronization.
@visibleForTesting
Future<void>? get activeImageCacheCapTrimForTest => _activeCapTrim;

int _httpClientPoolEpoch = 0;
String? _activeHttpClientPoolKey;
final List<_PooledHttpClientEntry> _idleHttpClients =
    <_PooledHttpClientEntry>[];

Duration get _effectiveKeepAliveIdleTimeout =>
    _connectionTimeout < defaultKeepAliveIdleTimeout
    ? _connectionTimeout
    : defaultKeepAliveIdleTimeout;

void _closeIdleHttpClients({bool force = false}) {
  if (_idleHttpClients.isEmpty) {
    return;
  }
  final toClose = List<_PooledHttpClientEntry>.of(_idleHttpClients);
  _idleHttpClients.clear();
  for (final entry in toClose) {
    try {
      entry.client.close(force: force);
    } catch (_) {}
  }
}

void _evictExpiredIdleHttpClients(DateTime now) {
  if (_idleHttpClients.isEmpty) {
    return;
  }
  final ttl = _effectiveKeepAliveIdleTimeout;
  for (var i = _idleHttpClients.length - 1; i >= 0; i--) {
    final entry = _idleHttpClients[i];
    final age = now.difference(entry.returnedAt);
    if (age.isNegative || age >= ttl) {
      _idleHttpClients.removeAt(i);
      try {
        entry.client.close();
      } catch (_) {}
    }
  }
}

/// Closes all idle pooled HTTP clients and bumps the pool epoch so any
/// currently leased clients close upon completion instead of returning to the
/// pool.
void closeImageCacheHttpClients() {
  _httpClientPoolEpoch++;
  _activeHttpClientPoolKey = null;
  _closeIdleHttpClients();
}

_LeasedHttpClient _borrowHttpClient(String poolKey, {bool allowReuse = true}) {
  final now = _clock();
  final idleTimeout = _effectiveKeepAliveIdleTimeout;
  if (_activeHttpClientPoolKey != null && _activeHttpClientPoolKey != poolKey) {
    // Isolate strictly by site origin / storage context: close previous
    // context's idle clients immediately when switching origins.
    _httpClientPoolEpoch++;
    _closeIdleHttpClients();
    _activeHttpClientPoolKey = poolKey;
  } else {
    _activeHttpClientPoolKey ??= poolKey;
    _evictExpiredIdleHttpClients(now);
  }

  final epoch = _httpClientPoolEpoch;
  if (allowReuse && _idleHttpClients.isNotEmpty) {
    final entry = _idleHttpClients.removeLast();
    final client = entry.client;
    try {
      client.connectionTimeout = _connectionTimeout;
      client.idleTimeout = idleTimeout;
      client.autoUncompress = true;
    } catch (_) {
      try {
        client.close(force: true);
      } catch (_) {}
      rethrow;
    }
    return _LeasedHttpClient(
      client: client,
      poolKey: poolKey,
      epoch: epoch,
      reused: true,
    );
  }

  final client = _httpClientFactory();
  try {
    client.connectionTimeout = _connectionTimeout;
    client.idleTimeout = idleTimeout;
    client.autoUncompress = true;
  } catch (_) {
    try {
      client.close(force: true);
    } catch (_) {}
    rethrow;
  }
  return _LeasedHttpClient(
    client: client,
    poolKey: poolKey,
    epoch: epoch,
    reused: false,
  );
}

void _releaseHttpClient(_LeasedHttpClient lease, {required bool reusable}) {
  if (!reusable) {
    try {
      lease.client.close(force: true);
    } catch (_) {}
    return;
  }
  if (lease.epoch != _httpClientPoolEpoch ||
      lease.poolKey != _activeHttpClientPoolKey) {
    try {
      lease.client.close();
    } catch (_) {}
    return;
  }
  final now = _clock();
  _evictExpiredIdleHttpClients(now);
  if (_idleHttpClients.length >= _downloadSemaphore.maxPermits) {
    try {
      lease.client.close();
    } catch (_) {}
    return;
  }
  _idleHttpClients.add(
    _PooledHttpClientEntry(client: lease.client, returnedAt: now),
  );
}

/// Returns the currently configured maximum disk size (in bytes) for temporary
/// cached images.
int currentImageCacheMaxBytes() => _maxCacheBytes;

/// Updates the maximum disk size (in bytes) for temporary cached images.
///
/// Validates that [bytes] is positive. When [bytes] is smaller than the
/// previous cap and [triggerTrim] is true, schedules a non-blocking LRU trim
/// scoped strictly to `dataDir/image_cache` and returns its completion future
/// (or `null` when no trim is needed or storage is not initialized yet).
Future<void>? setImageCacheMaxBytes(int bytes, {bool triggerTrim = true}) {
  if (bytes <= 0) {
    throw ArgumentError.value(bytes, 'bytes', 'must be > 0');
  }
  final previousCap = _maxCacheBytes;
  _maxCacheBytes = bytes;
  final trimGeneration = ++_capTrimGeneration;
  if (!triggerTrim || bytes >= previousCap) {
    return null;
  }

  final Directory cacheDir;
  try {
    cacheDir = _resolveCacheDir();
  } on StateError {
    return null;
  }
  if (!cacheDir.existsSync()) {
    return null;
  }

  final startEpoch = _cleanupEpoch;
  late final Future<void> run;
  run =
      _trimImageCacheToMaxBytes(
        cacheDir: cacheDir,
        trimGeneration: trimGeneration,
        startEpoch: startEpoch,
      ).whenComplete(() {
        if (identical(_activeCapTrim, run)) {
          _activeCapTrim = null;
        }
      });
  _activeCapTrim = run;
  return run;
}

Future<void> _trimImageCacheToMaxBytes({
  required Directory cacheDir,
  required int trimGeneration,
  required int startEpoch,
}) async {
  bool isStillCurrent() {
    if (trimGeneration != _capTrimGeneration || startEpoch != _cleanupEpoch) {
      return false;
    }
    try {
      return _resolveCacheDir().path == cacheDir.path;
    } on StateError {
      return false;
    }
  }

  try {
    if (!isStillCurrent()) {
      return;
    }
    var indexWasLoaded = false;
    var victims = <_CacheIndexEntry>[];
    await _runMaintenance(() async {
      if (!isStillCurrent()) {
        return;
      }
      final index = _activeIndexFor(cacheDir);
      if (index != null) {
        indexWasLoaded = true;
        victims = _selectOverflowVictimsUnlocked(cacheDir);
      }
    });

    if (!isStillCurrent()) {
      return;
    }

    if (indexWasLoaded) {
      if (victims.isEmpty) {
        return;
      }
      final result = await _evictOverflowVictimsOutsideLock(
        cacheDir: cacheDir,
        initialVictims: victims,
        allowReconcileRequest: true,
      );
      if (result.needsReconcile && isStillCurrent()) {
        await _reconcileCacheIndex(cacheDir, protectedKey: '');
      }
      return;
    }

    await _reconcileCacheIndex(cacheDir, protectedKey: '');
    if (!isStillCurrent()) {
      return;
    }

    // Re-check once in case an in-flight hydration finished with an older cap.
    final followUpVictims = await _runMaintenance<List<_CacheIndexEntry>>(
      () async {
        if (!isStillCurrent()) {
          return const <_CacheIndexEntry>[];
        }
        return _selectOverflowVictimsUnlocked(cacheDir);
      },
    );
    if (followUpVictims.isNotEmpty && isStillCurrent()) {
      await _evictOverflowVictimsOutsideLock(
        cacheDir: cacheDir,
        initialVictims: followUpVictims,
        allowReconcileRequest: false,
      );
    }
  } catch (_) {
    // Best-effort background trim; never propagate unhandled errors to root zone.
  }
}

/// Configures image cache runtime hooks for isolated offline tests.
@visibleForTesting
void configureImageCacheForTest({
  HttpClient Function()? httpClientFactory,
  DateTime Function()? clock,
  int? maxCacheBytes,
  int? maxConcurrentDownloads,
  Duration? connectionTimeout,
  Duration? requestTimeout,
  int? maxImageBytes,
  Future<void> Function(int batchIndex)? onStartupCleanBatchForTest,
}) {
  if (httpClientFactory != null) {
    closeImageCacheHttpClients();
    _httpClientFactory = httpClientFactory;
  }
  if (clock != null) {
    _clock = clock;
  }
  if (maxCacheBytes != null) {
    if (maxCacheBytes <= 0) {
      throw ArgumentError.value(maxCacheBytes, 'maxCacheBytes', 'must be > 0');
    }
    _maxCacheBytes = maxCacheBytes;
  }
  if (maxConcurrentDownloads != null) {
    if (maxConcurrentDownloads <= 0) {
      throw ArgumentError.value(
        maxConcurrentDownloads,
        'maxConcurrentDownloads',
        'must be > 0',
      );
    }
    closeImageCacheHttpClients();
    _downloadSemaphore = _AsyncSemaphore(maxConcurrentDownloads);
  }
  if (connectionTimeout != null) {
    _connectionTimeout = connectionTimeout;
  }
  if (requestTimeout != null) {
    _requestTimeout = requestTimeout;
  }
  if (maxImageBytes != null) {
    if (maxImageBytes <= 0) {
      throw ArgumentError.value(maxImageBytes, 'maxImageBytes', 'must be > 0');
    }
    _maxImageBytes = maxImageBytes;
  }
  if (onStartupCleanBatchForTest != null) {
    _onStartupCleanBatchForTest = onStartupCleanBatchForTest;
  }
}

/// Restores default production configuration and clears in-memory tracking.
@visibleForTesting
void resetImageCacheForTest() {
  closeImageCacheHttpClients();
  _httpClientFactory = createDohAwareDartHttpClient;
  _clock = DateTime.now;
  _maxCacheBytes = defaultMaxCacheBytes;
  _maxImageBytes = defaultMaxImageBytes;
  _connectionTimeout = defaultConnectionTimeout;
  _requestTimeout = defaultRequestTimeout;
  _downloadSemaphore = _AsyncSemaphore(defaultMaxConcurrentDownloads);
  _inFlight.clear();
  _maintenanceLock = Future<void>.value();
  _tempFileSequence = 0;
  _cacheIndex = null;
  _pendingTouches.clear();
  _activeExpireMs = null;
  _cleanupEpoch++;
  _clearEpoch++;
  _onStartupCleanBatchForTest = null;
  _activeDeltaLogs.clear();
  _activeHydration = null;
  _capTrimGeneration++;
  _activeCapTrim = null;
}

/// Gently moves queued (unstarted) visible requests for already off-screen
/// image URLs behind currently on-screen visible requests, preserving FIFO
/// order within each group without interrupting in-flight downloads or
/// increasing concurrency.
void deprioritizeOffscreenVisibleImages({
  required String host,
  required Iterable<String> offscreenUrls,
  Iterable<String> onscreenUrls = const <String>[],
}) {
  if (_downloadSemaphore._visibleWaiters.length <= 1) {
    return;
  }
  final _SiteContext siteContext;
  try {
    siteContext = _SiteContext.parse(host);
  } catch (_) {
    return;
  }
  final onscreenKeys = <String>{};
  for (final url in onscreenUrls) {
    try {
      final uri = _resolveAndValidateImageUri(siteContext, url);
      onscreenKeys.add(_deriveCacheKey(uri));
    } catch (_) {}
  }
  final offscreenKeys = <String>{};
  for (final url in offscreenUrls) {
    try {
      final uri = _resolveAndValidateImageUri(siteContext, url);
      final key = _deriveCacheKey(uri);
      if (!onscreenKeys.contains(key)) {
        offscreenKeys.add(key);
      }
    } catch (_) {}
  }
  if (offscreenKeys.isNotEmpty) {
    _downloadSemaphore.deprioritizeVisibleWaiters(offscreenKeys);
  }
}

/// Checks disk cache for an already-cached valid image without starting any
/// network request. Returns `null` on cache miss or invalid URL.
Future<CacheImageResult?> lookupCachedImage({
  required String host,
  required String url,
  bool ignoreFormat = false,
  bool allowAiColorSource = false,
}) async {
  try {
    final cacheDir = _resolveCacheDir();
    final siteContext = _SiteContext.parse(host);
    final imageUri = _resolveAndValidateImageUri(
      siteContext,
      url,
      allowAiColorSource: allowAiColorSource,
    );
    final cacheKey = _deriveCacheKey(imageUri);
    return await _readValidCacheEntry(
      cacheDir: cacheDir,
      cacheKey: cacheKey,
      ignoreFormat: ignoreFormat,
      uri: imageUri,
      touch: false,
    );
  } catch (_) {
    return null;
  }
}

/// Downloads (if not already cached) and returns a disk-cached image under
/// [dataDir]/`image_cache`, including decoded dimensions via Flutter
/// [ui.ImmutableBuffer] and [ui.ImageDescriptor].
///
/// [priority] defaults to [ImageLoadPriority.visible]. Background prefetch
/// callers should pass [ImageLoadPriority.prefetch] together with a
/// [cancelToken] so queued prefetch downloads yield to visible requests and
/// can be dropped cleanly before hitting the network.
Future<CacheImageResult> cacheImage({
  required String host,
  required String url,
  bool ignoreFormat = false,

  /// Explicitly scopes the public-HTTPS host policy relaxation to a URL
  /// supplied by the official AI color result. Ordinary image callers retain
  /// the site/CDN allowlist.
  bool allowAiColorSource = false,
  ImageLoadPriority priority = ImageLoadPriority.visible,
  ImageRequestCancelToken? cancelToken,
  int? maxPrefetchConcurrency,
  void Function(ImageDownloadMetric metric)? onMetric,
}) async {
  if (cancelToken?.isCancelled ?? false) {
    throw const ImageRequestCancelledException();
  }
  final cacheDir = _resolveCacheDir();
  final siteContext = _SiteContext.parse(host);
  final imageUri = _resolveAndValidateImageUri(
    siteContext,
    url,
    allowAiColorSource: allowAiColorSource,
  );
  final cacheKey = _deriveCacheKey(imageUri);
  final flightKey = '${cacheDir.path}|$cacheKey';

  final existingFlight = _inFlight[flightKey];
  if (existingFlight != null && !existingFlight.cancelledBeforeStart) {
    final result = await _awaitInFlight(
      entry: existingFlight,
      priority: priority,
      cancelToken: cancelToken,
    );
    onMetric?.call(
      const ImageDownloadMetric(
        fromNetwork: false,
        elapsed: Duration.zero,
        bytes: 0,
      ),
    );
    return _ensureResultMeetsFormatPolicy(
      cacheDir: cacheDir,
      cacheKey: cacheKey,
      result: result,
      ignoreFormat: ignoreFormat,
      uri: imageUri,
    );
  }
  if (existingFlight != null && existingFlight.cancelledBeforeStart) {
    _inFlight.remove(flightKey);
  }

  // Register synchronously before any await so concurrent requests for the same
  // canonical cache key always deduplicate into a single disk/network flight.
  final entry = _InFlightEntry(priority: priority);
  final future = _fetchAndStore(
    cacheDir: cacheDir,
    cacheKey: cacheKey,
    siteContext: siteContext,
    imageUri: imageUri,
    ignoreFormat: ignoreFormat,
    allowAiColorSource: allowAiColorSource,
    flightEntry: entry,
    maxPrefetchConcurrency: maxPrefetchConcurrency,
    onMetric: onMetric,
  );
  entry.future = future;
  _inFlight[flightKey] = entry;

  // Prevent unhandled async errors if the only waiter detaches on cancellation
  // while an already-started download completes or fails in the background,
  // and always remove the flight entry once the underlying future settles.
  unawaited(
    future
        .then<void>((_) {}, onError: (Object _, StackTrace _) {})
        .whenComplete(() {
          if (identical(_inFlight[flightKey], entry)) {
            _inFlight.remove(flightKey);
          }
        }),
  );

  return _awaitInFlight(
    entry: entry,
    priority: priority,
    cancelToken: cancelToken,
  );
}

Future<CacheImageResult> _awaitInFlight({
  required _InFlightEntry entry,
  required ImageLoadPriority priority,
  required ImageRequestCancelToken? cancelToken,
}) async {
  if (cancelToken?.isCancelled ?? false) {
    throw const ImageRequestCancelledException();
  }
  final isVisible = priority == ImageLoadPriority.visible;
  if (isVisible) {
    entry.activeVisibleWaiters++;
    entry.promoteToVisible();
  } else {
    entry.activePrefetchWaiters++;
  }

  var detached = false;
  void detachWaiter() {
    if (detached) {
      return;
    }
    detached = true;
    if (isVisible) {
      if (entry.activeVisibleWaiters > 0) {
        entry.activeVisibleWaiters--;
      }
    } else {
      if (entry.activePrefetchWaiters > 0) {
        entry.activePrefetchWaiters--;
      }
    }
    if (entry.isEffectivelyCancelled) {
      entry.cancelQueuedIfNeeded();
    }
  }

  if (cancelToken == null) {
    try {
      return await entry.future;
    } finally {
      detachWaiter();
    }
  }

  final waiterCompleter = Completer<CacheImageResult>();
  void onCancel() {
    detachWaiter();
    if (!waiterCompleter.isCompleted) {
      waiterCompleter.completeError(const ImageRequestCancelledException());
    }
  }

  cancelToken.addListener(onCancel);
  entry.future.then(
    (result) {
      cancelToken.removeListener(onCancel);
      detachWaiter();
      if (!waiterCompleter.isCompleted) {
        waiterCompleter.complete(result);
      }
    },
    onError: (Object error, StackTrace stackTrace) {
      cancelToken.removeListener(onCancel);
      detachWaiter();
      if (!waiterCompleter.isCompleted) {
        waiterCompleter.completeError(error, stackTrace);
      }
    },
  );
  return waiterCompleter.future;
}

/// Returns the current cache clock timestamp in epoch milliseconds.
int cacheNowMilliseconds() => _clock().millisecondsSinceEpoch;

/// Configures the active expiration window (in milliseconds) enforced on cache
/// reads so expired entries are never served or refreshed when disk cleanup is
/// deferred or skipped by cooldown.
void configureAutoCleanExpireMs(int? expireMs) {
  if (expireMs != null && expireMs < 0) {
    throw ArgumentError.value(expireMs, 'expireMs', 'must be non-negative');
  }
  _activeExpireMs = expireMs;
}

/// Incrementally removes expired cached image entries, expired orphan files,
/// and corrupt metadata from [dataDir]/`image_cache` in small maintenance
/// batches so foreground reads and writes can interleave cleanly.
///
/// Returns `true` when a full pass completes, or `false` if cancelled by a
/// newer cleanup, [cleanAllCache], storage close/switch, or [shouldContinue].
Future<bool> autoCleanStartupBounded({
  required int expire,
  int batchSize = defaultStartupCleanBatchSize,
  bool Function()? shouldContinue,
}) async {
  if (expire < 0) {
    throw ArgumentError.value(expire, 'expire', 'must be non-negative');
  }
  if (batchSize <= 0) {
    throw ArgumentError.value(batchSize, 'batchSize', 'must be > 0');
  }
  final cacheDir = _resolveCacheDir();
  final expectedPath = cacheDir.path;
  final sweepEpoch = ++_cleanupEpoch;
  final cutoffMs = _clock().millisecondsSinceEpoch - expire;

  bool isActive() {
    if (sweepEpoch != _cleanupEpoch) {
      return false;
    }
    if (shouldContinue != null && !shouldContinue()) {
      return false;
    }
    try {
      return _resolveCacheDir().path == expectedPath;
    } on StateError {
      return false;
    }
  }

  if (!isActive()) {
    return false;
  }

  final deltaLog = _CacheMutationDeltaLog(
    path: expectedPath,
    epoch: sweepEpoch,
  );
  _activeDeltaLogs.add(deltaLog);
  try {
    if (!await cacheDir.exists()) {
      await _runMaintenance(() async {
        if (isActive() && !deltaLog.tainted && !await cacheDir.exists()) {
          final nextIndex = _CacheIndex(expectedPath);
          _applyDeltaLogToIndex(nextIndex, deltaLog);
          _applyPendingTouchesToIndex(nextIndex, expectedPath);
          _cacheIndex = nextIndex;
        }
      });
      return isActive();
    }

    final metaNames = <String>[];
    final otherNames = <String>[];
    try {
      await for (final entity in cacheDir.list(
        recursive: false,
        followLinks: false,
      )) {
        if (!isActive()) {
          return false;
        }
        final normalizedPath = p.normalize(entity.path);
        if (!p.isWithin(expectedPath, normalizedPath) || entity is! File) {
          continue;
        }
        final name = p.basename(normalizedPath);
        if (name.endsWith(_metaSuffix)) {
          metaNames.add(name);
        } else {
          otherNames.add(name);
        }
      }
    } on FileSystemException {
      return false;
    }

    final referencedFiles = <String>{};
    final retainedEntries = <_CacheIndexEntry>[];
    var allExpiredDeleted = true;
    var batchIndex = 0;

    if (metaNames.isEmpty) {
      var emptyOverflowVictims = <_CacheIndexEntry>[];
      await _runMaintenance(() async {
        if (isActive() && !deltaLog.tainted) {
          final nextIndex = _CacheIndex(expectedPath);
          _applyDeltaLogToIndex(nextIndex, deltaLog);
          _applyPendingTouchesToIndex(nextIndex, expectedPath);
          _cacheIndex = nextIndex;
          if (nextIndex.totalBytes > _maxCacheBytes) {
            emptyOverflowVictims = _selectOverflowVictimsUnlocked(
              cacheDir,
              protectedKeys: deltaLog.writtenKeys,
            );
          }
        }
      });
      if (emptyOverflowVictims.isNotEmpty && isActive()) {
        await _evictOverflowVictimsOutsideLock(
          cacheDir: cacheDir,
          initialVictims: emptyOverflowVictims,
          protectedKeys: deltaLog.writtenKeys,
          allowReconcileRequest: false,
        );
      }
    }

    for (var start = 0; start < metaNames.length; start += batchSize) {
      if (!isActive()) {
        return false;
      }
      final hook = _onStartupCleanBatchForTest;
      if (hook != null) {
        await hook(batchIndex);
        if (!isActive()) {
          return false;
        }
      }
      batchIndex++;
      final end = start + batchSize < metaNames.length
          ? start + batchSize
          : metaNames.length;
      final batchNames = metaNames.sublist(start, end);

      // Scan metadata and stat data files concurrently outside _maintenanceLock.
      final scannedItems = <_StartupMetaScanResult>[];
      await _runBoundedConcurrency<String>(
        batchNames,
        concurrency: _cacheScanConcurrency,
        shouldContinue: isActive,
        task: (name) async {
          final metaFile = File(p.join(expectedPath, name));
          final cacheKey = name.substring(0, name.length - _metaSuffix.length);
          final meta = await _readMetaFile(metaFile);
          if (meta == null) {
            if (await metaFile.exists()) {
              scannedItems.add(
                _StartupMetaScanResult.corruptMeta(
                  cacheKey: cacheKey,
                  metaFile: metaFile,
                ),
              );
            }
            return;
          }
          if (cacheKey.isEmpty || p.basename(meta.fileName) != meta.fileName) {
            scannedItems.add(
              _StartupMetaScanResult.corruptMeta(
                cacheKey: cacheKey,
                metaFile: metaFile,
                meta: meta,
              ),
            );
            return;
          }
          final dataPath = p.normalize(p.join(expectedPath, meta.fileName));
          if (!p.isWithin(expectedPath, dataPath)) {
            scannedItems.add(
              _StartupMetaScanResult.corruptMeta(
                cacheKey: cacheKey,
                metaFile: metaFile,
                meta: meta,
              ),
            );
            return;
          }
          final dataFile = File(dataPath);
          final FileStat stat;
          try {
            stat = await dataFile.stat();
          } on FileSystemException {
            return;
          }
          if (stat.type != FileSystemEntityType.file || stat.size <= 0) {
            scannedItems.add(
              _StartupMetaScanResult.brokenPair(
                cacheKey: cacheKey,
                metaFile: metaFile,
                dataFile: stat.type == FileSystemEntityType.file
                    ? dataFile
                    : null,
                meta: meta,
              ),
            );
            return;
          }
          scannedItems.add(
            _StartupMetaScanResult.valid(
              cacheKey: cacheKey,
              metaFile: metaFile,
              dataPath: dataPath,
              dataFile: dataFile,
              meta: meta,
              size: stat.size,
              diskMtimeMs: stat.modified.millisecondsSinceEpoch,
            ),
          );
        },
      );

      if (!isActive()) {
        return false;
      }

      // Briefly acquire _maintenanceLock to validate against live index,
      // pending touches, and concurrent writes, then schedule deletions outside.
      final toDeleteTargets = <_StartupDeleteTarget>[];
      await _runMaintenance(() async {
        if (!isActive()) {
          return;
        }
        final activeIndex = _activeIndexFor(cacheDir);
        for (final item in scannedItems) {
          if (!isActive()) {
            return;
          }
          final delta = deltaLog.deltas[item.cacheKey];
          if (delta != null && delta.kind == _CacheKeyDeltaKind.upsert) {
            final upsertedPath = p.normalize(
              p.join(expectedPath, delta.entry!.fileName),
            );
            referencedFiles.add(upsertedPath);
            continue;
          }
          final indexed = activeIndex?[item.cacheKey];

          switch (item.kind) {
            case _StartupMetaScanKind.corruptMeta:
            case _StartupMetaScanKind.brokenPair:
              if (indexed != null &&
                  (item.meta == null ||
                      indexed.updatedAt != item.meta!.updatedAt ||
                      indexed.fileName != item.meta!.fileName)) {
                continue;
              }
              activeIndex?.remove(item.cacheKey);
              _pendingTouches.remove((expectedPath, item.cacheKey));
              _recordDeltaRemove(expectedPath, item.cacheKey);
              toDeleteTargets.add(
                _StartupDeleteTarget(
                  cacheKey: item.cacheKey,
                  metaFile: item.metaFile,
                  dataFile: item.dataFile,
                  expectedMeta: item.meta,
                  isExpiredEntry: false,
                ),
              );
            case _StartupMetaScanKind.valid:
              final meta = item.meta!;
              if (indexed != null &&
                  (indexed.fileName != meta.fileName ||
                      indexed.updatedAt != meta.updatedAt ||
                      indexed.size != item.size)) {
                referencedFiles.add(
                  p.normalize(p.join(expectedPath, indexed.fileName)),
                );
                continue;
              }
              var effectiveAccessedAt = _effectiveAccessedAt(
                cacheDir: cacheDir,
                cacheKey: item.cacheKey,
                meta: meta,
                diskMtimeMs: item.diskMtimeMs!,
              );
              if (delta != null &&
                  delta.kind == _CacheKeyDeltaKind.touch &&
                  delta.matchesEntry(
                    fileName: meta.fileName,
                    updatedAt: meta.updatedAt,
                    size: item.size!,
                  ) &&
                  delta.accessedAt! > effectiveAccessedAt) {
                effectiveAccessedAt = delta.accessedAt!;
              }
              if (effectiveAccessedAt <= cutoffMs) {
                activeIndex?.remove(item.cacheKey);
                _pendingTouches.remove((expectedPath, item.cacheKey));
                _recordDeltaRemove(expectedPath, item.cacheKey);
                toDeleteTargets.add(
                  _StartupDeleteTarget(
                    cacheKey: item.cacheKey,
                    metaFile: item.metaFile,
                    dataFile: item.dataFile,
                    expectedMeta: meta,
                    isExpiredEntry: true,
                  ),
                );
              } else {
                referencedFiles.add(item.dataPath!);
                retainedEntries.add(
                  _CacheIndexEntry(
                    cacheKey: item.cacheKey,
                    fileName: meta.fileName,
                    size: item.size!,
                    updatedAt: meta.updatedAt,
                    accessedAt: effectiveAccessedAt,
                    fileMtime: meta.fileMtime,
                  ),
                );
              }
          }
        }
      });

      // Perform safe file deletions outside _maintenanceLock.
      var batchDeleteFailed = false;
      if (toDeleteTargets.isNotEmpty && isActive()) {
        await _runBoundedConcurrency<_StartupDeleteTarget>(
          toDeleteTargets,
          concurrency: _cacheScanConcurrency,
          shouldContinue: isActive,
          task: (target) async {
            if (target.expectedMeta != null) {
              final currentMeta = await _readMetaFile(target.metaFile);
              if (currentMeta != null &&
                  (currentMeta.updatedAt != target.expectedMeta!.updatedAt ||
                      currentMeta.fileName != target.expectedMeta!.fileName ||
                      currentMeta.size != target.expectedMeta!.size)) {
                return;
              }
            }
            if (target.isExpiredEntry) {
              final deleted = await _deleteEntryFilesSafe(
                cacheDir,
                target.cacheKey,
                target.dataFile,
              );
              if (!deleted) {
                batchDeleteFailed = true;
              }
            } else {
              await _deleteFileQuietly(target.metaFile);
              if (target.dataFile != null) {
                await _deleteFileQuietly(target.dataFile!);
              }
            }
          },
        );
      }

      if (batchDeleteFailed) {
        allExpiredDeleted = false;
        await _runMaintenance(() async {
          _cacheIndex = null;
          _markDeltaLogsTainted(expectedPath);
        });
      }

      if (end == metaNames.length && isActive()) {
        var overflowVictims = <_CacheIndexEntry>[];
        await _runMaintenance(() async {
          if (isActive() && allExpiredDeleted && !deltaLog.tainted) {
            final existingIndex = _activeIndexFor(cacheDir);
            final nextIndex = _CacheIndex(expectedPath);
            for (final entry in retainedEntries) {
              final existing = existingIndex?[entry.cacheKey];
              if (existing != null &&
                  existing.fileName == entry.fileName &&
                  existing.updatedAt == entry.updatedAt &&
                  existing.size == entry.size &&
                  existing.accessedAt > entry.accessedAt) {
                nextIndex.upsert(
                  entry.copyWith(
                    accessedAt: existing.accessedAt,
                    fileMtime: existing.fileMtime,
                  ),
                );
              } else {
                nextIndex.upsert(entry);
              }
            }
            _applyDeltaLogToIndex(nextIndex, deltaLog);
            _applyPendingTouchesToIndex(nextIndex, expectedPath);
            for (final delta in deltaLog.deltas.values) {
              if (delta.kind == _CacheKeyDeltaKind.upsert &&
                  delta.entry != null) {
                referencedFiles.add(
                  p.normalize(p.join(expectedPath, delta.entry!.fileName)),
                );
              }
            }
            _cacheIndex = nextIndex;
            if (nextIndex.totalBytes > _maxCacheBytes) {
              overflowVictims = _selectOverflowVictimsUnlocked(
                cacheDir,
                protectedKeys: deltaLog.writtenKeys,
              );
            }
          }
        });
        if (overflowVictims.isNotEmpty && isActive()) {
          await _evictOverflowVictimsOutsideLock(
            cacheDir: cacheDir,
            initialVictims: overflowVictims,
            protectedKeys: deltaLog.writtenKeys,
            allowReconcileRequest: false,
          );
        }
      }
    }

    for (var start = 0; start < otherNames.length; start += batchSize) {
      if (!isActive()) {
        return false;
      }
      final end = start + batchSize < otherNames.length
          ? start + batchSize
          : otherNames.length;
      final batchNames = otherNames.sublist(start, end);

      // Inspect orphan candidates concurrently outside _maintenanceLock.
      final orphanCandidates = <_StartupOrphanCandidate>[];
      await _runBoundedConcurrency<String>(
        batchNames,
        concurrency: _cacheScanConcurrency,
        shouldContinue: isActive,
        task: (name) async {
          final filePath = p.normalize(p.join(expectedPath, name));
          if (referencedFiles.contains(filePath) ||
              !p.isWithin(expectedPath, filePath)) {
            return;
          }
          final orphan = File(filePath);
          final FileStat stat;
          try {
            stat = await orphan.stat();
          } on FileSystemException {
            return;
          }
          if (stat.type != FileSystemEntityType.file ||
              stat.modified.millisecondsSinceEpoch > cutoffMs) {
            return;
          }
          if (!name.startsWith(_tempPrefix)) {
            final stem = p.basenameWithoutExtension(name);
            if (stem.isNotEmpty) {
              final maybeMeta = await _readMetaFile(
                File(_metaFilePath(cacheDir, stem)),
              );
              if (maybeMeta != null && maybeMeta.fileName == name) {
                return;
              }
            }
          }
          orphanCandidates.add(
            _StartupOrphanCandidate(name: name, file: orphan),
          );
        },
      );

      if (!isActive()) {
        return false;
      }
      if (orphanCandidates.isEmpty) {
        continue;
      }

      // Briefly validate candidates against live index and concurrent writes.
      final confirmedOrphans = <File>[];
      await _runMaintenance(() async {
        if (!isActive()) {
          return;
        }
        final activeIndex = _activeIndexFor(cacheDir);
        for (final candidate in orphanCandidates) {
          if (!isActive()) {
            return;
          }
          if (!candidate.name.startsWith(_tempPrefix)) {
            final stem = p.basenameWithoutExtension(candidate.name);
            if (stem.isNotEmpty) {
              final indexed = activeIndex?[stem];
              if (indexed != null && indexed.fileName == candidate.name) {
                continue;
              }
              final delta = deltaLog.deltas[stem];
              if (delta != null &&
                  delta.kind == _CacheKeyDeltaKind.upsert &&
                  delta.entry?.fileName == candidate.name) {
                continue;
              }
            }
          }
          confirmedOrphans.add(candidate.file);
        }
      });

      if (confirmedOrphans.isNotEmpty && isActive()) {
        await _runBoundedConcurrency<File>(
          confirmedOrphans,
          concurrency: _cacheScanConcurrency,
          shouldContinue: isActive,
          task: (orphan) async {
            await _deleteFileQuietly(orphan);
          },
        );
      }
    }

    return isActive();
  } finally {
    _activeDeltaLogs.remove(deltaLog);
  }
}

/// Removes all cached images inside [dataDir]/`image_cache`.
///
/// Does not touch comic downloads, SQLite databases, or files outside
/// [dataDir]/`image_cache`.
Future<void> cleanAllCache() async {
  closeImageCacheHttpClients();
  final cacheDir = _resolveCacheDir();
  _cleanupEpoch++;
  _clearEpoch++;
  await _runMaintenance(() async {
    _cacheIndex = null;
    _pendingTouches.removeWhere((key, _) => key.$1 == cacheDir.path);
    if (!await cacheDir.exists()) {
      _cacheIndex = _CacheIndex(cacheDir.path);
      return;
    }
    final allRemoved = await _cleanAllUnlocked(cacheDir);
    if (allRemoved) {
      _cacheIndex = _CacheIndex(cacheDir.path);
    }
  });
}

/// Calculates the total on-disk size (in bytes) of cached image files inside
/// [dataDir]/`image_cache`.
///
/// Only regular files directly within [dataDir]/`image_cache` (the exact scope
/// removed by [cleanAllCache]) are counted. Symlinks, subdirectories, comic
/// downloads, SQLite databases, and files outside [dataDir]/`image_cache` are
/// ignored. Returns `0` when the cache directory does not exist yet.
Future<int> imageCacheSizeBytes() async {
  final cacheDir = _resolveCacheDir();
  return _calculateCacheSizeConcurrent(cacheDir);
}

/// Removes a single cached image entry from [dataDir]/`image_cache` only when
/// the on-disk entry is confirmed unreadable or fails bounded frame decoding.
///
/// Valid cached images, offline downloads, SQLite databases, symlinks, and
/// files outside [dataDir]/`image_cache` are never modified or deleted.
///
/// When [expectedLocalPath] is provided, the entry is ignored unless the
/// current cache metadata still points to that exact file path. Frame decoding
/// is always capped to a small bounded target size (further reduced by
/// [decodeWidth] when smaller) so huge valid images never trigger a full
/// secondary decode while truncated or corrupted pixel payloads are still
/// detected safely.
Future<bool> evictUnusableCachedImage({
  required String host,
  required String url,
  String? expectedLocalPath,
  int? decodeWidth,
}) async {
  final Directory cacheDir;
  final String cacheKey;
  try {
    cacheDir = _resolveCacheDir();
    final siteContext = _SiteContext.parse(host);
    final imageUri = _resolveAndValidateImageUri(siteContext, url);
    cacheKey = _deriveCacheKey(imageUri);
  } catch (_) {
    return false;
  }

  if (!await cacheDir.exists()) {
    return false;
  }

  final metaFile = File(_metaFilePath(cacheDir, cacheKey));
  final meta = await _readMetaFile(metaFile);
  if (meta == null) {
    return false;
  }

  if (meta.fileName.isEmpty || p.basename(meta.fileName) != meta.fileName) {
    if (expectedLocalPath != null) {
      return false;
    }
    return _runMaintenance(() async {
      final currentMeta = await _readMetaFile(metaFile);
      if (currentMeta == null ||
          currentMeta.fileName != meta.fileName ||
          currentMeta.updatedAt != meta.updatedAt) {
        return false;
      }
      final removed = await _deleteEntryFilesSafe(cacheDir, cacheKey, null);
      if (removed) {
        _activeIndexFor(cacheDir)?.remove(cacheKey);
        _recordDeltaRemove(cacheDir.path, cacheKey);
      } else {
        _cacheIndex = null;
        _markDeltaLogsTainted(cacheDir.path);
      }
      return true;
    });
  }

  final entryPath = p.normalize(p.join(cacheDir.path, meta.fileName));
  if (!p.isWithin(cacheDir.path, entryPath)) {
    return false;
  }
  if (expectedLocalPath != null &&
      p.normalize(expectedLocalPath) != entryPath) {
    return false;
  }

  final entityType = await FileSystemEntity.type(entryPath, followLinks: false);
  if (entityType == FileSystemEntityType.link ||
      entityType == FileSystemEntityType.directory) {
    return false;
  }

  final dataFile = File(entryPath);
  var shouldEvict = false;
  if (entityType == FileSystemEntityType.notFound) {
    shouldEvict = true;
  } else {
    final stat = await dataFile.stat();
    if (stat.type != FileSystemEntityType.file ||
        stat.size <= 0 ||
        stat.size > _maxImageBytes ||
        (meta.size > 0 && stat.size != meta.size)) {
      shouldEvict = true;
    } else {
      try {
        final bytes = await dataFile.readAsBytes();
        shouldEvict = !await _canDecodeImageFrame(
          bytes,
          targetWidth: decodeWidth,
        );
      } catch (_) {
        shouldEvict = true;
      }
    }
  }

  if (!shouldEvict) {
    return false;
  }

  return _runMaintenance(() async {
    final currentMeta = await _readMetaFile(metaFile);
    if (currentMeta == null ||
        currentMeta.fileName != meta.fileName ||
        currentMeta.updatedAt != meta.updatedAt ||
        currentMeta.size != meta.size ||
        currentMeta.width != meta.width ||
        currentMeta.height != meta.height) {
      return false;
    }
    final currentPath = p.normalize(
      p.join(cacheDir.path, currentMeta.fileName),
    );
    if (!p.isWithin(cacheDir.path, currentPath)) {
      return false;
    }
    final currentType = await FileSystemEntity.type(
      currentPath,
      followLinks: false,
    );
    if (currentType == FileSystemEntityType.link ||
        currentType == FileSystemEntityType.directory) {
      return false;
    }
    final removed = await _deleteEntryFilesSafe(
      cacheDir,
      cacheKey,
      currentType == FileSystemEntityType.file ||
              currentType == FileSystemEntityType.notFound
          ? File(currentPath)
          : null,
    );
    if (removed) {
      _activeIndexFor(cacheDir)?.remove(cacheKey);
      _recordDeltaRemove(cacheDir.path, cacheKey);
    } else {
      _cacheIndex = null;
      _markDeltaLogsTainted(cacheDir.path);
    }
    return true;
  });
}

Directory _resolveCacheDir() {
  final rootDir = dataDir;
  return Directory(p.normalize(p.join(rootDir.path, imageCacheDirName)));
}

Future<CacheImageResult> _fetchAndStore({
  required Directory cacheDir,
  required String cacheKey,
  required _SiteContext siteContext,
  required Uri imageUri,
  required bool ignoreFormat,
  required bool allowAiColorSource,
  required _InFlightEntry flightEntry,
  int? maxPrefetchConcurrency,
  void Function(ImageDownloadMetric metric)? onMetric,
}) async {
  // Re-check disk inside the single-flight path in case a concurrent request
  // finished writing just before we registered in [_inFlight].
  final cached = await _readValidCacheEntry(
    cacheDir: cacheDir,
    cacheKey: cacheKey,
    ignoreFormat: ignoreFormat,
    uri: imageUri,
  );
  if (cached != null) {
    onMetric?.call(
      const ImageDownloadMetric(
        fromNetwork: false,
        elapsed: Duration.zero,
        bytes: 0,
      ),
    );
    return cached;
  }

  if (flightEntry.isEffectivelyCancelled) {
    flightEntry.cancelledBeforeStart = true;
    throw const ImageRequestCancelledException();
  }

  // Keep the permit until the serialized commit stops retaining the payload.
  // Maintenance never waits for a download permit, and any cold-start
  // directory scan or fallback reconciliation runs outside both locks.
  final outcome = await _downloadSemaphore.run<_StoreImageOutcome>(
    priority: flightEntry.priority,
    cacheKey: cacheKey,
    maxPrefetchConcurrency: maxPrefetchConcurrency,
    onWaiterCreated: (waiter) {
      flightEntry.queuedWaiter = waiter;
      if (flightEntry.isEffectivelyCancelled) {
        flightEntry.cancelledBeforeStart = true;
        waiter.cancel();
      } else if (flightEntry.priority == ImageLoadPriority.visible) {
        waiter.promoteToVisible();
      }
    },
    onWaiterSettled: (waiter) {
      if (identical(flightEntry.queuedWaiter, waiter)) {
        flightEntry.queuedWaiter = null;
      }
    },
    action: () async {
      if (flightEntry.isEffectivelyCancelled) {
        flightEntry.cancelledBeforeStart = true;
        throw const ImageRequestCancelledException();
      }
      flightEntry.downloadStarted = true;
      final sw = Stopwatch()..start();
      final downloaded = await _downloadImageBytes(
        siteContext: siteContext,
        poolKey: '${siteContext.siteHost}|${cacheDir.path}',
        initialUri: imageUri,
        allowAiColorSource: allowAiColorSource,
      );
      sw.stop();
      onMetric?.call(
        ImageDownloadMetric(
          fromNetwork: true,
          elapsed: sw.elapsed,
          bytes: downloaded.length,
        ),
      );
      return _storeDownloadedImage(
        cacheDir: cacheDir,
        cacheKey: cacheKey,
        imageUri: imageUri,
        ignoreFormat: ignoreFormat,
        bytes: downloaded,
      );
    },
  );

  if (outcome.needsReconcile) {
    await _reconcileCacheIndex(cacheDir, protectedKey: cacheKey);
  } else {
    outcome.hydrationTask?.ensureStarted();
  }
  return outcome.result;
}

Future<_StoreImageOutcome> _storeDownloadedImage({
  required Directory cacheDir,
  required String cacheKey,
  required Uri imageUri,
  required bool ignoreFormat,
  required Uint8List bytes,
}) async {
  final dimensions = await _decodeDimensions(
    bytes,
    ignoreFormat: ignoreFormat,
    uri: imageUri,
  );

  final ext = _detectImageExtension(bytes, imageUri.path);
  final fileName = '$cacheKey$ext';
  final expectedPath = cacheDir.path;
  final targetPath = p.normalize(p.join(expectedPath, fileName));
  if (!p.isWithin(expectedPath, targetPath)) {
    throw ImageCacheException(
      'Resolved cache file path escapes cache directory.',
      uri: imageUri,
    );
  }

  final startClearEpoch = _clearEpoch;
  bool isStoreStillValid() {
    if (startClearEpoch != _clearEpoch) {
      return false;
    }
    try {
      return _resolveCacheDir().path == expectedPath;
    } on StateError {
      return false;
    }
  }

  if (!isStoreStillValid()) {
    throw ImageCacheException(
      'Image cache was cleared before commit.',
      uri: imageUri,
    );
  }

  // Stage payload and metadata temp files outside _maintenanceLock so
  // concurrent downloads and startup scans never serialize on fsync writes.
  var createdDir = false;
  if (!await cacheDir.exists()) {
    if (!isStoreStillValid()) {
      throw ImageCacheException(
        'Image cache was cleared before commit.',
        uri: imageUri,
      );
    }
    await cacheDir.create(recursive: true);
    createdDir = true;
  }

  final metaPath = _metaFilePath(cacheDir, cacheKey);
  final previousMetaBeforeStage = createdDir
      ? null
      : await _readMetaFile(File(metaPath));

  final now = _clock();
  final nowMs = now.millisecondsSinceEpoch;

  File? stagedDataFile;
  File? stagedMetaFile;
  var dataCommitted = false;
  var metaCommitted = false;
  String? staleOldFilePath;
  var overflowVictims = <_CacheIndexEntry>[];

  try {
    final stagedData = await _stageTempFile(
      cacheDir: cacheDir,
      cacheKey: cacheKey,
      bytes: bytes,
      timestamp: now,
    );
    stagedDataFile = stagedData.tempFile;

    if (!isStoreStillValid()) {
      throw ImageCacheException(
        'Image cache was cleared before commit.',
        uri: imageUri,
      );
    }

    final meta = _CacheEntryMeta(
      fileName: fileName,
      width: dimensions.width,
      height: dimensions.height,
      size: bytes.length,
      updatedAt: nowMs,
      accessedAt: nowMs,
      fileMtime: stagedData.mtimeMs,
    );
    final metaBytes = utf8.encode(jsonEncode(meta.toJson()));
    final stagedMeta = await _stageTempFile(
      cacheDir: cacheDir,
      cacheKey: '${cacheKey}_meta',
      bytes: metaBytes,
      timestamp: now,
    );
    stagedMetaFile = stagedMeta.tempFile;

    if (!isStoreStillValid()) {
      throw ImageCacheException(
        'Image cache was cleared before commit.',
        uri: imageUri,
      );
    }

    final commitOutcome = await _runMaintenance<_StoreImageOutcome>(() async {
      if (!isStoreStillValid()) {
        throw ImageCacheException(
          'Image cache was cleared before commit.',
          uri: imageUri,
        );
      }

      final existingIndex = _activeIndexFor(cacheDir);
      final prevFileName =
          existingIndex?[cacheKey]?.fileName ??
          previousMetaBeforeStage?.fileName;
      if (prevFileName != null &&
          prevFileName != fileName &&
          p.basename(prevFileName) == prevFileName) {
        final candidateOldPath = p.normalize(
          p.join(expectedPath, prevFileName),
        );
        if (p.isWithin(expectedPath, candidateOldPath)) {
          staleOldFilePath = candidateOldPath;
        }
      }

      _cacheIndex = null; // A partial file pair needs reconciliation.
      _pendingTouches.remove((expectedPath, cacheKey));

      // Publish the image data file before its .meta.json so concurrent
      // readers never observe a missing or partial data file.
      final actualFileMtimeMs = await _renameStagedFile(
        tempFile: stagedDataFile!,
        targetPath: targetPath,
        fallbackMtimeMs: stagedData.mtimeMs,
      );
      dataCommitted = true;

      await _renameStagedFile(
        tempFile: stagedMetaFile!,
        targetPath: metaPath,
        fallbackMtimeMs: nowMs,
      );
      metaCommitted = true;

      final newEntry = _CacheIndexEntry(
        cacheKey: cacheKey,
        fileName: fileName,
        size: bytes.length,
        updatedAt: nowMs,
        accessedAt: nowMs,
        fileMtime: actualFileMtimeMs,
      );

      final result = CacheImageResult(
        localPath: targetPath,
        width: dimensions.width,
        height: dimensions.height,
      );

      final index =
          existingIndex ?? (createdDir ? _CacheIndex(expectedPath) : null);
      if (index != null) {
        index.upsert(newEntry);
        _cacheIndex = index;
        _recordDeltaUpsert(expectedPath, newEntry);
        if (index.totalBytes > _maxCacheBytes) {
          overflowVictims = _selectOverflowVictimsUnlocked(
            cacheDir,
            protectedKey: cacheKey,
          );
        }
        return _StoreImageOutcome(result: result);
      }

      final hydrationTask = _getOrCreateHydrationTask(
        cacheDir,
        protectedKey: cacheKey,
      );
      _recordDeltaUpsert(expectedPath, newEntry);
      return _StoreImageOutcome(result: result, hydrationTask: hydrationTask);
    });

    if (staleOldFilePath != null) {
      await _deleteFileQuietly(File(staleOldFilePath!));
    }

    var needsReconcile = commitOutcome.needsReconcile;
    if (overflowVictims.isNotEmpty) {
      final evict = await _evictOverflowVictimsOutsideLock(
        cacheDir: cacheDir,
        initialVictims: overflowVictims,
        protectedKey: cacheKey,
        allowReconcileRequest: true,
      );
      needsReconcile = evict.needsReconcile;
    }

    return _StoreImageOutcome(
      result: commitOutcome.result,
      hydrationTask: commitOutcome.hydrationTask,
      needsReconcile: needsReconcile,
    );
  } on FileSystemException {
    if (!isStoreStillValid()) {
      throw ImageCacheException(
        'Image cache was cleared before commit.',
        uri: imageUri,
      );
    }
    rethrow;
  } finally {
    if (!dataCommitted && stagedDataFile != null) {
      await _deleteFileQuietly(stagedDataFile);
    }
    if (!metaCommitted && stagedMetaFile != null) {
      await _deleteFileQuietly(stagedMetaFile);
    }
  }
}

Future<CacheImageResult> _ensureResultMeetsFormatPolicy({
  required Directory cacheDir,
  required String cacheKey,
  required CacheImageResult result,
  required bool ignoreFormat,
  required Uri uri,
}) async {
  if (ignoreFormat || (result.width > 0 && result.height > 0)) {
    return result;
  }

  final file = File(result.localPath);
  if (!await file.exists()) {
    throw ImageCacheException('Cached image file is missing.', uri: uri);
  }
  final bytes = await file.readAsBytes();
  final dims = await _decodeDimensions(bytes, ignoreFormat: false, uri: uri);

  await _runMaintenance(() async {
    final metaPath = _metaFilePath(cacheDir, cacheKey);
    final meta = await _readMetaFile(File(metaPath));
    if (meta == null) {
      return;
    }
    final expectedPath = p.normalize(p.join(cacheDir.path, meta.fileName));
    if (expectedPath != p.normalize(result.localPath) ||
        (meta.size > 0 && meta.size != bytes.length)) {
      return;
    }
    _pendingTouches.remove((cacheDir.path, cacheKey));
    final now = _clock();
    final updated = meta.copyWith(
      width: dims.width,
      height: dims.height,
      accessedAt: now.millisecondsSinceEpoch,
    );
    await _writeFileAtomically(
      cacheDir: cacheDir,
      cacheKey: '${cacheKey}_meta',
      targetPath: metaPath,
      bytes: utf8.encode(jsonEncode(updated.toJson())),
      timestamp: now,
    );
    _activeIndexFor(
      cacheDir,
    )?.updateAccess(cacheKey: cacheKey, accessedAt: updated.accessedAt);
    _recordDeltaTouch(
      cacheDir.path,
      cacheKey: cacheKey,
      fileName: updated.fileName,
      updatedAt: updated.updatedAt,
      size: updated.size,
      accessedAt: updated.accessedAt,
    );
  });

  return CacheImageResult(
    localPath: result.localPath,
    width: dims.width,
    height: dims.height,
  );
}

Future<CacheImageResult?> _readValidCacheEntry({
  required Directory cacheDir,
  required String cacheKey,
  required bool ignoreFormat,
  required Uri uri,
  bool touch = true,
}) async {
  final metaFile = File(_metaFilePath(cacheDir, cacheKey));
  final meta = await _readMetaFile(metaFile);
  if (meta == null) {
    return null;
  }

  if (p.basename(meta.fileName) != meta.fileName || meta.fileName.isEmpty) {
    await _discardInvalidEntry(cacheDir, cacheKey, null, expectedMeta: meta);
    return null;
  }

  final filePath = p.normalize(p.join(cacheDir.path, meta.fileName));
  if (!p.isWithin(cacheDir.path, filePath)) {
    await _discardInvalidEntry(cacheDir, cacheKey, null, expectedMeta: meta);
    return null;
  }

  final entityType = await FileSystemEntity.type(filePath, followLinks: false);
  if (entityType == FileSystemEntityType.link ||
      entityType == FileSystemEntityType.directory) {
    await _discardInvalidEntry(cacheDir, cacheKey, null, expectedMeta: meta);
    return null;
  }

  final dataFile = File(filePath);
  final stat = await dataFile.stat();
  if (stat.type != FileSystemEntityType.file ||
      stat.size <= 0 ||
      stat.size > _maxImageBytes ||
      (meta.size > 0 && stat.size != meta.size)) {
    await _discardInvalidEntry(
      cacheDir,
      cacheKey,
      stat.type == FileSystemEntityType.file ? dataFile : null,
      expectedMeta: meta,
    );
    return null;
  }

  final activeExpireMs = _activeExpireMs;
  if (activeExpireMs != null && activeExpireMs > 0) {
    final checkNowMs = _clock().millisecondsSinceEpoch;
    final effectiveAccessedAt = _effectiveAccessedAt(
      cacheDir: cacheDir,
      cacheKey: cacheKey,
      meta: meta,
      diskMtimeMs: stat.modified.millisecondsSinceEpoch,
    );
    if (effectiveAccessedAt <= checkNowMs - activeExpireMs) {
      _pendingTouches.remove((cacheDir.path, cacheKey));
      return null;
    }
  }

  var width = meta.width;
  var height = meta.height;
  if (!ignoreFormat && (width <= 0 || height <= 0)) {
    try {
      final bytes = await dataFile.readAsBytes();
      final dims = await _decodeDimensions(
        bytes,
        ignoreFormat: false,
        uri: uri,
      );
      width = dims.width;
      height = dims.height;
    } catch (_) {
      await _discardInvalidEntry(
        cacheDir,
        cacheKey,
        dataFile,
        expectedMeta: meta,
      );
      return null;
    }
  }

  if (touch) {
    final nowMs = _clock().millisecondsSinceEpoch;
    final elapsed = nowMs - meta.accessedAt;
    final canDefer =
        width == meta.width &&
        height == meta.height &&
        stat.modified.millisecondsSinceEpoch == meta.fileMtime &&
        elapsed >= 0 &&
        elapsed < _touchWindowMs;
    if (!canDefer || elapsed != 0) {
      await _touchEntrySafe(
        cacheDir: cacheDir,
        cacheKey: cacheKey,
        updated: meta.copyWith(width: width, height: height, accessedAt: nowMs),
        canDefer: canDefer,
      );
    }
  }

  return CacheImageResult(localPath: filePath, width: width, height: height);
}

Future<void> _touchEntrySafe({
  required Directory cacheDir,
  required String cacheKey,
  required _CacheEntryMeta updated,
  required bool canDefer,
}) async {
  final key = (cacheDir.path, cacheKey);
  if (canDefer &&
      (_pendingTouches.length < _maxPendingTouches ||
          _pendingTouches.containsKey(key))) {
    _pendingTouches[key] = updated;
    return;
  }

  await _runMaintenance(() async {
    if (!canDefer) {
      _pendingTouches.remove(key);
      await _writeTouchUnlocked(cacheDir, cacheKey, updated);
      return;
    }
    _pendingTouches[key] = updated;
    final activeIndex = _activeIndexFor(cacheDir);
    final indexed = activeIndex?[cacheKey];
    if (indexed != null && _matchesIndexTouch(updated, indexed)) {
      activeIndex!.updateAccess(
        cacheKey: cacheKey,
        accessedAt: updated.accessedAt,
      );
    }
    _recordDeltaTouch(
      cacheDir.path,
      cacheKey: cacheKey,
      fileName: updated.fileName,
      updatedAt: updated.updatedAt,
      size: updated.size,
      accessedAt: updated.accessedAt,
    );
    if (_pendingTouches.length > _maxPendingTouches) {
      final oldest = _pendingTouches.keys.first;
      final pending = _pendingTouches.remove(oldest)!;
      // A hit in a new storage root must never write to the old one.
      if (oldest.$1 == cacheDir.path) {
        await _writeTouchUnlocked(cacheDir, oldest.$2, pending, deferred: true);
      }
    }
  });
}

bool _matchesTouch(_CacheEntryMeta hit, _CacheEntryMeta meta, int mtime) {
  return hit.fileName == meta.fileName &&
      hit.updatedAt == meta.updatedAt &&
      hit.size == meta.size &&
      hit.fileMtime == meta.fileMtime &&
      hit.fileMtime == mtime &&
      hit.accessedAt > meta.accessedAt;
}

Future<void> _writeTouchUnlocked(
  Directory cacheDir,
  String cacheKey,
  _CacheEntryMeta meta, {
  bool deferred = false,
}) async {
  try {
    final dataFile = File(p.join(cacheDir.path, meta.fileName));
    final before = await dataFile.stat();
    if (before.type != FileSystemEntityType.file) {
      return;
    }
    final current = await _readMetaFile(
      File(_metaFilePath(cacheDir, cacheKey)),
    );
    if (current == null) {
      return;
    }
    if (deferred) {
      final mtime = before.modified.millisecondsSinceEpoch;
      if (!_matchesTouch(meta, current, mtime)) {
        return;
      }
      // Only the access time belongs to the deferred hit. Preserve any
      // dimension repair made since the hit was recorded.
      meta = current.copyWith(accessedAt: meta.accessedAt);
    } else {
      if (current.fileName != meta.fileName ||
          current.updatedAt != meta.updatedAt ||
          current.size != meta.size ||
          (meta.size > 0 && before.size != meta.size)) {
        return;
      }
      // Keep any newer access timestamp or repaired dimensions written while
      // waiting for maintenance.
      final nextAccessedAt = meta.accessedAt > current.accessedAt
          ? meta.accessedAt
          : current.accessedAt;
      final nextWidth = current.width > 0 ? current.width : meta.width;
      final nextHeight = current.height > 0 ? current.height : meta.height;
      meta = current.copyWith(
        width: nextWidth,
        height: nextHeight,
        accessedAt: nextAccessedAt,
      );
    }
    final access = DateTime.fromMillisecondsSinceEpoch(meta.accessedAt);
    var actualMtimeMs = meta.fileMtime;
    try {
      await dataFile.setLastModified(access);
      final stat = await dataFile.stat();
      if (stat.type == FileSystemEntityType.file) {
        actualMtimeMs = stat.modified.millisecondsSinceEpoch;
      }
    } catch (_) {
      // Ignore mtime update failures on restricted filesystems.
    }

    final updated = meta.copyWith(fileMtime: actualMtimeMs);
    await _writeFileAtomically(
      cacheDir: cacheDir,
      cacheKey: '${cacheKey}_meta',
      targetPath: _metaFilePath(cacheDir, cacheKey),
      bytes: utf8.encode(jsonEncode(updated.toJson())),
      timestamp: access,
    );
    _activeIndexFor(cacheDir)?.updateAccess(
      cacheKey: cacheKey,
      accessedAt: updated.accessedAt,
      fileMtime: updated.fileMtime,
    );
    _recordDeltaTouch(
      cacheDir.path,
      cacheKey: cacheKey,
      fileName: updated.fileName,
      updatedAt: updated.updatedAt,
      size: updated.size,
      accessedAt: updated.accessedAt,
      fileMtime: updated.fileMtime,
    );
  } catch (_) {
    // Best-effort LRU touch. Never fail a valid cache read.
  }
}

Future<Uint8List> _downloadImageBytes({
  required _SiteContext siteContext,
  required String poolKey,
  required Uri initialUri,
  required bool allowAiColorSource,
}) async {
  final stopwatch = Stopwatch()..start();

  for (var attempt = 0; ; attempt++) {
    final visitedUris = <String>{initialUri.toString()};
    var currentUri = initialUri;
    var completedNormally = false;
    _LeasedHttpClient? lease;

    try {
      lease = _borrowHttpClient(poolKey, allowReuse: attempt == 0);
      var activeClient = lease.client;
      for (var redirectCount = 0; ; redirectCount++) {
        final remainingBeforeOpen = _remainingTimeout(stopwatch, currentUri);
        final HttpClientRequest request = await activeClient
            .getUrl(currentUri)
            .timeout(remainingBeforeOpen);
        request.followRedirects = false;
        request.maxRedirects = 0;
        request.headers.set(HttpHeaders.userAgentHeader, _defaultUserAgent);
        request.headers.set(HttpHeaders.refererHeader, siteContext.referer);
        request.headers.set(HttpHeaders.acceptHeader, _imageAcceptHeader);

        final remainingBeforeResponse = _remainingTimeout(
          stopwatch,
          currentUri,
        );
        final HttpClientResponse response = await request.close().timeout(
          remainingBeforeResponse,
        );

        // Reject before any body drain. The finally block discards this lease.
        final contentLength = response.contentLength;
        if (contentLength > _maxImageBytes) {
          throw ImageCacheException(
            'Image content length $contentLength exceeds limit $_maxImageBytes bytes.',
            uri: currentUri,
          );
        }

        final statusCode = response.statusCode;
        if (_isRedirectStatus(statusCode)) {
          final locationValues = response.headers[HttpHeaders.locationHeader];
          if (redirectCount >= _maxAllowedRedirects) {
            throw ImageCacheException(
              'Too many redirects (status $statusCode).',
              uri: currentUri,
            );
          }
          if (locationValues == null ||
              locationValues.length != 1 ||
              locationValues.first.trim().isEmpty) {
            throw ImageCacheException(
              'Redirect response has missing or ambiguous Location header (status $statusCode).',
              uri: currentUri,
            );
          }

          final nextUri = _resolveAndValidateRedirectUri(
            siteContext: siteContext,
            currentUri: currentUri,
            location: locationValues.first,
            allowAiColorSource: allowAiColorSource,
          );
          if (!visitedUris.add(nextUri.toString())) {
            throw ImageCacheException('Redirect loop detected.', uri: nextUri);
          }

          final drained =
              contentLength >= 0 &&
              contentLength <= _maxRedirectDrainBytes &&
              await _drainBoundedQuietly(
                response,
                stopwatch,
                maxBytes: _maxRedirectDrainBytes,
              );
          if (!drained) {
            final oldLease = lease;
            lease = null;
            if (oldLease != null) {
              _releaseHttpClient(oldLease, reusable: false);
            }
            lease = _borrowHttpClient(poolKey, allowReuse: false);
            activeClient = lease.client;
          }
          currentUri = nextUri;
          continue;
        }

        if (statusCode != HttpStatus.ok) {
          throw ImageCacheException(
            'Unexpected HTTP status $statusCode.',
            uri: currentUri,
          );
        }

        final contentTypes = response.headers[HttpHeaders.contentTypeHeader];
        if (contentTypes != null) {
          for (final rawContentType in contentTypes) {
            if (rawContentType.trim().isEmpty) {
              continue;
            }
            final mediaType = rawContentType
                .split(';')
                .first
                .trim()
                .toLowerCase();
            if (_rejectedContentTypes.contains(mediaType) ||
                mediaType.startsWith('text/')) {
              throw ImageCacheException(
                'Unexpected non-image Content-Type: $mediaType.',
                uri: currentUri,
              );
            }
          }
        }

        final remainingForBody = _remainingTimeout(stopwatch, currentUri);
        final bytes = await _readResponseBytes(
          response: response,
          timeout: remainingForBody,
          maxBytes: _maxImageBytes,
          uri: currentUri,
        );

        if (bytes.isEmpty) {
          throw ImageCacheException(
            'Image response body is empty.',
            uri: currentUri,
          );
        }

        completedNormally = true;
        return bytes;
      }
    } on ImageCacheException {
      rethrow;
    } on TimeoutException catch (e, stackTrace) {
      Error.throwWithStackTrace(
        ImageCacheException(
          'Image request timed out after ${_requestTimeout.inMilliseconds}ms.',
          uri: currentUri,
          cause: e,
        ),
        stackTrace,
      );
    } catch (e, stackTrace) {
      // If a reused keep-alive connection was closed remotely before serving
      // the GET request, discard the stale client and retry once on a fresh
      // client within the remaining request timeout budget.
      final canRetryStaleReuse =
          attempt == 0 &&
          (lease?.reused ?? false) &&
          (e is SocketException || e is HttpException) &&
          _requestTimeout - stopwatch.elapsed > Duration.zero;
      if (canRetryStaleReuse) {
        continue;
      }
      Error.throwWithStackTrace(
        ImageCacheException(
          'Failed to download image.',
          uri: currentUri,
          cause: e,
        ),
        stackTrace,
      );
    } finally {
      if (lease != null) {
        _releaseHttpClient(lease, reusable: completedNormally);
      }
    }
  }
}

Duration _remainingTimeout(Stopwatch stopwatch, Uri uri) {
  final remaining = _requestTimeout - stopwatch.elapsed;
  if (remaining <= Duration.zero) {
    throw ImageCacheException(
      'Image request timed out after ${_requestTimeout.inMilliseconds}ms.',
      uri: uri,
    );
  }
  return remaining;
}

/// Attempts to drain a small redirect response body so the underlying
/// keep-alive connection can be reused. Returns `true` only when the stream
/// completes cleanly within [maxBytes] and the bounded drain timeout.
Future<bool> _drainBoundedQuietly(
  HttpClientResponse response,
  Stopwatch stopwatch, {
  required int maxBytes,
}) async {
  final remaining = _requestTimeout - stopwatch.elapsed;
  if (remaining <= Duration.zero) {
    return false;
  }
  final drainTimeout = remaining < _redirectDrainTimeout
      ? remaining
      : _redirectDrainTimeout;
  final completer = Completer<bool>();
  var totalBytes = 0;
  late final StreamSubscription<List<int>> subscription;
  late final Timer timer;

  void finish(bool drained) {
    if (completer.isCompleted) {
      return;
    }
    timer.cancel();
    if (!drained) {
      unawaited(subscription.cancel().catchError((_) {}));
    }
    completer.complete(drained);
  }

  timer = Timer(drainTimeout, () => finish(false));
  try {
    subscription = response.listen(
      (List<int> chunk) {
        totalBytes += chunk.length;
        if (totalBytes > maxBytes) {
          finish(false);
        }
      },
      onError: (Object _, StackTrace _) => finish(false),
      onDone: () => finish(true),
      cancelOnError: true,
    );
  } catch (_) {
    timer.cancel();
    return false;
  }
  return completer.future;
}

Future<Uint8List> _readResponseBytes({
  required HttpClientResponse response,
  required Duration timeout,
  required int maxBytes,
  required Uri uri,
}) {
  final completer = Completer<Uint8List>();
  final builder = BytesBuilder(copy: false);
  late final StreamSubscription<List<int>> subscription;
  late final Timer timer;

  void finishError(Object error, [StackTrace? stackTrace]) {
    if (completer.isCompleted) {
      return;
    }
    timer.cancel();
    unawaited(subscription.cancel().catchError((_) {}));
    completer.completeError(error, stackTrace);
  }

  timer = Timer(timeout, () {
    finishError(
      TimeoutException('Timed out reading image response body.', timeout),
    );
  });

  subscription = response.listen(
    (List<int> chunk) {
      if (completer.isCompleted) {
        return;
      }
      if (builder.length + chunk.length > maxBytes) {
        finishError(
          ImageCacheException(
            'Image payload exceeds maximum size of $maxBytes bytes.',
            uri: uri,
          ),
        );
        return;
      }
      builder.add(chunk);
    },
    onError: (Object error, StackTrace stackTrace) {
      finishError(error, stackTrace);
    },
    onDone: () {
      if (completer.isCompleted) {
        return;
      }
      timer.cancel();
      completer.complete(builder.takeBytes());
    },
    cancelOnError: true,
  );

  return completer.future;
}

bool _isRedirectStatus(int statusCode) {
  return statusCode == HttpStatus.movedPermanently ||
      statusCode == HttpStatus.found ||
      statusCode == HttpStatus.seeOther ||
      statusCode == HttpStatus.temporaryRedirect ||
      statusCode == HttpStatus.permanentRedirect;
}

Future<({int width, int height})> _decodeDimensions(
  Uint8List bytes, {
  required bool ignoreFormat,
  required Uri uri,
}) async {
  ui.ImmutableBuffer? buffer;
  ui.ImageDescriptor? descriptor;
  try {
    buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    final width = descriptor.width;
    final height = descriptor.height;
    if (width <= 0 || height <= 0) {
      throw ImageCacheException(
        'Decoded image has invalid dimensions ${width}x$height.',
        uri: uri,
      );
    }
    return (width: width, height: height);
  } catch (e) {
    if (ignoreFormat) {
      return (width: 0, height: 0);
    }
    if (e is ImageCacheException) {
      rethrow;
    }
    throw ImageCacheException(
      'Failed to decode image format or dimensions.',
      uri: uri,
      cause: e,
    );
  } finally {
    descriptor?.dispose();
    buffer?.dispose();
  }
}

@visibleForTesting
({int? targetWidth, int? targetHeight}) computeValidationDecodeSizeForTest({
  required int width,
  required int height,
  int? requestedWidth,
}) => _computeValidationDecodeSize(
  width: width,
  height: height,
  requestedWidth: requestedWidth,
);

({int? targetWidth, int? targetHeight}) _computeValidationDecodeSize({
  required int width,
  required int height,
  int? requestedWidth,
}) {
  var maxEdge = _maxValidationDecodeEdge;
  if (requestedWidth != null &&
      requestedWidth > 0 &&
      requestedWidth < maxEdge) {
    maxEdge = requestedWidth;
  }
  if (width <= maxEdge && height <= maxEdge) {
    return (targetWidth: null, targetHeight: null);
  }
  if (width >= height) {
    final scaledHeight = (height * maxEdge / width).round();
    return (
      targetWidth: maxEdge,
      targetHeight: scaledHeight < 1 ? 1 : scaledHeight,
    );
  }
  final scaledWidth = (width * maxEdge / height).round();
  return (
    targetWidth: scaledWidth < 1 ? 1 : scaledWidth,
    targetHeight: maxEdge,
  );
}

Future<bool> _canDecodeImageFrame(Uint8List bytes, {int? targetWidth}) async {
  ui.ImmutableBuffer? buffer;
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  ui.Image? image;
  try {
    buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    final width = descriptor.width;
    final height = descriptor.height;
    if (width <= 0 || height <= 0) {
      return false;
    }
    final target = _computeValidationDecodeSize(
      width: width,
      height: height,
      requestedWidth: targetWidth,
    );
    codec = await descriptor.instantiateCodec(
      targetWidth: target.targetWidth,
      targetHeight: target.targetHeight,
    );
    final frame = await codec.getNextFrame();
    image = frame.image;
    return image.width > 0 && image.height > 0;
  } catch (_) {
    return false;
  } finally {
    image?.dispose();
    codec?.dispose();
    descriptor?.dispose();
    buffer?.dispose();
  }
}

String _detectImageExtension(Uint8List bytes, String uriPath) {
  if (bytes.length >= 8 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47 &&
      bytes[4] == 0x0D &&
      bytes[5] == 0x0A &&
      bytes[6] == 0x1A &&
      bytes[7] == 0x0A) {
    return '.png';
  }
  if (bytes.length >= 3 &&
      bytes[0] == 0xFF &&
      bytes[1] == 0xD8 &&
      bytes[2] == 0xFF) {
    return '.jpg';
  }
  if (bytes.length >= 6 &&
      bytes[0] == 0x47 && // G
      bytes[1] == 0x49 && // I
      bytes[2] == 0x46 && // F
      bytes[3] == 0x38 && // 8
      (bytes[4] == 0x37 || bytes[4] == 0x39) && // 7 or 9
      bytes[5] == 0x61) {
    // a
    return '.gif';
  }
  if (bytes.length >= 12 &&
      bytes[0] == 0x52 && // R
      bytes[1] == 0x49 && // I
      bytes[2] == 0x46 && // F
      bytes[3] == 0x46 && // F
      bytes[8] == 0x57 && // W
      bytes[9] == 0x45 && // E
      bytes[10] == 0x42 && // B
      bytes[11] == 0x50) {
    // P
    return '.webp';
  }
  if (bytes.length >= 2 && bytes[0] == 0x42 && bytes[1] == 0x4D) {
    return '.bmp';
  }
  if (bytes.length >= 12 &&
      bytes[4] == 0x66 && // f
      bytes[5] == 0x74 && // t
      bytes[6] == 0x79 && // y
      bytes[7] == 0x70 && // p
      bytes[8] == 0x61 && // a
      bytes[9] == 0x76 && // v
      bytes[10] == 0x69 && // i
      (bytes[11] == 0x66 || bytes[11] == 0x73)) {
    // f or s
    return '.avif';
  }

  final pathExt = p.extension(uriPath).toLowerCase();
  if (_allowedImageExtensions.contains(pathExt)) {
    return pathExt == '.jpeg' ? '.jpg' : pathExt;
  }
  return '.img';
}

Future<({File tempFile, int mtimeMs})> _stageTempFile({
  required Directory cacheDir,
  required String cacheKey,
  required List<int> bytes,
  required DateTime timestamp,
}) async {
  final tempName = '$_tempPrefix${cacheKey}_${++_tempFileSequence}.part';
  final tempFile = File(p.join(cacheDir.path, tempName));
  try {
    await tempFile.writeAsBytes(bytes, flush: true);
    try {
      await tempFile.setLastModified(timestamp);
    } catch (_) {
      // Ignore mtime errors on restricted filesystems.
    }
    final stat = await tempFile.stat();
    final mtimeMs = stat.type == FileSystemEntityType.file
        ? stat.modified.millisecondsSinceEpoch
        : timestamp.millisecondsSinceEpoch;
    return (tempFile: tempFile, mtimeMs: mtimeMs);
  } catch (_) {
    await _deleteFileQuietly(tempFile);
    rethrow;
  }
}

Future<int> _renameStagedFile({
  required File tempFile,
  required String targetPath,
  required int fallbackMtimeMs,
}) async {
  try {
    await tempFile.rename(targetPath);
  } on FileSystemException {
    final existing = File(targetPath);
    if (await existing.exists()) {
      await existing.delete();
    }
    await tempFile.rename(targetPath);
  }

  final stat = await File(targetPath).stat();
  if (stat.type == FileSystemEntityType.file) {
    return stat.modified.millisecondsSinceEpoch;
  }
  return fallbackMtimeMs;
}

Future<int> _writeFileAtomically({
  required Directory cacheDir,
  required String cacheKey,
  required String targetPath,
  required List<int> bytes,
  required DateTime timestamp,
}) async {
  final staged = await _stageTempFile(
    cacheDir: cacheDir,
    cacheKey: cacheKey,
    bytes: bytes,
    timestamp: timestamp,
  );
  try {
    return await _renameStagedFile(
      tempFile: staged.tempFile,
      targetPath: targetPath,
      fallbackMtimeMs: staged.mtimeMs,
    );
  } catch (_) {
    await _deleteFileQuietly(staged.tempFile);
    rethrow;
  }
}

List<_CacheIndexEntry> _selectOverflowVictimsUnlocked(
  Directory cacheDir, {
  String? protectedKey,
  Set<String> protectedKeys = const <String>{},
  Set<String> skipKeys = const <String>{},
}) {
  final index = _activeIndexFor(cacheDir);
  if (index == null || index.totalBytes <= _maxCacheBytes) {
    return const <_CacheIndexEntry>[];
  }

  final victims = <_CacheIndexEntry>[];
  while (index.totalBytes > _maxCacheBytes) {
    final candidate = index.peekOldestEvictable(
      protectedKey: protectedKey,
      protectedKeys: protectedKeys,
      skipKeys: skipKeys,
    );
    if (candidate == null) {
      break;
    }

    final pending = _pendingTouches[(cacheDir.path, candidate.cacheKey)];
    if (pending != null && _matchesIndexTouch(pending, candidate)) {
      index.updateAccess(
        cacheKey: candidate.cacheKey,
        accessedAt: pending.accessedAt,
      );
      continue;
    }

    index.remove(candidate.cacheKey);
    _pendingTouches.remove((cacheDir.path, candidate.cacheKey));
    _recordDeltaRemove(cacheDir.path, candidate.cacheKey);
    victims.add(candidate);
  }

  return victims;
}

Future<({bool needsReconcile})> _evictOverflowVictimsOutsideLock({
  required Directory cacheDir,
  required List<_CacheIndexEntry> initialVictims,
  String? protectedKey,
  Set<String> protectedKeys = const <String>{},
  required bool allowReconcileRequest,
}) async {
  var victims = initialVictims;
  final failedKeys = <String>{};

  while (victims.isNotEmpty) {
    final failedThisRound = <_CacheIndexEntry>[];
    await _runBoundedConcurrency<_CacheIndexEntry>(
      victims,
      concurrency: _cacheScanConcurrency,
      task: (candidate) async {
        // Avoid deleting a key that was concurrently replaced after victim
        // selection released _maintenanceLock.
        final currentMeta = await _readMetaFile(
          File(_metaFilePath(cacheDir, candidate.cacheKey)),
        );
        if (currentMeta != null &&
            (currentMeta.updatedAt != candidate.updatedAt ||
                currentMeta.fileName != candidate.fileName ||
                currentMeta.size != candidate.size)) {
          return;
        }

        File? dataFile;
        if (candidate.fileName.isNotEmpty &&
            p.basename(candidate.fileName) == candidate.fileName) {
          final dataPath = p.normalize(
            p.join(cacheDir.path, candidate.fileName),
          );
          if (p.isWithin(cacheDir.path, dataPath)) {
            final entityType = await FileSystemEntity.type(
              dataPath,
              followLinks: false,
            );
            if (entityType == FileSystemEntityType.file ||
                entityType == FileSystemEntityType.notFound) {
              dataFile = File(dataPath);
            }
          }
        }

        final deleted = await _deleteEntryFilesSafe(
          cacheDir,
          candidate.cacheKey,
          dataFile,
        );
        if (!deleted) {
          failedThisRound.add(candidate);
        }
      },
    );

    if (failedThisRound.isEmpty) {
      return (needsReconcile: false);
    }

    if (allowReconcileRequest) {
      await _runMaintenance(() async {
        _cacheIndex = null;
        _markDeltaLogsTainted(cacheDir.path);
      });
      return (needsReconcile: true);
    }

    for (final entry in failedThisRound) {
      failedKeys.add(entry.cacheKey);
    }

    victims = await _runMaintenance<List<_CacheIndexEntry>>(() async {
      final index = _activeIndexFor(cacheDir);
      if (index == null) {
        return const <_CacheIndexEntry>[];
      }
      for (final entry in failedThisRound) {
        if (index[entry.cacheKey] == null) {
          index.upsert(entry);
          _recordDeltaUpsert(cacheDir.path, entry);
        }
      }
      return _selectOverflowVictimsUnlocked(
        cacheDir,
        protectedKey: protectedKey,
        protectedKeys: protectedKeys,
        skipKeys: failedKeys,
      );
    });
  }

  return (needsReconcile: false);
}

Future<bool> _cleanAllUnlocked(Directory cacheDir) async {
  var allRemoved = true;
  await for (final entity in cacheDir.list(
    recursive: false,
    followLinks: false,
  )) {
    final normalizedPath = p.normalize(entity.path);
    if (!p.isWithin(cacheDir.path, normalizedPath)) {
      continue;
    }
    if (entity is File) {
      if (!await _deleteFileQuietly(entity)) {
        allRemoved = false;
      }
    }
  }
  return allRemoved;
}

Future<void> _runBoundedConcurrency<T>(
  List<T> items, {
  required int concurrency,
  required Future<void> Function(T item) task,
  bool Function()? shouldContinue,
}) async {
  if (items.isEmpty) {
    return;
  }
  final workerCount = items.length < concurrency ? items.length : concurrency;
  var nextIndex = 0;

  Future<void> worker() async {
    while (true) {
      if (shouldContinue != null && !shouldContinue()) {
        return;
      }
      final index = nextIndex++;
      if (index >= items.length) {
        return;
      }
      await task(items[index]);
    }
  }

  await Future.wait<void>(
    List<Future<void>>.generate(workerCount, (_) => worker()),
  );
}

Future<int> _calculateCacheSizeConcurrent(Directory cacheDir) async {
  if (!await cacheDir.exists()) {
    return 0;
  }
  final files = <File>[];
  try {
    await for (final entity in cacheDir.list(
      recursive: false,
      followLinks: false,
    )) {
      final normalizedPath = p.normalize(entity.path);
      if (!p.isWithin(cacheDir.path, normalizedPath)) {
        continue;
      }
      if (entity is! File) {
        // Match _cleanAllUnlocked scope: ignore symlinks and foreign subdirectories.
        continue;
      }
      files.add(entity);
    }
  } on FileSystemException {
    return 0;
  }

  var totalBytes = 0;
  await _runBoundedConcurrency<File>(
    files,
    concurrency: _cacheScanConcurrency,
    task: (file) async {
      try {
        final stat = await file.stat();
        if (stat.type == FileSystemEntityType.file && stat.size > 0) {
          totalBytes += stat.size;
        }
      } on FileSystemException {
        // Ignore files removed concurrently outside maintenance.
      }
    },
  );
  return totalBytes;
}

Future<_CacheDirectorySnapshot?> _scanCacheDirectoryConcurrent(
  Directory cacheDir, {
  bool Function()? shouldContinue,
}) async {
  final Stream<FileSystemEntity> listing;
  try {
    listing = cacheDir.list(recursive: false, followLinks: false);
  } on FileSystemException {
    return null;
  }

  final metaFiles = <File>[];
  try {
    await for (final entity in listing) {
      if (shouldContinue != null && !shouldContinue()) {
        return null;
      }
      final normalizedPath = p.normalize(entity.path);
      if (!p.isWithin(cacheDir.path, normalizedPath)) {
        continue;
      }
      if (entity is! File) {
        // Never follow or delete symlinks or foreign subdirectories.
        continue;
      }
      final name = p.basename(normalizedPath);
      if (name.endsWith(_metaSuffix)) {
        metaFiles.add(entity);
      }
    }
  } on FileSystemException {
    return null;
  }

  if (shouldContinue != null && !shouldContinue()) {
    return null;
  }

  final entries = <_ScannedCacheEntry>[];

  await _runBoundedConcurrency<File>(
    metaFiles,
    concurrency: _cacheScanConcurrency,
    shouldContinue: shouldContinue,
    task: (entity) async {
      final normalizedPath = p.normalize(entity.path);
      final name = p.basename(normalizedPath);
      final cacheKey = name.substring(0, name.length - _metaSuffix.length);
      final meta = await _readMetaFile(entity);
      if (meta == null ||
          cacheKey.isEmpty ||
          p.basename(meta.fileName) != meta.fileName) {
        return;
      }

      final dataPath = p.normalize(p.join(cacheDir.path, meta.fileName));
      if (!p.isWithin(cacheDir.path, dataPath)) {
        return;
      }

      final dataFile = File(dataPath);
      final FileStat stat;
      try {
        stat = await dataFile.stat();
      } on FileSystemException {
        return;
      }
      if (stat.type != FileSystemEntityType.file || stat.size <= 0) {
        return;
      }

      final effectiveAccessedAt = _effectiveAccessedAt(
        cacheDir: cacheDir,
        cacheKey: cacheKey,
        meta: meta,
        diskMtimeMs: stat.modified.millisecondsSinceEpoch,
      );
      entries.add(
        _ScannedCacheEntry(
          cacheKey: cacheKey,
          meta: meta,
          size: stat.size,
          effectiveAccessedAt: effectiveAccessedAt,
        ),
      );
    },
  );

  if (shouldContinue != null && !shouldContinue()) {
    return null;
  }

  return _CacheDirectorySnapshot(entries: entries);
}

bool _isHydrationTaskActive(_HydrationTask task) {
  if (task.epoch != _cleanupEpoch) {
    return false;
  }
  try {
    return _resolveCacheDir().path == task.path;
  } on StateError {
    return false;
  }
}

_HydrationTask _getOrCreateHydrationTask(
  Directory cacheDir, {
  required String protectedKey,
}) {
  final existing = _activeHydration;
  if (existing != null &&
      existing.path == cacheDir.path &&
      existing.epoch == _cleanupEpoch) {
    existing.latestProtectedKey = protectedKey;
    return existing;
  }
  final deltaLog = _CacheMutationDeltaLog(
    path: cacheDir.path,
    epoch: _cleanupEpoch,
  );
  _activeDeltaLogs.add(deltaLog);
  final task = _HydrationTask(
    cacheDir: cacheDir,
    path: cacheDir.path,
    epoch: _cleanupEpoch,
    deltaLog: deltaLog,
    latestProtectedKey: protectedKey,
  );
  _activeHydration = task;
  return task;
}

Future<void> _runHydrationTask(_HydrationTask task) async {
  try {
    if (!_isHydrationTaskActive(task)) {
      return;
    }
    final snapshot = await _scanCacheDirectoryConcurrent(
      task.cacheDir,
      shouldContinue: () => _isHydrationTaskActive(task),
    );
    if (snapshot == null || !_isHydrationTaskActive(task)) {
      return;
    }
    var overflowVictims = <_CacheIndexEntry>[];
    await _runMaintenance(() async {
      if (!_isHydrationTaskActive(task) || task.deltaLog.tainted) {
        return;
      }
      final nextIndex = _buildIndexFromSnapshot(task.path, snapshot);
      _applyDeltaLogToIndex(nextIndex, task.deltaLog);
      _applyPendingTouchesToIndex(nextIndex, task.path);
      _cacheIndex = nextIndex;
      if (nextIndex.totalBytes > _maxCacheBytes) {
        overflowVictims = _selectOverflowVictimsUnlocked(
          task.cacheDir,
          protectedKey: task.latestProtectedKey,
          protectedKeys: task.deltaLog.writtenKeys,
        );
      }
    });
    if (overflowVictims.isNotEmpty && _isHydrationTaskActive(task)) {
      await _evictOverflowVictimsOutsideLock(
        cacheDir: task.cacheDir,
        initialVictims: overflowVictims,
        protectedKey: task.latestProtectedKey,
        protectedKeys: task.deltaLog.writtenKeys,
        allowReconcileRequest: false,
      );
    }
  } catch (_) {
    // Best-effort background hydration; subsequent writes can retry.
  } finally {
    _activeDeltaLogs.remove(task.deltaLog);
    if (identical(_activeHydration, task)) {
      _activeHydration = null;
    }
  }
}

Future<void> _reconcileCacheIndex(
  Directory cacheDir, {
  required String protectedKey,
}) async {
  final task = _getOrCreateHydrationTask(cacheDir, protectedKey: protectedKey);
  task.ensureStarted();
  final future = task.future;
  if (future != null) {
    await future;
  }
}

void _recordDeltaUpsert(String dirPath, _CacheIndexEntry entry) {
  if (_activeDeltaLogs.isEmpty) {
    return;
  }
  final epoch = _cleanupEpoch;
  for (final log in _activeDeltaLogs) {
    if (log.path == dirPath && log.epoch == epoch) {
      log.recordUpsert(entry);
    }
  }
}

void _recordDeltaRemove(String dirPath, String cacheKey) {
  if (_activeDeltaLogs.isEmpty) {
    return;
  }
  final epoch = _cleanupEpoch;
  for (final log in _activeDeltaLogs) {
    if (log.path == dirPath && log.epoch == epoch) {
      log.recordRemove(cacheKey);
    }
  }
}

void _recordDeltaTouch(
  String dirPath, {
  required String cacheKey,
  required String fileName,
  required int updatedAt,
  required int size,
  required int accessedAt,
  int? fileMtime,
}) {
  if (_activeDeltaLogs.isEmpty) {
    return;
  }
  final epoch = _cleanupEpoch;
  for (final log in _activeDeltaLogs) {
    if (log.path == dirPath && log.epoch == epoch) {
      log.recordTouch(
        cacheKey: cacheKey,
        fileName: fileName,
        updatedAt: updatedAt,
        size: size,
        accessedAt: accessedAt,
        fileMtime: fileMtime,
      );
    }
  }
}

void _markDeltaLogsTainted(String dirPath) {
  if (_activeDeltaLogs.isEmpty) {
    return;
  }
  final epoch = _cleanupEpoch;
  for (final log in _activeDeltaLogs) {
    if (log.path == dirPath && log.epoch == epoch) {
      log.tainted = true;
    }
  }
}

void _applyDeltaLogToIndex(_CacheIndex index, _CacheMutationDeltaLog deltaLog) {
  for (final mapEntry in deltaLog.deltas.entries) {
    final cacheKey = mapEntry.key;
    final delta = mapEntry.value;
    switch (delta.kind) {
      case _CacheKeyDeltaKind.upsert:
        final entry = delta.entry!;
        final existing = index[cacheKey];
        if (existing != null &&
            existing.fileName == entry.fileName &&
            existing.updatedAt == entry.updatedAt &&
            existing.size == entry.size &&
            existing.accessedAt > entry.accessedAt) {
          index.upsert(
            entry.copyWith(
              accessedAt: existing.accessedAt,
              fileMtime: existing.fileMtime,
            ),
          );
        } else {
          index.upsert(entry);
        }
      case _CacheKeyDeltaKind.remove:
        index.remove(cacheKey);
      case _CacheKeyDeltaKind.touch:
        final existing = index[cacheKey];
        if (existing != null &&
            delta.matchesEntry(
              fileName: existing.fileName,
              updatedAt: existing.updatedAt,
              size: existing.size,
            )) {
          index.updateAccess(
            cacheKey: cacheKey,
            accessedAt: delta.accessedAt!,
            fileMtime: delta.fileMtime,
          );
        }
    }
  }
}

void _applyPendingTouchesToIndex(_CacheIndex index, String dirPath) {
  if (_pendingTouches.isEmpty) {
    return;
  }
  for (final mapEntry in _pendingTouches.entries) {
    if (mapEntry.key.$1 != dirPath) {
      continue;
    }
    final cacheKey = mapEntry.key.$2;
    final pending = mapEntry.value;
    final existing = index[cacheKey];
    if (existing != null && _matchesIndexTouch(pending, existing)) {
      index.updateAccess(cacheKey: cacheKey, accessedAt: pending.accessedAt);
    }
  }
}

int _effectiveAccessedAt({
  required Directory cacheDir,
  required String cacheKey,
  required _CacheEntryMeta meta,
  required int diskMtimeMs,
}) {
  final pending = _pendingTouches[(cacheDir.path, cacheKey)];
  if (pending != null && _matchesTouch(pending, meta, diskMtimeMs)) {
    return pending.accessedAt;
  }
  return _resolveEffectiveTimestampMs(meta: meta, diskMtimeMs: diskMtimeMs);
}

int _resolveEffectiveTimestampMs({
  required _CacheEntryMeta meta,
  required int diskMtimeMs,
}) {
  // If an external caller (or test) explicitly changed the file's mtime to an
  // earlier timestamp than what we recorded after writing/touching, honor it.
  if (meta.fileMtime > 0 && diskMtimeMs != meta.fileMtime) {
    if (diskMtimeMs < meta.accessedAt) {
      return diskMtimeMs;
    }
  }
  return meta.accessedAt;
}

String _metaFilePath(Directory cacheDir, String cacheKey) {
  return p.normalize(p.join(cacheDir.path, '$cacheKey$_metaSuffix'));
}

Future<_CacheEntryMeta?> _readMetaFile(File metaFile) async {
  try {
    if (!await metaFile.exists()) {
      return null;
    }
    final content = await metaFile.readAsString();
    final decoded = jsonDecode(content);
    if (decoded is! Map) {
      return null;
    }
    return _CacheEntryMeta.fromJson(decoded);
  } catch (_) {
    return null;
  }
}

// Only the invalidation needs to join maintenance. Metadata reads and
// payload validation for unrelated keys can still run concurrently.
Future<void> _discardInvalidEntry(
  Directory cacheDir,
  String cacheKey,
  File? dataFile, {
  required _CacheEntryMeta expectedMeta,
}) {
  return _runMaintenance(() async {
    final currentMeta = await _readMetaFile(
      File(_metaFilePath(cacheDir, cacheKey)),
    );
    if (currentMeta != null &&
        (currentMeta.fileName != expectedMeta.fileName ||
            currentMeta.updatedAt != expectedMeta.updatedAt ||
            currentMeta.size != expectedMeta.size ||
            currentMeta.width != expectedMeta.width ||
            currentMeta.height != expectedMeta.height)) {
      return;
    }
    final removed = await _deleteEntryFilesSafe(cacheDir, cacheKey, dataFile);
    if (removed) {
      _activeIndexFor(cacheDir)?.remove(cacheKey);
      _recordDeltaRemove(cacheDir.path, cacheKey);
    } else {
      _cacheIndex = null;
      _markDeltaLogsTainted(cacheDir.path);
    }
  });
}

// Either missing file removes the pair from the payload budget. A leftover
// orphan is still included in imageCacheSizeBytes and handled by cleanup.
Future<bool> _deleteEntryFilesSafe(
  Directory cacheDir,
  String cacheKey,
  File? dataFile,
) async {
  _pendingTouches.remove((cacheDir.path, cacheKey));
  var removed = false;
  if (dataFile != null &&
      p.isWithin(cacheDir.path, p.normalize(dataFile.path))) {
    removed = await _deleteFileQuietly(dataFile);
  }
  final metaFile = File(_metaFilePath(cacheDir, cacheKey));
  if (p.isWithin(cacheDir.path, metaFile.path)) {
    final metaRemoved = await _deleteFileQuietly(metaFile);
    return removed || metaRemoved;
  }
  return removed;
}

Future<bool> _deleteFileQuietly(File file) async {
  try {
    if (await file.exists()) {
      await file.delete();
    }
    return true;
  } on FileSystemException {
    return false;
  }
}

Uri _resolveAndValidateImageUri(
  _SiteContext siteContext,
  String rawUrl, {
  bool allowAiColorSource = false,
}) {
  final trimmed = rawUrl.trim();
  if (trimmed.isEmpty) {
    throw ImageCacheException('Image URL must not be empty.');
  }
  if (_controlCharsPattern.hasMatch(trimmed) || trimmed.contains('\\')) {
    throw ImageCacheException(
      'Image URL contains forbidden control characters.',
    );
  }

  final String normalizedInput;
  if (trimmed.startsWith('//')) {
    normalizedInput = 'https:$trimmed';
  } else {
    normalizedInput = trimmed;
  }

  final Uri parsed;
  try {
    parsed = Uri.parse(normalizedInput);
  } on FormatException catch (e) {
    throw ImageCacheException('Malformed image URL.', cause: e);
  }

  final Uri resolved;
  if (parsed.hasScheme) {
    resolved = parsed;
  } else {
    resolved = siteContext.baseUri.resolveUri(parsed);
  }

  return _validateAllowedImageUri(
    siteContext: siteContext,
    uri: resolved,
    allowAiColorSource: allowAiColorSource,
  );
}

Uri _resolveAndValidateRedirectUri({
  required _SiteContext siteContext,
  required Uri currentUri,
  required String location,
  bool allowAiColorSource = false,
}) {
  final trimmed = location.trim();
  if (trimmed.isEmpty ||
      _controlCharsPattern.hasMatch(trimmed) ||
      trimmed.contains('\\')) {
    throw ImageCacheException(
      'Invalid redirect Location header.',
      uri: currentUri,
    );
  }

  final String normalizedLocation = trimmed.startsWith('//')
      ? 'https:$trimmed'
      : trimmed;

  final Uri parsed;
  try {
    parsed = Uri.parse(normalizedLocation);
  } on FormatException catch (e) {
    throw ImageCacheException(
      'Malformed redirect Location URL.',
      uri: currentUri,
      cause: e,
    );
  }

  final Uri resolved = parsed.hasScheme
      ? parsed
      : currentUri.resolveUri(parsed);

  return _validateAllowedImageUri(
    siteContext: siteContext,
    uri: resolved,
    allowAiColorSource: allowAiColorSource,
  );
}

Uri _validateAllowedImageUri({
  required _SiteContext siteContext,
  required Uri uri,
  bool allowAiColorSource = false,
}) {
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'https') {
    throw ImageCacheException(
      'Only HTTPS image URLs are allowed (got "$scheme").',
      uri: uri,
    );
  }

  if (uri.userInfo.isNotEmpty) {
    throw ImageCacheException(
      'Image URL must not contain userInfo credentials.',
      uri: uri,
    );
  }

  if (uri.hasPort && uri.port != 443) {
    throw ImageCacheException(
      'Non-standard HTTPS port ${uri.port} is not allowed.',
      uri: uri,
    );
  }

  final host = uri.host.toLowerCase();
  if (!_isValidPublicHostname(host)) {
    throw ImageCacheException('Invalid or disallowed host "$host".', uri: uri);
  }

  if (!allowAiColorSource && !siteContext.isAllowedImageHost(host)) {
    throw ImageCacheException(
      'Host "$host" is not in the allowed site or image CDN domain list.',
      uri: uri,
    );
  }

  if (allowAiColorSource) {
    // Keep the API-provided URI byte-for-byte equivalent at the transport
    // layer: signed query strings must not be rebuilt or stripped before GET.
    return uri;
  }

  // Preserve the established canonical form for ordinary image callers.
  return Uri(
    scheme: 'https',
    host: host,
    path: uri.path.isEmpty ? '/' : uri.path,
    query: uri.hasQuery ? uri.query : null,
  );
}

String _deriveCacheKey(Uri uri) {
  final canonical = _canonicalizeUriForCache(uri);
  return sha256.convert(utf8.encode(canonical)).toString();
}

String _canonicalizeUriForCache(Uri uri) {
  final host = uri.host.toLowerCase();
  final path = uri.path.isEmpty ? '/' : uri.path;

  final keptParams = <String, List<String>>{};
  if (uri.hasQuery) {
    for (final entry in uri.queryParametersAll.entries) {
      if (_isVolatileQueryParam(entry.key)) {
        continue;
      }
      final values = List<String>.from(entry.value)..sort();
      keptParams[entry.key] = values;
    }
  }

  if (keptParams.isEmpty) {
    return 'https://$host$path';
  }

  final sortedKeys = keptParams.keys.toList()..sort();
  final querySegments = <String>[];
  for (final key in sortedKeys) {
    final encodedKey = Uri.encodeQueryComponent(key);
    final values = keptParams[key]!;
    if (values.isEmpty) {
      querySegments.add(encodedKey);
    } else {
      for (final value in values) {
        querySegments.add('$encodedKey=${Uri.encodeQueryComponent(value)}');
      }
    }
  }

  return 'https://$host$path?${querySegments.join('&')}';
}

bool _isVolatileQueryParam(String rawName) {
  final lower = rawName.trim().toLowerCase();
  if (lower.isEmpty) {
    return true;
  }
  if (_volatileQueryParamNames.contains(lower)) {
    return true;
  }
  for (final prefix in _volatileQueryParamPrefixes) {
    if (lower.startsWith(prefix)) {
      return true;
    }
  }
  for (final keyword in _volatileQueryParamKeywords) {
    if (lower.contains(keyword)) {
      return true;
    }
  }
  return false;
}

bool _isValidPublicHostname(String host) =>
    isValidPublicImageHostname(host) && InternetAddress.tryParse(host) == null;

Uri _sanitizeUriForError(Uri uri) {
  if (!uri.hasQuery && !uri.hasFragment && uri.userInfo.isEmpty) {
    return uri;
  }
  if (uri.hasAuthority) {
    return Uri(
      scheme: uri.scheme.isEmpty ? null : uri.scheme,
      host: uri.host,
      port: uri.hasPort ? uri.port : null,
      path: uri.path,
    );
  }
  return Uri(scheme: uri.scheme.isEmpty ? null : uri.scheme, path: uri.path);
}

Object? _sanitizeCauseForError(Object? cause) {
  if (cause == null) {
    return null;
  }
  if (cause is HttpException) {
    return HttpException(
      _scrubSensitiveText(cause.message),
      uri: cause.uri == null ? null : _sanitizeUriForError(cause.uri!),
    );
  }
  if (cause is FormatException) {
    return FormatException(_scrubSensitiveText(cause.message));
  }
  if (cause is TimeoutException) {
    final msg = cause.message;
    return TimeoutException(
      msg == null ? null : _scrubSensitiveText(msg),
      cause.duration,
    );
  }
  final raw = cause.toString();
  final scrubbed = _scrubSensitiveText(raw);
  return scrubbed == raw ? cause : scrubbed;
}

String _scrubSensitiveText(String text) {
  if (text.isEmpty) {
    return text;
  }
  var result = text.replaceAllMapped(_urlInTextPattern, _scrubUrlMatch);
  result = result.replaceAllMapped(
    _relativeQueryInTextPattern,
    (match) => '${match.group(1)}${match.group(2)}',
  );
  result = result.replaceAllMapped(_keyValueInTextPattern, (match) {
    final key = match.group(1)!;
    if (_isVolatileQueryParam(key)) {
      return '<redacted>';
    }
    return match.group(0)!;
  });
  return result;
}

String _scrubUrlMatch(Match match) {
  final full = match.group(0)!;
  var end = full.length;
  while (end > 0) {
    final ch = full[end - 1];
    if (ch == '.' || ch == ',' || ch == ';' || ch == ':') {
      end--;
    } else {
      break;
    }
  }
  final candidate = full.substring(0, end);
  final trailing = full.substring(end);

  if (candidate.startsWith('//')) {
    final parsed = Uri.tryParse('https:$candidate');
    if (parsed != null) {
      final sanitized = _sanitizeUriForError(parsed);
      final portPart = sanitized.hasPort ? ':${sanitized.port}' : '';
      return '//${sanitized.host}$portPart${sanitized.path}$trailing';
    }
    return '${_stripRawUrlSensitiveParts(candidate)}$trailing';
  }

  final parsed = Uri.tryParse(candidate);
  if (parsed != null) {
    return '${_sanitizeUriForError(parsed)}$trailing';
  }
  return '${_stripRawUrlSensitiveParts(candidate)}$trailing';
}

String _stripRawUrlSensitiveParts(String rawUrl) {
  var value = rawUrl;
  final hashIndex = value.indexOf('#');
  if (hashIndex >= 0) {
    value = value.substring(0, hashIndex);
  }
  final queryIndex = value.indexOf('?');
  if (queryIndex >= 0) {
    value = value.substring(0, queryIndex);
  }

  var authorityStart = -1;
  if (value.startsWith('//')) {
    authorityStart = 2;
  } else {
    final schemeSep = value.indexOf('://');
    if (schemeSep >= 0) {
      authorityStart = schemeSep + 3;
    }
  }
  if (authorityStart >= 0 && authorityStart < value.length) {
    final slashIndex = value.indexOf('/', authorityStart);
    final authorityEnd = slashIndex >= 0 ? slashIndex : value.length;
    if (authorityEnd > authorityStart) {
      final atIndex = value.lastIndexOf('@', authorityEnd - 1);
      if (atIndex >= authorityStart) {
        value =
            value.substring(0, authorityStart) + value.substring(atIndex + 1);
      }
    }
  }
  return value;
}

class _SiteContext {
  final Uri baseUri;
  final String siteHost;
  final String referer;
  final Set<String> siteAllowedDomains;

  const _SiteContext({
    required this.baseUri,
    required this.siteHost,
    required this.referer,
    required this.siteAllowedDomains,
  });

  factory _SiteContext.parse(String rawHost) {
    final trimmed = rawHost.trim();
    if (trimmed.isEmpty || _controlCharsPattern.hasMatch(trimmed)) {
      throw ImageCacheException('Site host must be a valid HTTPS URL.');
    }

    final Uri parsed;
    try {
      parsed = Uri.parse(trimmed);
    } on FormatException catch (e) {
      throw ImageCacheException('Malformed site host URL.', cause: e);
    }

    if (parsed.scheme.toLowerCase() != 'https') {
      throw ImageCacheException(
        'Site host must use HTTPS (got "${parsed.scheme}").',
        uri: parsed,
      );
    }
    if (parsed.userInfo.isNotEmpty) {
      throw ImageCacheException(
        'Site host must not contain credentials.',
        uri: parsed,
      );
    }
    if (parsed.hasPort && parsed.port != 443) {
      throw ImageCacheException(
        'Site host must use standard HTTPS port 443.',
        uri: parsed,
      );
    }

    final siteHost = parsed.host.toLowerCase();
    if (!_isValidPublicHostname(siteHost)) {
      throw ImageCacheException(
        'Invalid or disallowed site host "$siteHost".',
        uri: parsed,
      );
    }

    final allowed = deriveAllowedImageSiteDomains(siteHost);

    final baseUri = Uri(scheme: 'https', host: siteHost, path: '/');
    return _SiteContext(
      baseUri: baseUri,
      siteHost: siteHost,
      referer: 'https://$siteHost/',
      siteAllowedDomains: allowed,
    );
  }

  bool isAllowedImageHost(String host) =>
      isAllowedSiteImageHost(host, siteAllowedDomains);
}

class _CacheEntryMeta {
  final String fileName;
  final int width;
  final int height;
  final int size;
  final int updatedAt;
  final int accessedAt;
  final int fileMtime;

  const _CacheEntryMeta({
    required this.fileName,
    required this.width,
    required this.height,
    required this.size,
    required this.updatedAt,
    required this.accessedAt,
    required this.fileMtime,
  });

  static _CacheEntryMeta? fromJson(Map<dynamic, dynamic> json) {
    final fileName = json['file'];
    final width = json['width'];
    final height = json['height'];
    final size = json['size'];
    final updatedAt = json['updatedAt'];
    final accessedAt = json['accessedAt'];
    final fileMtime = json['fileMtime'];

    if (fileName is! String ||
        width is! int ||
        height is! int ||
        size is! int ||
        updatedAt is! int ||
        accessedAt is! int) {
      return null;
    }
    return _CacheEntryMeta(
      fileName: fileName,
      width: width,
      height: height,
      size: size,
      updatedAt: updatedAt,
      accessedAt: accessedAt,
      fileMtime: fileMtime is int ? fileMtime : 0,
    );
  }

  Map<String, Object> toJson() {
    return <String, Object>{
      'file': fileName,
      'width': width,
      'height': height,
      'size': size,
      'updatedAt': updatedAt,
      'accessedAt': accessedAt,
      'fileMtime': fileMtime,
    };
  }

  _CacheEntryMeta copyWith({
    int? width,
    int? height,
    int? accessedAt,
    int? fileMtime,
  }) {
    return _CacheEntryMeta(
      fileName: fileName,
      width: width ?? this.width,
      height: height ?? this.height,
      size: size,
      updatedAt: updatedAt,
      accessedAt: accessedAt ?? this.accessedAt,
      fileMtime: fileMtime ?? this.fileMtime,
    );
  }
}

class _ScannedCacheEntry {
  final String cacheKey;
  final _CacheEntryMeta meta;
  final int size;
  final int effectiveAccessedAt;

  const _ScannedCacheEntry({
    required this.cacheKey,
    required this.meta,
    required this.size,
    required this.effectiveAccessedAt,
  });
}

class _CacheDirectorySnapshot {
  final List<_ScannedCacheEntry> entries;

  const _CacheDirectorySnapshot({required this.entries});
}

class _CacheIndexEntry {
  final String cacheKey;
  final String fileName;
  final int size;
  final int updatedAt;
  final int accessedAt;
  final int fileMtime;

  const _CacheIndexEntry({
    required this.cacheKey,
    required this.fileName,
    required this.size,
    required this.updatedAt,
    required this.accessedAt,
    required this.fileMtime,
  });

  _CacheIndexEntry copyWith({int? accessedAt, int? fileMtime}) {
    return _CacheIndexEntry(
      cacheKey: cacheKey,
      fileName: fileName,
      size: size,
      updatedAt: updatedAt,
      accessedAt: accessedAt ?? this.accessedAt,
      fileMtime: fileMtime ?? this.fileMtime,
    );
  }
}

int _compareCacheIndexEntries(_CacheIndexEntry a, _CacheIndexEntry b) {
  final byAccess = a.accessedAt.compareTo(b.accessedAt);
  if (byAccess != 0) {
    return byAccess;
  }
  final byUpdated = a.updatedAt.compareTo(b.updatedAt);
  if (byUpdated != 0) {
    return byUpdated;
  }
  return a.cacheKey.compareTo(b.cacheKey);
}

class _CacheIndex {
  final String path;
  final Map<String, _CacheIndexEntry> _byKey = <String, _CacheIndexEntry>{};
  final SplayTreeSet<_CacheIndexEntry> _ordered =
      SplayTreeSet<_CacheIndexEntry>(_compareCacheIndexEntries);
  int _totalBytes = 0;

  _CacheIndex(this.path);

  int get totalBytes => _totalBytes;

  _CacheIndexEntry? operator [](String cacheKey) => _byKey[cacheKey];

  void upsert(_CacheIndexEntry entry) {
    final existing = _byKey[entry.cacheKey];
    if (existing != null) {
      _ordered.remove(existing);
      _totalBytes -= existing.size;
    }
    _byKey[entry.cacheKey] = entry;
    _ordered.add(entry);
    _totalBytes += entry.size;
  }

  _CacheIndexEntry? remove(String cacheKey) {
    final existing = _byKey.remove(cacheKey);
    if (existing == null) {
      return null;
    }
    _ordered.remove(existing);
    _totalBytes -= existing.size;
    return existing;
  }

  void updateAccess({
    required String cacheKey,
    required int accessedAt,
    int? fileMtime,
  }) {
    final existing = _byKey[cacheKey];
    if (existing == null) {
      return;
    }
    final nextAccessedAt = accessedAt > existing.accessedAt
        ? accessedAt
        : existing.accessedAt;
    final nextFileMtime = fileMtime ?? existing.fileMtime;
    if (nextAccessedAt == existing.accessedAt &&
        nextFileMtime == existing.fileMtime) {
      return;
    }
    _ordered.remove(existing);
    final updated = existing.copyWith(
      accessedAt: nextAccessedAt,
      fileMtime: nextFileMtime,
    );
    _byKey[cacheKey] = updated;
    _ordered.add(updated);
  }

  _CacheIndexEntry? peekOldestEvictable({
    String? protectedKey,
    Set<String> protectedKeys = const <String>{},
    Set<String> skipKeys = const <String>{},
  }) {
    for (final entry in _ordered) {
      if (entry.cacheKey != protectedKey &&
          !protectedKeys.contains(entry.cacheKey) &&
          !skipKeys.contains(entry.cacheKey)) {
        return entry;
      }
    }
    return null;
  }
}

class _StoreImageOutcome {
  final CacheImageResult result;
  final _HydrationTask? hydrationTask;
  final bool needsReconcile;

  const _StoreImageOutcome({
    required this.result,
    this.hydrationTask,
    this.needsReconcile = false,
  });
}

enum _StartupMetaScanKind { corruptMeta, brokenPair, valid }

class _StartupMetaScanResult {
  final _StartupMetaScanKind kind;
  final String cacheKey;
  final File metaFile;
  final String? dataPath;
  final File? dataFile;
  final _CacheEntryMeta? meta;
  final int? size;
  final int? diskMtimeMs;

  const _StartupMetaScanResult._({
    required this.kind,
    required this.cacheKey,
    required this.metaFile,
    this.dataPath,
    this.dataFile,
    this.meta,
    this.size,
    this.diskMtimeMs,
  });

  factory _StartupMetaScanResult.corruptMeta({
    required String cacheKey,
    required File metaFile,
    _CacheEntryMeta? meta,
  }) => _StartupMetaScanResult._(
    kind: _StartupMetaScanKind.corruptMeta,
    cacheKey: cacheKey,
    metaFile: metaFile,
    meta: meta,
  );

  factory _StartupMetaScanResult.brokenPair({
    required String cacheKey,
    required File metaFile,
    required File? dataFile,
    required _CacheEntryMeta meta,
  }) => _StartupMetaScanResult._(
    kind: _StartupMetaScanKind.brokenPair,
    cacheKey: cacheKey,
    metaFile: metaFile,
    dataFile: dataFile,
    meta: meta,
  );

  factory _StartupMetaScanResult.valid({
    required String cacheKey,
    required File metaFile,
    required String dataPath,
    required File dataFile,
    required _CacheEntryMeta meta,
    required int size,
    required int diskMtimeMs,
  }) => _StartupMetaScanResult._(
    kind: _StartupMetaScanKind.valid,
    cacheKey: cacheKey,
    metaFile: metaFile,
    dataPath: dataPath,
    dataFile: dataFile,
    meta: meta,
    size: size,
    diskMtimeMs: diskMtimeMs,
  );
}

class _StartupDeleteTarget {
  final String cacheKey;
  final File metaFile;
  final File? dataFile;
  final _CacheEntryMeta? expectedMeta;
  final bool isExpiredEntry;

  const _StartupDeleteTarget({
    required this.cacheKey,
    required this.metaFile,
    required this.dataFile,
    required this.expectedMeta,
    required this.isExpiredEntry,
  });
}

class _StartupOrphanCandidate {
  final String name;
  final File file;

  const _StartupOrphanCandidate({required this.name, required this.file});
}

enum _CacheKeyDeltaKind { upsert, remove, touch }

class _CacheKeyDelta {
  final _CacheKeyDeltaKind kind;
  final _CacheIndexEntry? entry;
  final String? fileName;
  final int? updatedAt;
  final int? size;
  final int? accessedAt;
  final int? fileMtime;

  const _CacheKeyDelta._({
    required this.kind,
    this.entry,
    this.fileName,
    this.updatedAt,
    this.size,
    this.accessedAt,
    this.fileMtime,
  });

  factory _CacheKeyDelta.upsert(_CacheIndexEntry entry) =>
      _CacheKeyDelta._(kind: _CacheKeyDeltaKind.upsert, entry: entry);

  const factory _CacheKeyDelta.remove() = _CacheKeyDelta._remove;

  const _CacheKeyDelta._remove()
    : kind = _CacheKeyDeltaKind.remove,
      entry = null,
      fileName = null,
      updatedAt = null,
      size = null,
      accessedAt = null,
      fileMtime = null;

  factory _CacheKeyDelta.touch({
    required String fileName,
    required int updatedAt,
    required int size,
    required int accessedAt,
    int? fileMtime,
  }) => _CacheKeyDelta._(
    kind: _CacheKeyDeltaKind.touch,
    fileName: fileName,
    updatedAt: updatedAt,
    size: size,
    accessedAt: accessedAt,
    fileMtime: fileMtime,
  );

  bool matchesEntry({
    required String fileName,
    required int updatedAt,
    required int size,
  }) {
    return this.fileName == fileName &&
        this.updatedAt == updatedAt &&
        this.size == size;
  }
}

class _CacheMutationDeltaLog {
  final String path;
  final int epoch;
  final Map<String, _CacheKeyDelta> deltas = <String, _CacheKeyDelta>{};
  final Set<String> writtenKeys = <String>{};
  bool tainted = false;

  _CacheMutationDeltaLog({required this.path, required this.epoch});

  void recordUpsert(_CacheIndexEntry entry) {
    deltas[entry.cacheKey] = _CacheKeyDelta.upsert(entry);
    writtenKeys.add(entry.cacheKey);
  }

  void recordRemove(String cacheKey) {
    deltas[cacheKey] = const _CacheKeyDelta.remove();
    writtenKeys.remove(cacheKey);
  }

  void recordTouch({
    required String cacheKey,
    required String fileName,
    required int updatedAt,
    required int size,
    required int accessedAt,
    int? fileMtime,
  }) {
    final existing = deltas[cacheKey];
    if (existing != null) {
      switch (existing.kind) {
        case _CacheKeyDeltaKind.remove:
          return;
        case _CacheKeyDeltaKind.upsert:
          final entry = existing.entry!;
          if (entry.fileName == fileName &&
              entry.updatedAt == updatedAt &&
              entry.size == size) {
            final nextAccessedAt = accessedAt > entry.accessedAt
                ? accessedAt
                : entry.accessedAt;
            deltas[cacheKey] = _CacheKeyDelta.upsert(
              entry.copyWith(
                accessedAt: nextAccessedAt,
                fileMtime: fileMtime ?? entry.fileMtime,
              ),
            );
          }
          return;
        case _CacheKeyDeltaKind.touch:
          if (existing.matchesEntry(
            fileName: fileName,
            updatedAt: updatedAt,
            size: size,
          )) {
            final nextAccessedAt = accessedAt > existing.accessedAt!
                ? accessedAt
                : existing.accessedAt!;
            deltas[cacheKey] = _CacheKeyDelta.touch(
              fileName: fileName,
              updatedAt: updatedAt,
              size: size,
              accessedAt: nextAccessedAt,
              fileMtime: fileMtime ?? existing.fileMtime,
            );
            return;
          }
          if (updatedAt < existing.updatedAt!) {
            return;
          }
      }
    }
    deltas[cacheKey] = _CacheKeyDelta.touch(
      fileName: fileName,
      updatedAt: updatedAt,
      size: size,
      accessedAt: accessedAt,
      fileMtime: fileMtime,
    );
  }
}

class _HydrationTask {
  final Directory cacheDir;
  final String path;
  final int epoch;
  final _CacheMutationDeltaLog deltaLog;
  String latestProtectedKey;
  Future<void>? future;

  _HydrationTask({
    required this.cacheDir,
    required this.path,
    required this.epoch,
    required this.deltaLog,
    required this.latestProtectedKey,
  });

  void ensureStarted() {
    if (future != null) {
      return;
    }
    final started = _runHydrationTask(this);
    future = started;
    unawaited(started);
  }
}

_CacheIndex? _activeIndexFor(Directory cacheDir) {
  final index = _cacheIndex;
  if (index == null || index.path != cacheDir.path) {
    return null;
  }
  return index;
}

_CacheIndex _buildIndexFromSnapshot(
  String dirPath,
  _CacheDirectorySnapshot snapshot,
) {
  final index = _CacheIndex(dirPath);
  for (final entry in snapshot.entries) {
    index.upsert(
      _CacheIndexEntry(
        cacheKey: entry.cacheKey,
        fileName: entry.meta.fileName,
        size: entry.size,
        updatedAt: entry.meta.updatedAt,
        accessedAt: entry.effectiveAccessedAt,
        fileMtime: entry.meta.fileMtime,
      ),
    );
  }
  return index;
}

bool _matchesIndexTouch(_CacheEntryMeta hit, _CacheIndexEntry entry) {
  return hit.fileName == entry.fileName &&
      hit.updatedAt == entry.updatedAt &&
      hit.size == entry.size &&
      hit.fileMtime == entry.fileMtime &&
      hit.accessedAt > entry.accessedAt;
}

class _InFlightEntry {
  late final Future<CacheImageResult> future;
  ImageLoadPriority priority;
  int activeVisibleWaiters = 0;
  int activePrefetchWaiters = 0;
  bool downloadStarted = false;
  bool cancelledBeforeStart = false;
  _SemaphoreWaiter? queuedWaiter;

  _InFlightEntry({required this.priority});

  bool get isEffectivelyCancelled =>
      activeVisibleWaiters <= 0 && activePrefetchWaiters <= 0;

  void promoteToVisible() {
    if (priority == ImageLoadPriority.visible) {
      return;
    }
    priority = ImageLoadPriority.visible;
    queuedWaiter?.promoteToVisible();
  }

  void cancelQueuedIfNeeded() {
    if (isEffectivelyCancelled) {
      if (!downloadStarted) {
        cancelledBeforeStart = true;
      }
      queuedWaiter?.cancel();
    }
  }
}

class _PooledHttpClientEntry {
  final HttpClient client;
  final DateTime returnedAt;

  const _PooledHttpClientEntry({
    required this.client,
    required this.returnedAt,
  });
}

class _LeasedHttpClient {
  final HttpClient client;
  final String poolKey;
  final int epoch;
  final bool reused;

  const _LeasedHttpClient({
    required this.client,
    required this.poolKey,
    required this.epoch,
    required this.reused,
  });
}

class _SemaphoreWaiter {
  final _AsyncSemaphore _owner;
  final String? cacheKey;
  final Completer<ImageLoadPriority> completer = Completer<ImageLoadPriority>();
  ImageLoadPriority priority;
  final int maxPrefetchConcurrency;
  bool _settled = false;

  _SemaphoreWaiter({
    required _AsyncSemaphore owner,
    this.cacheKey,
    required this.priority,
    required this.maxPrefetchConcurrency,
  }) : _owner = owner;

  bool get isSettled => _settled;

  void promoteToVisible() {
    if (_settled || priority == ImageLoadPriority.visible) {
      return;
    }
    _owner._promoteWaiter(this);
  }

  void cancel() {
    if (_settled) {
      return;
    }
    _owner._cancelWaiter(this);
  }

  void _grant(ImageLoadPriority grantedPriority) {
    if (_settled) {
      return;
    }
    _settled = true;
    completer.complete(grantedPriority);
  }

  void _completeCancelled() {
    if (_settled) {
      return;
    }
    _settled = true;
    completer.completeError(const ImageRequestCancelledException());
  }
}

class _AsyncSemaphore {
  final int maxPermits;
  int _inUse = 0;
  int _prefetchInUse = 0;
  final List<_SemaphoreWaiter> _visibleWaiters = <_SemaphoreWaiter>[];
  final List<_SemaphoreWaiter> _prefetchWaiters = <_SemaphoreWaiter>[];

  _AsyncSemaphore(this.maxPermits);

  int _effectivePrefetchCap(int? requestedCap) {
    if (maxPermits <= 1) {
      return 1;
    }
    final defaultCap = maxPermits ~/ 2 < 1
        ? 1
        : (maxPermits ~/ 2 > defaultMaxPrefetchDownloads
              ? defaultMaxPrefetchDownloads
              : maxPermits ~/ 2);
    final raw = requestedCap ?? defaultCap;
    final reservedMax = maxPermits - 1;
    if (raw < 1) {
      return 1;
    }
    return raw > reservedMax ? reservedMax : raw;
  }

  Future<T> run<T>({
    required Future<T> Function() action,
    ImageLoadPriority priority = ImageLoadPriority.visible,
    String? cacheKey,
    int? maxPrefetchConcurrency,
    void Function(_SemaphoreWaiter waiter)? onWaiterCreated,
    void Function(_SemaphoreWaiter waiter)? onWaiterSettled,
  }) async {
    final grantedPriority = await _acquire(
      priority: priority,
      cacheKey: cacheKey,
      maxPrefetchConcurrency: maxPrefetchConcurrency,
      onWaiterCreated: onWaiterCreated,
      onWaiterSettled: onWaiterSettled,
    );
    try {
      return await action();
    } finally {
      _release(grantedPriority);
    }
  }

  Future<ImageLoadPriority> _acquire({
    required ImageLoadPriority priority,
    required String? cacheKey,
    required int? maxPrefetchConcurrency,
    void Function(_SemaphoreWaiter waiter)? onWaiterCreated,
    void Function(_SemaphoreWaiter waiter)? onWaiterSettled,
  }) {
    final prefetchCap = _effectivePrefetchCap(maxPrefetchConcurrency);
    if (priority == ImageLoadPriority.visible) {
      if (_inUse < maxPermits) {
        _inUse++;
        return Future<ImageLoadPriority>.value(ImageLoadPriority.visible);
      }
    } else {
      if (_inUse < maxPermits &&
          _visibleWaiters.isEmpty &&
          _prefetchInUse < prefetchCap) {
        _inUse++;
        _prefetchInUse++;
        return Future<ImageLoadPriority>.value(ImageLoadPriority.prefetch);
      }
    }

    final waiter = _SemaphoreWaiter(
      owner: this,
      cacheKey: cacheKey,
      priority: priority,
      maxPrefetchConcurrency: prefetchCap,
    );
    if (priority == ImageLoadPriority.visible) {
      _visibleWaiters.add(waiter);
    } else {
      _prefetchWaiters.add(waiter);
    }
    onWaiterCreated?.call(waiter);
    if (onWaiterSettled != null) {
      return waiter.completer.future.whenComplete(() {
        onWaiterSettled(waiter);
      });
    }
    return waiter.completer.future;
  }

  void _promoteWaiter(_SemaphoreWaiter waiter) {
    if (waiter.isSettled || waiter.priority == ImageLoadPriority.visible) {
      return;
    }
    final removed = _prefetchWaiters.remove(waiter);
    waiter.priority = ImageLoadPriority.visible;
    if (!removed) {
      return;
    }
    if (_inUse < maxPermits) {
      _inUse++;
      waiter._grant(ImageLoadPriority.visible);
      return;
    }
    _visibleWaiters.add(waiter);
  }

  void deprioritizeVisibleWaiters(Set<String> offscreenKeys) {
    if (offscreenKeys.isEmpty || _visibleWaiters.length <= 1) {
      return;
    }
    final onscreen = <_SemaphoreWaiter>[];
    final offscreen = <_SemaphoreWaiter>[];
    var changed = false;
    var sawOffscreen = false;
    for (final waiter in _visibleWaiters) {
      final key = waiter.cacheKey;
      final isOff = key != null && offscreenKeys.contains(key);
      if (isOff) {
        sawOffscreen = true;
        offscreen.add(waiter);
      } else {
        if (sawOffscreen) {
          changed = true;
        }
        onscreen.add(waiter);
      }
    }
    if (!changed) {
      return;
    }
    _visibleWaiters
      ..clear()
      ..addAll(onscreen)
      ..addAll(offscreen);
  }

  void _cancelWaiter(_SemaphoreWaiter waiter) {
    if (waiter.isSettled) {
      return;
    }
    _visibleWaiters.remove(waiter);
    _prefetchWaiters.remove(waiter);
    waiter._completeCancelled();
    _dispatchNext();
  }

  void _release(ImageLoadPriority grantedPriority) {
    if (grantedPriority == ImageLoadPriority.prefetch && _prefetchInUse > 0) {
      _prefetchInUse--;
    }
    if (_inUse > 0) {
      _inUse--;
    }
    _dispatchNext();
  }

  void _dispatchNext() {
    while (_inUse < maxPermits) {
      if (_visibleWaiters.isNotEmpty) {
        final nextVisible = _visibleWaiters.removeAt(0);
        if (nextVisible.isSettled) {
          continue;
        }
        _inUse++;
        nextVisible._grant(ImageLoadPriority.visible);
        continue;
      }
      if (_prefetchWaiters.isEmpty) {
        break;
      }
      var dispatchedPrefetch = false;
      for (var i = 0; i < _prefetchWaiters.length; i++) {
        final candidate = _prefetchWaiters[i];
        if (candidate.isSettled) {
          _prefetchWaiters.removeAt(i);
          i--;
          continue;
        }
        if (_prefetchInUse < candidate.maxPrefetchConcurrency) {
          _prefetchWaiters.removeAt(i);
          _inUse++;
          _prefetchInUse++;
          candidate._grant(ImageLoadPriority.prefetch);
          dispatchedPrefetch = true;
          break;
        }
      }
      if (!dispatchedPrefetch) {
        break;
      }
    }
  }
}

Future<T> _runMaintenance<T>(Future<T> Function() action) {
  final completer = Completer<T>();
  _maintenanceLock = _maintenanceLock.whenComplete(() async {
    try {
      completer.complete(await action());
    } catch (error, stackTrace) {
      completer.completeError(error, stackTrace);
    }
  });
  return completer.future;
}
