import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart' as storage;
import 'package:wnacg/configs/host.dart' as host_config;

import 'images.dart' show ComicImage;

/// Result of normalizing a stored cover URL against the currently active mirror.
class CoverUrlCheckResult {
  const CoverUrlCheckResult({
    required this.normalizedUrl,
    required this.needsRefresh,
  });

  /// Ready-to-load HTTPS cover URL, or `''` if empty/invalid/stale-host.
  final String normalizedUrl;

  /// Whether the cover is missing or belongs to an unallowlisted (e.g. stale
  /// mirror) domain and should be refreshed lazily by comic ID.
  final bool needsRefresh;
}

/// Local SQLite cover lookup result (zero network).
class LocalCoverMatch {
  const LocalCoverMatch({this.localPath = '', this.coverUrl = ''});

  final String localPath;
  final String coverUrl;

  bool get hasLocalPath => localPath.trim().isNotEmpty;
  bool get hasCoverUrl => coverUrl.trim().isNotEmpty;
}

typedef UnifiedLocalCoverLookup =
    Future<LocalCoverMatch?> Function(int comicId);
typedef UnifiedRemoteCoverFetcher =
    Future<String?> Function(int comicId, String activeHost);
typedef UnifiedActiveHostProvider = String? Function();

final RegExp _coverControlChars = RegExp(r'[\x00-\x1F\x7F]');

/// Safely returns the active mirror host, or `null` when uninitialized.
String? safeActiveMirrorHost() {
  try {
    final active = host_config.activeHostOrNull();
    if (active != null && active.trim().isNotEmpty) {
      return active.trim();
    }
    return null;
  } catch (_) {
    return null;
  }
}

/// Normalizes [rawUrl] to HTTPS (handling `//...` and site-relative `/...`
/// paths) and checks whether its host is allowed under [activeHost].
///
/// When [activeHost] is present and valid, URLs pointing to a different/stale
/// mirror host not in the allowed site/CDN domains return `normalizedUrl: ''`
/// and `needsRefresh: true` so the caller can lazily refresh by `aid` instead
/// of failing on a blocked host.
CoverUrlCheckResult normalizeCoverUrlForActiveHost(
  String? rawUrl, {
  String? activeHost,
}) {
  final trimmed = (rawUrl ?? '').trim();
  if (trimmed.isEmpty ||
      _coverControlChars.hasMatch(trimmed) ||
      trimmed.contains('\\')) {
    return const CoverUrlCheckResult(normalizedUrl: '', needsRefresh: true);
  }
  final lower = trimmed.toLowerCase();
  if (lower.startsWith('javascript:') ||
      lower.startsWith('data:') ||
      lower.startsWith('blob:') ||
      lower.startsWith('about:') ||
      lower.startsWith('file:')) {
    return const CoverUrlCheckResult(normalizedUrl: '', needsRefresh: true);
  }

  final activeUri = _parseActiveHostUri(activeHost);
  Uri? parsed;
  if (trimmed.startsWith('//')) {
    var start = 2;
    while (start < trimmed.length && trimmed.codeUnitAt(start) == 0x2F) {
      start++;
    }
    if (start == 2) {
      parsed = Uri.tryParse('https:$trimmed');
    } else {
      final rest = trimmed.substring(start);
      final slashIdx = rest.indexOf('/');
      final authority = slashIdx > 0 ? rest.substring(0, slashIdx) : '';
      parsed = authority.contains('.') ? Uri.tryParse('https://$rest') : null;
    }
  } else if (trimmed.startsWith('/')) {
    if (activeUri == null) {
      return const CoverUrlCheckResult(normalizedUrl: '', needsRefresh: true);
    }
    final relative = Uri.tryParse(trimmed);
    parsed = relative == null ? null : activeUri.resolveUri(relative);
  } else {
    parsed = Uri.tryParse(trimmed);
  }

  if (parsed == null) {
    return const CoverUrlCheckResult(normalizedUrl: '', needsRefresh: true);
  }

  final scheme = parsed.scheme.toLowerCase();
  if (scheme != 'https' && scheme != 'http') {
    return const CoverUrlCheckResult(normalizedUrl: '', needsRefresh: true);
  }
  final host = parsed.host.toLowerCase();
  if (host.isEmpty ||
      parsed.userInfo.isNotEmpty ||
      !site.isValidPublicImageHostname(host)) {
    return const CoverUrlCheckResult(normalizedUrl: '', needsRefresh: true);
  }
  if (parsed.hasPort &&
      parsed.port != (scheme == 'http' ? 80 : 443)) {
    return const CoverUrlCheckResult(normalizedUrl: '', needsRefresh: true);
  }

  if (activeUri != null) {
    final allowedDomains = site.deriveAllowedImageSiteDomains(activeUri.host);
    if (allowedDomains.isNotEmpty &&
        !site.isAllowedSiteImageHost(host, allowedDomains)) {
      return const CoverUrlCheckResult(normalizedUrl: '', needsRefresh: true);
    }
  }

  final normalized = Uri(
    scheme: 'https',
    host: host,
    path: parsed.path.isEmpty ? '/' : parsed.path,
    query: parsed.hasQuery ? parsed.query : null,
  ).toString();
  return CoverUrlCheckResult(normalizedUrl: normalized, needsRefresh: false);
}

Uri? _parseActiveHostUri(String? activeHost) {
  final trimmed = (activeHost ?? '').trim();
  if (trimmed.isEmpty) return null;
  final uri = Uri.tryParse(trimmed);
  if (uri == null ||
      (uri.scheme.toLowerCase() != 'https' &&
          uri.scheme.toLowerCase() != 'http') ||
      uri.host.isEmpty) {
    return null;
  }
  return uri;
}

/// Default local SQLite lookup for downloaded cover files or cached cover URLs
/// from `downloads` and `view_log` (zero network).
Future<LocalCoverMatch?> defaultLocalCoverLookup(int comicId) async {
  if (comicId <= 0 || !storage.isStorageReady) {
    return null;
  }
  try {
    final db = storage.db;
    final downloadRows = await db.query(
      'downloads',
      columns: const <String>['cover', 'cover_download', 'cover_path'],
      where: 'id = ? AND deleting = 0',
      whereArgs: <Object>[comicId],
      limit: 1,
    );
    var localPath = '';
    var coverUrl = '';
    if (downloadRows.isNotEmpty) {
      final row = downloadRows.first;
      final coverDown = row['cover_download'] == 1 || row['cover_download'] == true;
      final path = (row['cover_path'] as String? ?? '').trim();
      if (coverDown && path.isNotEmpty) {
        localPath = path;
      }
      coverUrl = (row['cover'] as String? ?? '').trim();
    }
    if (localPath.isNotEmpty || coverUrl.isNotEmpty) {
      return LocalCoverMatch(localPath: localPath, coverUrl: coverUrl);
    }
    final historyRows = await db.query(
      'view_log',
      columns: const <String>['cover'],
      where: 'comic_id = ?',
      whereArgs: <Object>[comicId],
      limit: 1,
    );
    if (historyRows.isNotEmpty) {
      final url = (historyRows.first['cover'] as String? ?? '').trim();
      if (url.isNotEmpty) {
        return LocalCoverMatch(coverUrl: url);
      }
    }
  } catch (_) {
    // Best-effort lookup; never throw into UI rendering.
  }
  return null;
}

Future<String?> _defaultRemoteCoverFetcher(
  int comicId,
  String activeHost,
) async {
  if (comicId <= 0 || activeHost.trim().isEmpty) {
    return null;
  }
  final result = await site.comicDetail(
    host: activeHost,
    id: comicId,
    maxPages: 1,
  );
  final previewCover = (result.preview?.coverUrl ?? '').trim();
  if (previewCover.isNotEmpty) {
    return previewCover;
  }
  for (final chapter in result.chapters.comics) {
    final chapterCover = chapter.cover.trim();
    if (chapterCover.isNotEmpty) {
      return chapterCover;
    }
  }
  return null;
}

/// Cancellable handle returned by [UnifiedCoverHydrator.requestRemote].
///
/// Calling [cancel] detaches this waiter from the underlying job; if all
/// waiters detach before the job starts executing, the job is removed from the
/// pending queue immediately without issuing a network request.
class CoverHydrationTicket {
  CoverHydrationTicket._({
    required this.future,
    VoidCallback? onCancel,
  }) : _onCancel = onCancel;

  factory CoverHydrationTicket.completed(String? value) =>
      CoverHydrationTicket._(future: Future<String?>.value(value));

  final Future<String?> future;
  final VoidCallback? _onCancel;
  bool _cancelled = false;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _onCancel?.call();
  }
}

class _HydrateJob {
  _HydrateJob({
    required this.key,
    required this.comicId,
    required this.activeHost,
    required this.completer,
  });

  final String key;
  final int comicId;
  final String activeHost;
  final Completer<String?> completer;
  bool started = false;
  int waiters = 0;
}

/// Bounded, deduplicated cover hydrator shared by Reading Lists and Read Later.
///
/// - Max [maxConcurrent] in-flight remote lookups (default 2).
/// - Max [maxQueued] queued requests; when full, evicts the oldest queued job
///   so newly visible cards are prioritized over scrolled-away cards.
/// - Per-job waiter reference counting with cancellation on widget dispose.
/// - In-memory LRU cache keyed by `(activeHost, comicId)`.
/// - Exponential failure backoff per `(activeHost, comicId)`.
class UnifiedCoverHydrator {
  UnifiedCoverHydrator({
    this.maxConcurrent = 2,
    this.maxQueued = 64,
    this.maxCacheEntries = 512,
    UnifiedLocalCoverLookup? localLookup,
    UnifiedRemoteCoverFetcher? remoteFetcher,
    UnifiedActiveHostProvider? activeHostProvider,
    DateTime Function()? now,
  }) : _localLookup = localLookup ?? defaultLocalCoverLookup,
       _remoteFetcher = remoteFetcher ?? _defaultRemoteCoverFetcher,
       _activeHostProvider = activeHostProvider ?? safeActiveMirrorHost,
       _now = now ?? DateTime.now;

  static final UnifiedCoverHydrator instance = UnifiedCoverHydrator();

  final int maxConcurrent;
  final int maxQueued;
  final int maxCacheEntries;
  final UnifiedLocalCoverLookup _localLookup;
  final UnifiedRemoteCoverFetcher _remoteFetcher;
  final UnifiedActiveHostProvider _activeHostProvider;
  final DateTime Function() _now;

  final LinkedHashMap<String, String> _resolvedCache =
      LinkedHashMap<String, String>();
  final Map<String, _HydrateJob> _jobsByKey = <String, _HydrateJob>{};
  final Map<String, ({DateTime retryAfter, int failures})> _backoff =
      <String, ({DateTime retryAfter, int failures})>{};
  final Queue<_HydrateJob> _queue = Queue<_HydrateJob>();
  int _activeCount = 0;

  @visibleForTesting
  int get queuedCountForTest => _queue.length;

  String? currentActiveHost() => _activeHostProvider();

  String _cacheKey(String activeHost, int comicId) => '$activeHost#$comicId';

  String? peekCachedCover(int comicId, {String? activeHost}) {
    final host = (activeHost ?? _activeHostProvider() ?? '').trim();
    final key = _cacheKey(host, comicId);
    final cached = _resolvedCache.remove(key);
    if (cached != null) {
      _resolvedCache[key] = cached;
    }
    return cached;
  }

  Future<LocalCoverMatch?> lookupLocal(int comicId) async {
    if (comicId <= 0) return null;
    try {
      return await _localLookup(comicId);
    } catch (_) {
      return null;
    }
  }

  /// Lazily fetches the latest cover URL for [comicId] with bounded
  /// concurrency, deduplication, and failure backoff.
  Future<String?> hydrateRemote(
    int comicId, {
    String? activeHost,
    bool forceRefresh = false,
  }) => requestRemote(
    comicId,
    activeHost: activeHost,
    forceRefresh: forceRefresh,
  ).future;

  /// Requests remote cover hydration and returns a cancellable
  /// [CoverHydrationTicket] bound to the caller's lifecycle.
  CoverHydrationTicket requestRemote(
    int comicId, {
    String? activeHost,
    bool forceRefresh = false,
  }) {
    if (comicId <= 0) {
      return CoverHydrationTicket.completed(null);
    }
    final resolvedHost = (activeHost ?? _activeHostProvider() ?? '').trim();
    if (resolvedHost.isEmpty) {
      return CoverHydrationTicket.completed(null);
    }
    final key = _cacheKey(resolvedHost, comicId);
    if (!forceRefresh) {
      final cached = peekCachedCover(comicId, activeHost: resolvedHost);
      if (cached != null && cached.isNotEmpty) {
        return CoverHydrationTicket.completed(cached);
      }
    } else {
      _resolvedCache.remove(key);
    }
    final existing = _jobsByKey[key];
    if (existing != null) {
      existing.waiters++;
      if (!existing.started) {
        // Refresh recency so an actively visible card is not evicted first.
        _queue.remove(existing);
        _queue.addLast(existing);
      }
      return CoverHydrationTicket._(
        future: existing.completer.future,
        onCancel: () => _detachWaiter(existing),
      );
    }
    final failureState = _backoff[key];
    if (failureState != null && _now().isBefore(failureState.retryAfter)) {
      return CoverHydrationTicket.completed(null);
    }
    if (_activeCount >= maxConcurrent) {
      if (maxQueued <= 0) {
        return CoverHydrationTicket.completed(null);
      }
      while (_queue.length >= maxQueued) {
        final evicted = _queue.removeFirst();
        _jobsByKey.remove(evicted.key);
        if (!evicted.completer.isCompleted) {
          evicted.completer.complete(null);
        }
      }
    }

    final completer = Completer<String?>();
    final job = _HydrateJob(
      key: key,
      comicId: comicId,
      activeHost: resolvedHost,
      completer: completer,
    )..waiters = 1;
    _jobsByKey[key] = job;
    _queue.addLast(job);
    _pumpQueue();
    return CoverHydrationTicket._(
      future: completer.future,
      onCancel: () => _detachWaiter(job),
    );
  }

  void _detachWaiter(_HydrateJob job) {
    if (job.waiters > 0) {
      job.waiters--;
    }
    if (job.waiters <= 0 && !job.started) {
      _queue.remove(job);
      if (identical(_jobsByKey[job.key], job)) {
        _jobsByKey.remove(job.key);
      }
      if (!job.completer.isCompleted) {
        job.completer.complete(null);
      }
    }
  }

  void _pumpQueue() {
    while (_activeCount < maxConcurrent && _queue.isNotEmpty) {
      final job = _queue.removeFirst();
      if (job.waiters <= 0) {
        if (identical(_jobsByKey[job.key], job)) {
          _jobsByKey.remove(job.key);
        }
        if (!job.completer.isCompleted) {
          job.completer.complete(null);
        }
        continue;
      }
      job.started = true;
      _activeCount++;
      unawaited(_runJob(job));
    }
  }

  Future<void> _runJob(_HydrateJob job) async {
    final key = job.key;
    String? resolvedUrl;
    try {
      final raw = await _remoteFetcher(job.comicId, job.activeHost);
      final checked = normalizeCoverUrlForActiveHost(
        raw,
        activeHost: job.activeHost,
      );
      if (checked.normalizedUrl.isNotEmpty) {
        resolvedUrl = checked.normalizedUrl;
        _backoff.remove(key);
        _remember(key, resolvedUrl);
      } else {
        _recordFailure(key);
      }
    } catch (_) {
      _recordFailure(key);
    } finally {
      if (identical(_jobsByKey[key], job)) {
        _jobsByKey.remove(key);
      }
      _activeCount--;
      if (!job.completer.isCompleted) {
        job.completer.complete(resolvedUrl);
      }
      _pumpQueue();
    }
  }

  void _remember(String key, String url) {
    _resolvedCache.remove(key);
    _resolvedCache[key] = url;
    while (_resolvedCache.length > maxCacheEntries) {
      _resolvedCache.remove(_resolvedCache.keys.first);
    }
  }

  void _recordFailure(String key) {
    final prevFailures = _backoff[key]?.failures ?? 0;
    final nextFailures = prevFailures + 1;
    final backoffSeconds = (60 * (1 << (nextFailures - 1).clamp(0, 3))).clamp(
      60,
      300,
    );
    _backoff[key] = (
      retryAfter: _now().add(Duration(seconds: backoffSeconds)),
      failures: nextFailures,
    );
  }

  @visibleForTesting
  void resetForTest() {
    _resolvedCache.clear();
    _jobsByKey.clear();
    _backoff.clear();
    while (_queue.isNotEmpty) {
      final job = _queue.removeFirst();
      if (!job.completer.isCompleted) {
        job.completer.complete(null);
      }
    }
    _activeCount = 0;
  }
}

/// Unified cover thumbnail widget shared by Reading Lists and Read Later.
///
/// Resolution order:
/// 1. Local downloaded file (`Image.file`, zero network).
/// 2. Normalized stored `coverUrl` via [ComicImage].
/// 3. Local SQLite lookup (`downloads` / `view_log`, zero network).
/// 4. Bounded remote lazy hydration by [comicId] with write-back callback.
///
/// Keeps visuals clean with no extra overlay badges.
class UnifiedComicCover extends StatefulWidget {
  const UnifiedComicCover({
    super.key,
    required this.comicId,
    required this.width,
    required this.height,
    this.coverUrl = '',
    this.localCoverPath = '',
    this.placeholderIcon = Icons.menu_book_outlined,
    this.placeholderIconSize = 22,
    this.borderRadius = 6,
    this.enableLocalDbLookup = true,
    this.enableRemoteHydration = true,
    this.onCoverHydrated,
    this.hydrator,
  });

  final int comicId;
  final double width;
  final double height;
  final String coverUrl;
  final String localCoverPath;
  final IconData placeholderIcon;
  final double placeholderIconSize;
  final double borderRadius;
  final bool enableLocalDbLookup;
  final bool enableRemoteHydration;
  final ValueChanged<String>? onCoverHydrated;
  final UnifiedCoverHydrator? hydrator;

  @override
  State<UnifiedComicCover> createState() => _UnifiedComicCoverState();
}

class _UnifiedComicCoverState extends State<UnifiedComicCover> {
  String _effectiveLocalPath = '';
  String _effectiveCoverUrl = '';
  bool _localFileFailed = false;
  bool _attemptedNetworkRefreshAfterError = false;
  int _resolveGeneration = 0;
  CoverHydrationTicket? _activeTicket;

  UnifiedCoverHydrator get _hydrator =>
      widget.hydrator ?? UnifiedCoverHydrator.instance;

  void _cancelActiveTicket() {
    final ticket = _activeTicket;
    _activeTicket = null;
    ticket?.cancel();
  }

  @override
  void initState() {
    super.initState();
    _resetAndResolve();
  }

  @override
  void didUpdateWidget(covariant UnifiedComicCover oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.comicId != widget.comicId ||
        oldWidget.coverUrl != widget.coverUrl ||
        oldWidget.localCoverPath != widget.localCoverPath ||
        oldWidget.enableLocalDbLookup != widget.enableLocalDbLookup ||
        oldWidget.enableRemoteHydration != widget.enableRemoteHydration ||
        !identical(oldWidget.hydrator, widget.hydrator)) {
      _resetAndResolve();
    }
  }

  @override
  void dispose() {
    _resolveGeneration++;
    _cancelActiveTicket();
    super.dispose();
  }

  void _resetAndResolve() {
    _cancelActiveTicket();
    final generation = ++_resolveGeneration;
    _localFileFailed = false;
    _attemptedNetworkRefreshAfterError = false;
    _effectiveLocalPath = widget.localCoverPath.trim();

    if (_effectiveLocalPath.isNotEmpty) {
      _effectiveCoverUrl = '';
      return;
    }

    final activeHost = _hydrator.currentActiveHost();
    final checked = normalizeCoverUrlForActiveHost(
      widget.coverUrl,
      activeHost: activeHost,
    );
    if (checked.normalizedUrl.isNotEmpty) {
      _effectiveCoverUrl = checked.normalizedUrl;
      return;
    }

    final cached = _hydrator.peekCachedCover(
      widget.comicId,
      activeHost: activeHost,
    );
    if (cached != null && cached.isNotEmpty) {
      _effectiveCoverUrl = cached;
      return;
    }

    _effectiveCoverUrl = '';
    unawaited(_resolveMissingCover(generation));
  }

  Future<void> _resolveMissingCover(int generation) async {
    if (widget.comicId <= 0) return;

    final activeHost = _hydrator.currentActiveHost();
    if (widget.enableLocalDbLookup) {
      final local = await _hydrator.lookupLocal(widget.comicId);
      if (!mounted || generation != _resolveGeneration) return;

      if (local != null) {
        if (local.hasLocalPath) {
          setState(() {
            _effectiveLocalPath = local.localPath.trim();
          });
          return;
        }
        if (local.hasCoverUrl) {
          final checked = normalizeCoverUrlForActiveHost(
            local.coverUrl,
            activeHost: activeHost,
          );
          if (checked.normalizedUrl.isNotEmpty) {
            setState(() {
              _effectiveCoverUrl = checked.normalizedUrl;
            });
            widget.onCoverHydrated?.call(checked.normalizedUrl);
            return;
          }
        }
      }
    }

    if (!widget.enableRemoteHydration) return;
    _cancelActiveTicket();
    final ticket = _hydrator.requestRemote(
      widget.comicId,
      activeHost: activeHost,
    );
    _activeTicket = ticket;
    final hydrated = await ticket.future;
    if (identical(_activeTicket, ticket)) {
      _activeTicket = null;
    }
    if (!mounted || generation != _resolveGeneration) return;
    if (hydrated != null && hydrated.isNotEmpty) {
      setState(() {
        _effectiveCoverUrl = hydrated;
      });
      widget.onCoverHydrated?.call(hydrated);
    }
  }

  void _handleNetworkImageError() {
    if (!widget.enableRemoteHydration || _attemptedNetworkRefreshAfterError) {
      return;
    }
    _attemptedNetworkRefreshAfterError = true;
    final generation = _resolveGeneration;
    final previousUrl = _effectiveCoverUrl;
    unawaited(() async {
      _cancelActiveTicket();
      final ticket = _hydrator.requestRemote(
        widget.comicId,
        forceRefresh: true,
      );
      _activeTicket = ticket;
      final refreshed = await ticket.future;
      if (identical(_activeTicket, ticket)) {
        _activeTicket = null;
      }
      if (!mounted || generation != _resolveGeneration) return;
      if (refreshed != null &&
          refreshed.isNotEmpty &&
          refreshed != previousUrl) {
        setState(() {
          _effectiveCoverUrl = refreshed;
        });
        widget.onCoverHydrated?.call(refreshed);
      }
    }());
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final showLocalFile =
        _effectiveLocalPath.isNotEmpty && !_localFileFailed;

    Widget child;
    if (showLocalFile) {
      final dpr = MediaQuery.devicePixelRatioOf(context);
      final cacheWidth = (widget.width * dpr).round().clamp(64, 512);
      child = Image.file(
        File(_effectiveLocalPath),
        width: widget.width,
        height: widget.height,
        fit: BoxFit.cover,
        cacheWidth: cacheWidth,
        frameBuilder: (context, imageChild, frame, wasSynchronouslyLoaded) {
          if (wasSynchronouslyLoaded || frame != null) {
            return imageChild;
          }
          return _placeholder(colorScheme);
        },
        errorBuilder: (_, _, _) {
          if (!_localFileFailed &&
              (widget.coverUrl.trim().isNotEmpty ||
                  widget.enableRemoteHydration)) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted || _localFileFailed) return;
              final generation = ++_resolveGeneration;
              final activeHost = _hydrator.currentActiveHost();
              final checked = normalizeCoverUrlForActiveHost(
                widget.coverUrl,
                activeHost: activeHost,
              );
              setState(() {
                _localFileFailed = true;
                _effectiveCoverUrl = checked.normalizedUrl;
              });
              if (checked.normalizedUrl.isEmpty) {
                unawaited(_resolveMissingCover(generation));
              }
            });
          }
          return _placeholder(colorScheme);
        },
      );
    } else if (_effectiveCoverUrl.isNotEmpty) {
      child = ComicImage(
        url: _effectiveCoverUrl,
        width: widget.width,
        height: widget.height,
        enableLongPressMenu: false,
        resizeToDisplay: true,
        cancelWhenInactive: true,
        onNetworkError: _handleNetworkImageError,
      );
    } else {
      child = _placeholder(colorScheme);
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(widget.borderRadius),
      child: SizedBox(width: widget.width, height: widget.height, child: child),
    );
  }

  Widget _placeholder(ColorScheme colorScheme) {
    return DecoratedBox(
      decoration: BoxDecoration(color: colorScheme.surfaceContainerHighest),
      child: Center(
        child: Icon(
          widget.placeholderIcon,
          size: widget.placeholderIconSize,
          color: colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}
