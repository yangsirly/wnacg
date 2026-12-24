import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/material.dart';
import 'package:sqflite/sqflite.dart' show Database;
import 'package:wnacg/backend/downloads.dart' show downloadStatusSuccess;
import 'package:wnacg/backend/history.dart'
    show historyBatchQueryChunkSize, historyChanges;
import 'package:wnacg/backend/offline.dart' show OfflineDownloadImageException;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart' as storage;
import 'package:wnacg/basic/commons.dart' show defaultToast, routeObserver;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/basic/translation_visibility.dart';
import 'package:wnacg/screens/comic_reader_screen.dart';

import 'content_error.dart';
import 'content_loading.dart';
import 'feed_prefetch_controller.dart' show FeedVisibilityScope;

/// Stable widget key for the home AppBar quick-resume trigger.
const Key quickResumeButtonKey = Key('HOME_QUICK_RESUME_BUTTON');

const String _viewLogTable = 'view_log';
const String _downloadsTable = 'downloads';
const String _historyEntryWhereClause =
    "viewed_at > 0 AND (title != '' OR cover != '')";
const String _progressOnlyWhereClause =
    "viewed_at > 0 AND title = '' AND cover = ''";

/// Minimum AppBar title width needed to render both the home title and the
/// labelled `"续读"` pill without crowding narrow layouts.
const double _quickResumeLabelMinTitleWidth = 145.0;

/// Above this text scale factor, switch to compact icon-only mode so large
/// accessibility fonts never overflow the AppBar title area.
const double _quickResumeLabelMaxTextScale = 1.25;

/// Latest browsing-history row stored in `view_log`.
@immutable
class QuickResumeHistoryEntry {
  final int comicId;
  final String title;
  final String cover;
  final int favouriteId;
  final int lastPage;
  final int viewedAt;

  const QuickResumeHistoryEntry({
    required this.comicId,
    required this.title,
    required this.cover,
    required this.favouriteId,
    required this.lastPage,
    required this.viewedAt,
  });

  ComicSimple toComicSimple() {
    return ComicSimple(
      id: comicId,
      cover: cover,
      title: title,
      favouriteId: favouriteId,
    );
  }
}

/// Latest metadata-less progress row stored in `view_log` (either a series
/// chapter progress row or an offline-only downloaded comic).
@immutable
class QuickResumeProgressEntry {
  final int comicId;
  final int lastPage;
  final int viewedAt;

  const QuickResumeProgressEntry({
    required this.comicId,
    required this.lastPage,
    required this.viewedAt,
  });
}

/// Lightweight local-only snapshot describing whether quick resume is available.
@immutable
class QuickResumeSnapshot {
  final QuickResumeHistoryEntry? history;
  final QuickResumeProgressEntry? progressOnly;

  /// Non-null when [progressOnly] corresponds to a completed, non-deleting
  /// local download in `downloads` (empty string is allowed if download title
  /// was blank).
  final String? progressOnlyDownloadTitle;

  const QuickResumeSnapshot({
    this.history,
    this.progressOnly,
    this.progressOnlyDownloadTitle,
  });

  bool get hasTarget => history != null || progressOnlyDownloadTitle != null;

  bool get isProgressOnlyLatest {
    final progress = progressOnly;
    if (progress == null) {
      return false;
    }
    final latestHistory = history;
    if (latestHistory == null) {
      return progressOnlyDownloadTitle != null;
    }
    if (progress.viewedAt > latestHistory.viewedAt) {
      return true;
    }
    return progress.viewedAt == latestHistory.viewedAt &&
        latestHistory.lastPage == 0;
  }
}

/// Fully resolved reader launch payload ready to construct [ComicReaderScreen].
class QuickResumeResolvedTarget {
  final ComicSimple comic;
  final int initRank;
  final ComicPagesResult pages;
  final List<ComicSimple> chapters;
  final int chapterIndex;
  final ComicSimple? series;
  final ComicInfo? comicInfo;
  final ComicInfo? seriesInfo;
  final ComicTranslationStatus? cachedTranslationStatus;
  final bool offline;

  /// Legacy offline progress with a possible, but unverified, parent must not
  /// acquire standalone metadata or inherit that other history row's identity.
  final bool preserveProgressOnly;
  final Future<ComicPagesResult> Function() reloadPages;

  const QuickResumeResolvedTarget({
    required this.comic,
    required this.initRank,
    required this.pages,
    required this.reloadPages,
    this.chapters = const <ComicSimple>[],
    this.chapterIndex = 0,
    this.series,
    this.comicInfo,
    this.seriesInfo,
    this.cachedTranslationStatus,
    this.offline = false,
    this.preserveProgressOnly = false,
  });
}

/// Reads the local `view_log` (and, when needed, `downloads`) tables without
/// issuing any network requests or mutating any rows.
///
/// Returns `null` when storage is not ready or no resumable record exists.
Future<QuickResumeSnapshot?> loadQuickResumeSnapshot() async {
  final Database database;
  try {
    database = storage.db;
  } on StateError {
    return null;
  }

  try {
    final historyRows = await database.query(
      _viewLogTable,
      columns: const <String>[
        'comic_id',
        'title',
        'cover',
        'favourite_id',
        'last_page',
        'viewed_at',
      ],
      where: _historyEntryWhereClause,
      orderBy: 'viewed_at DESC, comic_id DESC',
      limit: 1,
    );

    final QuickResumeHistoryEntry? history = historyRows.isEmpty
        ? null
        : QuickResumeHistoryEntry(
            comicId: _toInt(historyRows.first['comic_id']),
            title: historyRows.first['title'] as String? ?? '',
            cover: historyRows.first['cover'] as String? ?? '',
            favouriteId: _toInt(historyRows.first['favourite_id']),
            lastPage: _normalizeRank(_toInt(historyRows.first['last_page'])),
            viewedAt: _toInt(historyRows.first['viewed_at']),
          );

    final progressRows = await database.query(
      _viewLogTable,
      columns: const <String>['comic_id', 'last_page', 'viewed_at'],
      where: _progressOnlyWhereClause,
      orderBy: 'viewed_at DESC, comic_id DESC',
      limit: 1,
    );

    final QuickResumeProgressEntry? progressOnly = progressRows.isEmpty
        ? null
        : QuickResumeProgressEntry(
            comicId: _toInt(progressRows.first['comic_id']),
            lastPage: _normalizeRank(_toInt(progressRows.first['last_page'])),
            viewedAt: _toInt(progressRows.first['viewed_at']),
          );

    String? progressOnlyDownloadTitle;
    if (progressOnly != null &&
        (history == null || progressOnly.viewedAt >= history.viewedAt)) {
      progressOnlyDownloadTitle = await _queryCompletedDownloadTitle(
        database,
        progressOnly.comicId,
      );
    }

    final snapshot = QuickResumeSnapshot(
      history: history,
      progressOnly: progressOnly,
      progressOnlyDownloadTitle: progressOnlyDownloadTitle,
    );
    return snapshot.hasTarget ? snapshot : null;
  } on StateError {
    return null;
  }
}

/// Attempts to resolve a single history comic strictly from completed local
/// offline downloads without touching the network.
Future<QuickResumeResolvedTarget?> tryResolveOfflineComicResume(
  QuickResumeHistoryEntry entry,
) async {
  final offlinePages = await _tryLoadOfflinePages(entry.comicId);
  if (offlinePages == null) {
    return null;
  }
  final title = entry.title.isNotEmpty
      ? entry.title
      : await _loadDownloadTitleBestEffort(entry.comicId);
  final comicInfo = await _loadDownloadComicInfoBestEffort(entry.comicId);
  final cachedStatus = comicInfo == null
      ? await _loadCachedTranslationStatusBestEffort(entry.comicId)
      : null;
  return QuickResumeResolvedTarget(
    comic: ComicSimple(
      id: entry.comicId,
      cover: methods.offlineDownloadCoverUri(entry.comicId),
      title: title,
      favouriteId: entry.favouriteId,
    ),
    initRank: _clampRank(entry.lastPage, offlinePages.pages.length),
    pages: offlinePages,
    comicInfo: comicInfo,
    cachedTranslationStatus: cachedStatus,
    offline: true,
    reloadPages: () => methods.offlineDownloadPages(entry.comicId),
  );
}

/// Resolves a single comic for direct reader resume, preferring completed
/// offline downloads before falling back to online pages or series chapter
/// lookup. On any network or parse failure, throws without mutating `view_log`.
Future<QuickResumeResolvedTarget> resolveComicResume(
  QuickResumeHistoryEntry entry, {
  QuickResumeProgressEntry? progressOnly,
  bool isProgressOnlyLatest = false,
}) async {
  final offlineFast = await tryResolveOfflineComicResume(entry);
  if (offlineFast != null) {
    return offlineFast;
  }

  // Standalone comics with saved reading progress > 0 can jump straight to
  // comicPages in a single request (series entries always keep last_page == 0
  // on the parent row and track chapter progress in child rows).
  if (!isProgressOnlyLatest && entry.lastPage > 0) {
    try {
      final pages = await methods.comicPages(entry.comicId);
      if (pages.pages.isNotEmpty) {
        final localInfo = await _loadDownloadComicInfoBestEffort(entry.comicId);
        final cachedStatus = localInfo == null
            ? await _loadCachedTranslationStatusBestEffort(entry.comicId)
            : null;
        return QuickResumeResolvedTarget(
          comic: entry.toComicSimple(),
          initRank: _clampRank(entry.lastPage, pages.pages.length),
          pages: pages,
          comicInfo: localInfo,
          cachedTranslationStatus: cachedStatus,
          offline: false,
          reloadPages: () => methods.comicPages(entry.comicId),
        );
      }
    } on site.SiteParseException {
      // Fall through to chapter lookup if this aid is actually a series page.
    }
  }

  final cacheEpoch = comicTranslationCacheEpoch;
  final detail = await methods.comicDetail(entry.comicId);
  final detailInfo = detail.info.comicInfo;
  final chaptersRes = detail.chapters;
  if (chaptersRes.comics.isEmpty) {
    final detailDecision = resolveComicTranslationDecision(
      comic: entry.toComicSimple(),
      comicInfo: detailInfo,
    );
    unawaited(
      syncStandaloneComicTranslationCache(
        comic: entry.toComicSimple(),
        decision: detailDecision,
        expectedEpoch: cacheEpoch,
      ).catchError((_) {}),
    );
    final offlinePages = await _tryLoadOfflinePages(entry.comicId);
    final freshRank = await _loadViewLogBestEffort(
      entry.comicId,
      fallback: entry.lastPage,
    );
    if (offlinePages != null) {
      return QuickResumeResolvedTarget(
        comic: ComicSimple(
          id: entry.comicId,
          cover: methods.offlineDownloadCoverUri(entry.comicId),
          title: entry.title,
          favouriteId: entry.favouriteId,
        ),
        initRank: _clampRank(freshRank, offlinePages.pages.length),
        pages: offlinePages,
        comicInfo: detailInfo,
        offline: true,
        reloadPages: () => methods.offlineDownloadPages(entry.comicId),
      );
    }
    final pages = await methods.comicPages(entry.comicId);
    return QuickResumeResolvedTarget(
      comic: entry.toComicSimple(),
      initRank: _clampRank(freshRank, pages.pages.length),
      pages: pages,
      comicInfo: detailInfo,
      offline: false,
      reloadPages: () => methods.comicPages(entry.comicId),
    );
  }

  final seriesComic = entry.toComicSimple();
  final normalizedChapters = chaptersRes.comics
      .map(
        (chapter) => ComicSimple(
          id: chapter.id,
          title: chapter.title,
          cover: chapter.cover.isNotEmpty ? chapter.cover : seriesComic.cover,
          favouriteId: chapter.favouriteId,
        ),
      )
      .toList(growable: false);

  final selected = await _selectResumeChapter(
    chapters: normalizedChapters,
    progressOnly: progressOnly,
    isProgressOnlyLatest: isProgressOnlyLatest,
  );
  final targetChapter = normalizedChapters[selected.index];
  final chapterLocalInfo = await _loadDownloadComicInfoBestEffort(
    targetChapter.id,
  );
  final chapterCachedStatus = chapterLocalInfo == null
      ? await _loadCachedTranslationStatusBestEffort(targetChapter.id)
      : null;

  // Prefer completed offline pages for the selected chapter when available.
  final offlineChapterPages = await _tryLoadOfflinePages(targetChapter.id);
  if (offlineChapterPages != null) {
    final offlineChapter = ComicSimple(
      id: targetChapter.id,
      cover: methods.offlineDownloadCoverUri(targetChapter.id),
      title: targetChapter.title,
      favouriteId: targetChapter.favouriteId,
    );
    return QuickResumeResolvedTarget(
      comic: offlineChapter,
      initRank: _clampRank(selected.lastPage, offlineChapterPages.pages.length),
      pages: offlineChapterPages,
      chapters: normalizedChapters,
      chapterIndex: selected.index,
      series: seriesComic,
      comicInfo: chapterLocalInfo,
      seriesInfo: detailInfo,
      cachedTranslationStatus: chapterCachedStatus,
      offline: true,
      reloadPages: () => methods.offlineDownloadPages(targetChapter.id),
    );
  }

  final chapterPages = await methods.comicPages(targetChapter.id);
  return QuickResumeResolvedTarget(
    comic: targetChapter,
    initRank: _clampRank(selected.lastPage, chapterPages.pages.length),
    pages: chapterPages,
    chapters: normalizedChapters,
    chapterIndex: selected.index,
    series: seriesComic,
    comicInfo: chapterLocalInfo,
    seriesInfo: detailInfo,
    cachedTranslationStatus: chapterCachedStatus,
    offline: false,
    reloadPages: () => methods.comicPages(targetChapter.id),
  );
}

/// Attempts to resolve [snapshot] strictly from completed local offline
/// downloads without touching the network.
Future<QuickResumeResolvedTarget?> tryResolveOfflineQuickResume(
  QuickResumeSnapshot snapshot,
) async {
  if (snapshot.isProgressOnlyLatest) {
    final progress = snapshot.progressOnly!;
    final offlinePages = await _tryLoadOfflinePages(progress.comicId);
    if (offlinePages != null) {
      final title =
          snapshot.progressOnlyDownloadTitle ??
          await _loadDownloadTitleBestEffort(progress.comicId);
      final comicInfo = await _loadDownloadComicInfoBestEffort(
        progress.comicId,
      );
      final cachedStatus = comicInfo == null
          ? await _loadCachedTranslationStatusBestEffort(progress.comicId)
          : null;
      return QuickResumeResolvedTarget(
        comic: ComicSimple(
          id: progress.comicId,
          cover: methods.offlineDownloadCoverUri(progress.comicId),
          title: title,
          favouriteId: 0,
        ),
        initRank: _clampRank(progress.lastPage, offlinePages.pages.length),
        pages: offlinePages,
        // A zero-page history row may be an unrelated standalone, not this
        // download's parent. Keep the legacy progress row metadata-less until
        // identity is known, without transferring series metadata/preferences.
        preserveProgressOnly:
            snapshot.history?.lastPage == 0 &&
            snapshot.history!.comicId != progress.comicId,
        comicInfo: comicInfo,
        cachedTranslationStatus: cachedStatus,
        offline: true,
        reloadPages: () => methods.offlineDownloadPages(progress.comicId),
      );
    }
  }

  final history = snapshot.history;
  if (history != null && !snapshot.isProgressOnlyLatest) {
    return tryResolveOfflineComicResume(history);
  }

  return null;
}

/// Resolves [snapshot] for online or series-chapter reading.
///
/// Offline completed downloads are always preferred before issuing page
/// requests. On any network or parse failure, throws without mutating `view_log`.
Future<QuickResumeResolvedTarget> resolveOnlineQuickResume(
  QuickResumeSnapshot snapshot,
) async {
  final offlineFast = await tryResolveOfflineQuickResume(snapshot);
  if (offlineFast != null) {
    return offlineFast;
  }

  final history = snapshot.history;
  if (history == null) {
    throw StateError('暂无可续读记录');
  }

  return resolveComicResume(
    history,
    progressOnly: snapshot.progressOnly,
    isProgressOnlyLatest: snapshot.isProgressOnlyLatest,
  );
}

/// Builds a [ComicReaderScreen] from [target] without triggering duplicate
/// initial page fetches.
ComicReaderScreen buildQuickResumeReaderScreen(
  QuickResumeResolvedTarget target,
) {
  ComicPagesResult? prefetched = target.pages;
  Future<ComicPagesResult> loadResult() {
    final initial = prefetched;
    if (initial != null) {
      prefetched = null;
      return Future<ComicPagesResult>.value(initial);
    }
    return target.reloadPages();
  }

  return ComicReaderScreen(
    comic: target.comic,
    initRank: target.initRank,
    chapters: target.chapters,
    chapterIndex: target.chapterIndex,
    series: target.series,
    comicInfo: target.comicInfo,
    seriesInfo: target.seriesInfo,
    cachedTranslationStatus: target.cachedTranslationStatus,
    preserveProgressOnly: target.preserveProgressOnly,
    loadResult: loadResult,
  );
}

/// Launches quick resume from the home screen.
///
/// Offline downloads open [ComicReaderScreen] immediately without any network
/// calls; online comics and series open [QuickResumeLoadingScreen] which
/// supports error retry and replaces itself with [ComicReaderScreen].
Future<void> launchQuickResume(
  BuildContext context, {
  VoidCallback? onUnavailable,
}) async {
  final snapshot = await loadQuickResumeSnapshot();
  if (!context.mounted) {
    return;
  }
  if (snapshot == null) {
    onUnavailable?.call();
    return;
  }

  final offlineTarget = await tryResolveOfflineQuickResume(snapshot);
  if (!context.mounted) {
    return;
  }
  if (offlineTarget != null) {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) =>
            buildQuickResumeReaderScreen(offlineTarget),
      ),
    );
    return;
  }

  if (snapshot.history == null) {
    onUnavailable?.call();
    defaultToast(context, '暂无可续读记录');
    return;
  }

  await Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (BuildContext context) =>
          QuickResumeLoadingScreen(initialSnapshot: snapshot),
    ),
  );
}

/// Optional test override for visibility-gated quick-resume availability probes.
typedef QuickResumeSnapshotLoader =
    Future<QuickResumeSnapshot?> Function(String owner);

QuickResumeSnapshotLoader? _quickResumeSnapshotLoaderForTest;

@visibleForTesting
void setQuickResumeSnapshotLoaderForTest(QuickResumeSnapshotLoader? loader) {
  _quickResumeSnapshotLoaderForTest = loader;
}

/// Manages visibility-gated quick-resume probes and tap launching for screens
/// that remain mounted while covered by another route or inactive in a tab stack.
class QuickResumeRefreshController with RouteAware {
  final String owner;
  final VoidCallback _onStateChanged;
  final Future<void> Function(
    BuildContext context, {
    VoidCallback? onUnavailable,
  })
  _launchQuickResume;

  ModalRoute<void>? _subscribedRoute;
  StreamSubscription<void>? _historySub;

  bool _disposed = false;
  bool _supported;
  bool _hasQuickResume = false;
  bool _opening = false;
  bool _pendingRefresh = false;
  bool _routeVisible = false;
  bool _tickerEnabled = false;
  bool _feedActive = false;
  bool _visibilityDependenciesSynced = false;
  int _loadSeq = 0;
  int? _inFlightSeq;
  int _returnEpoch = 0;

  QuickResumeRefreshController({
    required this.owner,
    required VoidCallback onStateChanged,
    bool initiallySupported = true,
    Future<void> Function(BuildContext context, {VoidCallback? onUnavailable})
        launchAction =
        launchQuickResume,
  }) : _onStateChanged = onStateChanged,
       _supported = initiallySupported,
       _launchQuickResume = launchAction {
    _syncHistorySubscription();
    if (_supported) {
      _pendingRefresh = true;
    }
  }

  bool get hasQuickResume => _hasQuickResume;

  bool get opening => _opening;

  @visibleForTesting
  bool get hasInFlightRefreshForTest => _hasActiveInFlightRefresh;

  bool get _hasActiveInFlightRefresh =>
      _inFlightSeq != null && _inFlightSeq == _loadSeq;

  bool get _isVisible =>
      !_disposed &&
      _supported &&
      _routeVisible &&
      _tickerEnabled &&
      _feedActive;

  void _notify() {
    if (!_disposed) {
      _onStateChanged();
    }
  }

  void _invalidateInFlight({bool markPending = false}) {
    _loadSeq++;
    _inFlightSeq = null;
    if (markPending && _supported && !_disposed) {
      _pendingRefresh = true;
    }
  }

  void _syncHistorySubscription() {
    if (_disposed || !_supported) {
      _historySub?.cancel();
      _historySub = null;
      return;
    }
    _historySub ??= historyChanges.listen((_) {
      requestRefresh();
    });
  }

  void setSupported(
    bool supported, {
    bool clearQuickResumeWhenUnsupported = false,
  }) {
    if (_disposed) {
      return;
    }
    final changed = _supported != supported;
    _supported = supported;
    _syncHistorySubscription();
    if (!supported) {
      _invalidateInFlight();
      _pendingRefresh = false;
      if (clearQuickResumeWhenUnsupported) {
        _hasQuickResume = false;
      }
      return;
    }
    if (changed || _pendingRefresh) {
      requestRefresh();
    }
  }

  void syncDependencies(BuildContext context) {
    if (_disposed) {
      return;
    }
    final route = ModalRoute.of(context);
    final wasRouteVisible = _routeVisible;
    final wasVisible = _isVisible;
    final nextRouteVisible = route?.isCurrent ?? true;
    _tickerEnabled = TickerMode.of(context);
    _feedActive = FeedVisibilityScope.isActiveOf(context);
    _routeVisible = nextRouteVisible;

    if (_visibilityDependenciesSynced && !wasRouteVisible && nextRouteVisible) {
      _returnEpoch++;
      if (_supported) {
        _pendingRefresh = true;
      }
    }
    _visibilityDependenciesSynced = true;

    if (wasVisible && !_isVisible && _hasActiveInFlightRefresh) {
      _invalidateInFlight(markPending: true);
    }

    if (route != null && !identical(route, _subscribedRoute)) {
      if (_subscribedRoute != null) {
        routeObserver.unsubscribe(this);
      }
      _subscribedRoute = route;
      routeObserver.subscribe(this, route);
    }

    _flushPendingIfVisible();
  }

  @override
  void didPush() {
    if (_disposed) {
      return;
    }
    _routeVisible = _subscribedRoute?.isCurrent ?? true;
    _flushPendingIfVisible();
  }

  @override
  void didPushNext() {
    if (_disposed) {
      return;
    }
    _routeVisible = false;
    if (_hasActiveInFlightRefresh) {
      _invalidateInFlight(markPending: true);
    }
  }

  @override
  void didPopNext() {
    if (_disposed) {
      return;
    }
    _routeVisible = true;
    _returnEpoch++;
    if (_supported) {
      _pendingRefresh = true;
      _flushPendingIfVisible();
    }
  }

  @override
  void didPop() {
    if (_disposed) {
      return;
    }
    _routeVisible = false;
    _pendingRefresh = false;
    _invalidateInFlight();
  }

  void requestRefresh() {
    if (_disposed || !_supported) {
      return;
    }
    if (!_isVisible) {
      _invalidateInFlight(markPending: true);
      return;
    }
    _pendingRefresh = false;
    unawaited(_refresh());
  }

  void _flushPendingIfVisible() {
    if (!_pendingRefresh || !_isVisible) {
      return;
    }
    _pendingRefresh = false;
    unawaited(_refresh());
  }

  Future<void> _refresh() async {
    if (_disposed || !_supported) {
      return;
    }
    final seq = ++_loadSeq;
    _inFlightSeq = seq;
    try {
      final loader = _quickResumeSnapshotLoaderForTest;
      final snapshot = loader != null
          ? await loader(owner)
          : await loadQuickResumeSnapshot();
      if (_disposed || !_supported || seq != _loadSeq) {
        return;
      }
      final nextHas = snapshot != null;
      if (_hasQuickResume != nextHas) {
        _hasQuickResume = nextHas;
        _notify();
      }
    } catch (_) {
      // Local-only best-effort check; never block screen rendering.
    } finally {
      if (_inFlightSeq == seq) {
        _inFlightSeq = null;
      }
    }
  }

  Future<void> handleTap(
    BuildContext context, {
    required bool canLaunch,
  }) async {
    if (_disposed || _opening || !canLaunch) {
      return;
    }
    _opening = true;
    _notify();
    final returnEpochBeforeTap = _returnEpoch;
    var unavailable = false;
    try {
      await _launchQuickResume(
        context,
        onUnavailable: () {
          unavailable = true;
          if (!_disposed && _hasQuickResume) {
            _hasQuickResume = false;
            _notify();
          }
        },
      );
    } finally {
      if (!_disposed) {
        _opening = false;
        _notify();
        if (!unavailable &&
            _returnEpoch == returnEpochBeforeTap &&
            !_hasActiveInFlightRefresh &&
            !_pendingRefresh) {
          requestRefresh();
        }
      }
    }
  }

  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _pendingRefresh = false;
    _invalidateInFlight();
    _historySub?.cancel();
    _historySub = null;
    if (_subscribedRoute != null) {
      routeObserver.unsubscribe(this);
      _subscribedRoute = null;
    }
  }
}

/// Lightweight loading & retry route used while resolving an online comic or
/// series chapter for quick resume.
///
/// Displays no comic title or cover to remain privacy-friendly and writes no
/// history on failure.
class QuickResumeLoadingScreen extends StatefulWidget {
  final QuickResumeSnapshot initialSnapshot;

  const QuickResumeLoadingScreen({super.key, required this.initialSnapshot});

  @override
  State<QuickResumeLoadingScreen> createState() =>
      _QuickResumeLoadingScreenState();
}

class _QuickResumeLoadingScreenState extends State<QuickResumeLoadingScreen> {
  int _attemptSeq = 0;
  bool _loading = true;
  Object? _error;
  StackTrace? _stackTrace;
  ModalRoute<dynamic>? _route;

  @override
  void initState() {
    super.initState();
    unawaited(_resolve(useInitialSnapshot: true));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
  }

  Future<void> _resolve({required bool useInitialSnapshot}) async {
    final seq = ++_attemptSeq;
    try {
      final snapshot = useInitialSnapshot
          ? widget.initialSnapshot
          : (await loadQuickResumeSnapshot() ?? widget.initialSnapshot);
      final target = await resolveOnlineQuickResume(snapshot);
      if (!mounted || seq != _attemptSeq) {
        return;
      }
      final route = _route ?? ModalRoute.of(context);
      if (route == null || !route.isCurrent) {
        return;
      }
      Navigator.of(context).pushReplacement(
        MaterialPageRoute<void>(
          builder: (BuildContext context) =>
              buildQuickResumeReaderScreen(target),
        ),
      );
    } catch (error, stackTrace) {
      if (!mounted || seq != _attemptSeq) {
        return;
      }
      final route = _route ?? ModalRoute.of(context);
      if (route == null || !route.isCurrent) {
        return;
      }
      setState(() {
        _loading = false;
        _error = error;
        _stackTrace = stackTrace;
      });
    }
  }

  Future<void> _retry() async {
    if (!mounted) {
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
      _stackTrace = null;
    });
    await _resolve(useInitialSnapshot: false);
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return Scaffold(appBar: AppBar(), body: const ContentLoading());
    }
    return Scaffold(
      appBar: AppBar(),
      body: ContentError(
        error: _error,
        stackTrace: _stackTrace,
        onRefresh: _retry,
      ),
    );
  }
}

/// Home AppBar title widget that seamlessly integrates a privacy-friendly
/// quick-resume trigger beside [title] when [showQuickResume] is true.
class QuickResumeTitleBar extends StatelessWidget {
  final String title;
  final bool showQuickResume;
  final bool busy;
  final VoidCallback onQuickResume;

  const QuickResumeTitleBar({
    super.key,
    required this.title,
    required this.showQuickResume,
    required this.onQuickResume,
    this.busy = false,
  });

  @override
  Widget build(BuildContext context) {
    if (!showQuickResume) {
      return Text(title, maxLines: 1, overflow: TextOverflow.ellipsis);
    }

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final textScale = MediaQuery.textScalerOf(context).scale(1.0);
        final showLabel =
            constraints.maxWidth >= _quickResumeLabelMinTitleWidth &&
            textScale <= _quickResumeLabelMaxTextScale;
        final gap = showLabel ? 6.0 : 4.0;
        return Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Flexible(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                softWrap: false,
              ),
            ),
            SizedBox(width: gap),
            QuickResumeButton(
              compact: !showLabel,
              busy: busy,
              onPressed: onQuickResume,
            ),
          ],
        );
      },
    );
  }
}

/// Privacy-friendly compact quick-resume button placed in the home AppBar title.
class QuickResumeButton extends StatelessWidget {
  final bool compact;
  final bool busy;
  final VoidCallback onPressed;

  const QuickResumeButton({
    super.key,
    required this.compact,
    required this.onPressed,
    this.busy = false,
  });

  @override
  Widget build(BuildContext context) {
    final fgColor =
        IconTheme.of(context).color ??
        DefaultTextStyle.of(context).style.color ??
        Theme.of(context).colorScheme.onPrimary;
    final bgColor = fgColor.withValues(alpha: 0.14);
    final borderColor = fgColor.withValues(alpha: 0.28);

    final Widget content = busy
        ? SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(
              strokeWidth: 1.8,
              valueColor: AlwaysStoppedAnimation<Color>(fgColor),
            ),
          )
        : compact
        ? Icon(Icons.auto_stories_rounded, size: 17, color: fgColor)
        : Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.auto_stories_rounded, size: 15, color: fgColor),
              const SizedBox(width: 3),
              Text(
                '续读',
                maxLines: 1,
                softWrap: false,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  height: 1.1,
                  color: fgColor,
                ),
              ),
            ],
          );

    return Tooltip(
      message: '继续上次阅读',
      child: Semantics(
        button: true,
        enabled: !busy,
        label: '继续上次阅读',
        child: Material(
          key: quickResumeButtonKey,
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: busy ? null : onPressed,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 36),
              child: Center(
                widthFactor: 1.0,
                child: Container(
                  height: 28,
                  width: compact ? 28 : null,
                  padding: compact
                      ? EdgeInsets.zero
                      : const EdgeInsets.symmetric(horizontal: 8),
                  decoration: BoxDecoration(
                    color: bgColor,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: borderColor, width: 0.8),
                  ),
                  alignment: Alignment.center,
                  child: content,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Unified detail-page reading entry: one clear primary CTA ("开始阅读" or
/// "继续第N页/第N章") paired with a compact "从头阅读" secondary pill when
/// resume progress exists. Preserves stable `READ_BUTTON` and
/// `CONTINUE_READ_BUTTON` keys without narrow-screen overflow.
class DetailReadingActionGroup extends StatelessWidget {
  final bool hasProgress;
  final String primaryLabel;
  final String heroTag;
  final VoidCallback onPrimaryPressed;
  final VoidCallback? onRestartPressed;
  final double reservedLeftWidth;
  final bool enabled;
  final bool loading;

  const DetailReadingActionGroup({
    super.key,
    required this.hasProgress,
    required this.primaryLabel,
    required this.heroTag,
    required this.onPrimaryPressed,
    this.onRestartPressed,
    this.reservedLeftWidth = 0,
    this.enabled = true,
    this.loading = false,
  });

  @override
  Widget build(BuildContext context) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final availableWidth = screenWidth - reservedLeftWidth - 40;
    final maxLabelWidth = (availableWidth - 72).clamp(88.0, 220.0);
    final colorScheme = Theme.of(context).colorScheme;
    final bool interactive = enabled && !loading;
    final Color? disabledBg = !enabled
        ? colorScheme.surfaceContainerHighest
        : null;
    final Color? disabledFg = !enabled
        ? colorScheme.onSurface.withValues(alpha: 0.38)
        : null;
    final double? disabledElevation = !enabled ? 0 : null;

    Widget buildLabel(String text) => ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxLabelWidth),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        softWrap: false,
      ),
    );

    Widget buildPrimaryIcon(IconData idleIcon) {
      if (!loading) {
        return Icon(idleIcon);
      }
      return SizedBox(
        width: 18,
        height: 18,
        child: CircularProgressIndicator(
          strokeWidth: 2.2,
          color: disabledFg ?? colorScheme.onPrimaryContainer,
        ),
      );
    }

    if (!hasProgress) {
      return FloatingActionButton.extended(
        key: const Key('READ_BUTTON'),
        heroTag: heroTag,
        onPressed: interactive ? onPrimaryPressed : null,
        backgroundColor: disabledBg,
        foregroundColor: disabledFg,
        elevation: disabledElevation,
        highlightElevation: disabledElevation,
        icon: buildPrimaryIcon(Icons.menu_book),
        label: buildLabel(primaryLabel),
      );
    }

    final Color restartContentColor = interactive
        ? colorScheme.onSurfaceVariant
        : colorScheme.onSurface.withValues(alpha: 0.38);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        if (onRestartPressed != null) ...[
          Material(
            key: const Key('READ_BUTTON'),
            color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.94),
            elevation: enabled ? 2 : 0,
            shape: StadiumBorder(
              side: BorderSide(color: colorScheme.outlineVariant, width: 0.8),
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: interactive ? onRestartPressed : null,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 7,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.restart_alt,
                      size: 16,
                      color: restartContentColor,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      '从头阅读',
                      maxLines: 1,
                      softWrap: false,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: restartContentColor,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
        ],
        KeyedSubtree(
          key: const Key('CONTINUE_READ_BUTTON'),
          child: FloatingActionButton.extended(
            heroTag: heroTag,
            onPressed: interactive ? onPrimaryPressed : null,
            backgroundColor: disabledBg,
            foregroundColor: disabledFg,
            elevation: disabledElevation,
            highlightElevation: disabledElevation,
            icon: buildPrimaryIcon(Icons.auto_stories),
            label: buildLabel(primaryLabel),
          ),
        ),
      ],
    );
  }
}

/// Saved local reading progress for a chapter row in `view_log`.
typedef ChapterViewLog = ({int lastPage, int viewedAt});

/// Batch-loads local `view_log` progress for [chapterIds] in chunked queries
/// without N+1 queries or network access.
Future<Map<int, ChapterViewLog>> loadChapterViewLogs(
  List<int> chapterIds,
) async {
  if (chapterIds.isEmpty) {
    return const <int, ChapterViewLog>{};
  }
  final Database database;
  try {
    database = storage.db;
  } on StateError {
    return const <int, ChapterViewLog>{};
  }

  final uniqueIds = chapterIds.toSet().toList(growable: false);
  final result = <int, ChapterViewLog>{};
  for (
    var start = 0;
    start < uniqueIds.length;
    start += historyBatchQueryChunkSize
  ) {
    final end = start + historyBatchQueryChunkSize < uniqueIds.length
        ? start + historyBatchQueryChunkSize
        : uniqueIds.length;
    final chunk = uniqueIds.sublist(start, end);
    final placeholders = List<String>.filled(chunk.length, '?').join(', ');
    final rows = await database.rawQuery(
      'SELECT comic_id, last_page, viewed_at FROM $_viewLogTable '
      'WHERE comic_id IN ($placeholders)',
      chunk,
    );
    for (final row in rows) {
      final comicId = _toInt(row['comic_id']);
      result[comicId] = (
        lastPage: _normalizeRank(_toInt(row['last_page'])),
        viewedAt: _toInt(row['viewed_at']),
      );
    }
  }
  return result;
}

/// Picks the latest-read chapter index and saved page from [chapters] and
/// [chapterLogs], returning `null` when no chapter has a saved record.
({int index, int lastPage})? selectLatestReadChapter(
  List<ComicSimple> chapters,
  Map<int, ChapterViewLog> chapterLogs,
) {
  if (chapters.isEmpty || chapterLogs.isEmpty) {
    return null;
  }
  var bestIndex = -1;
  var bestViewedAt = -1;
  var bestLastPage = -1;
  for (var i = 0; i < chapters.length; i++) {
    final log = chapterLogs[chapters[i].id];
    if (log == null) continue;
    final isBetter =
        bestIndex < 0 ||
        log.viewedAt > bestViewedAt ||
        (log.viewedAt == bestViewedAt && log.lastPage > bestLastPage) ||
        (log.viewedAt == bestViewedAt &&
            log.lastPage == bestLastPage &&
            i > bestIndex);
    if (isBetter) {
      bestIndex = i;
      bestViewedAt = log.viewedAt;
      bestLastPage = log.lastPage;
    }
  }
  if (bestIndex < 0) return null;
  return (index: bestIndex, lastPage: bestLastPage);
}

Future<({int index, int lastPage})> _selectResumeChapter({
  required List<ComicSimple> chapters,
  QuickResumeProgressEntry? progressOnly,
  bool isProgressOnlyLatest = false,
}) async {
  if (isProgressOnlyLatest && progressOnly != null) {
    final directIndex = chapters.indexWhere(
      (chapter) => chapter.id == progressOnly.comicId,
    );
    if (directIndex >= 0) {
      return (index: directIndex, lastPage: progressOnly.lastPage);
    }
  }

  final chapterLogs = await loadChapterViewLogs(
    chapters.map((chapter) => chapter.id).toList(growable: false),
  );
  return selectLatestReadChapter(chapters, chapterLogs) ??
      (index: 0, lastPage: 0);
}

Future<ComicPagesResult?> _tryLoadOfflinePages(int comicId) async {
  try {
    final result = await methods.offlineDownloadPages(comicId);
    if (result.pages.isEmpty) {
      return null;
    }
    return result;
  } on OfflineDownloadImageException {
    return null;
  } on StateError {
    return null;
  }
}

Future<String?> _queryCompletedDownloadTitle(
  Database database,
  int comicId,
) async {
  final rows = await database.query(
    _downloadsTable,
    columns: const <String>['title'],
    where:
        'id = ? AND deleting = 0 AND status = ? '
        'AND fetch_page != 0 AND page_count > 0 AND page_down >= page_count',
    whereArgs: <Object?>[comicId, downloadStatusSuccess],
    limit: 1,
  );
  if (rows.isEmpty) {
    return null;
  }
  return rows.first['title'] as String? ?? '';
}

Future<String> _loadDownloadTitleBestEffort(int comicId) async {
  try {
    return await _queryCompletedDownloadTitle(storage.db, comicId) ?? '';
  } catch (_) {
    return '';
  }
}

Future<ComicInfo?> _loadDownloadComicInfoBestEffort(int comicId) async {
  try {
    final rows = await storage.db.query(
      _downloadsTable,
      columns: const <String>[
        'fetched_info',
        'labels_json',
        'tags_json',
        'description',
      ],
      where: 'id = ? AND deleting = 0 AND fetched_info != 0',
      whereArgs: <Object?>[comicId],
      limit: 1,
    );
    if (rows.isEmpty) {
      return null;
    }
    final row = rows.first;
    final labels = _decodeStringList(row['labels_json'] as String?);
    final tags = _decodeStringList(row['tags_json'] as String?);
    final description = row['description'] as String? ?? '';
    if (labels.isEmpty && tags.isEmpty) {
      return null;
    }
    return ComicInfo(labels: labels, tags: tags, description: description);
  } catch (_) {
    return null;
  }
}

List<String> _decodeStringList(String? raw) {
  if (raw == null || raw.trim().isEmpty) {
    return const <String>[];
  }
  try {
    final decoded = jsonDecode(raw);
    if (decoded is List) {
      return decoded.map((e) => '$e').toList(growable: false);
    }
  } catch (_) {}
  return const <String>[];
}

Future<ComicTranslationStatus?> _loadCachedTranslationStatusBestEffort(
  int comicId,
) async {
  try {
    return await loadCachedComicTranslationStatus(comicId);
  } catch (_) {
    return null;
  }
}

Future<int> _loadViewLogBestEffort(int comicId, {int fallback = 0}) async {
  try {
    return await methods.loadViewLog(comicId);
  } catch (_) {
    return fallback;
  }
}

int _normalizeRank(int rank) => rank < 0 ? 0 : rank;

int _clampRank(int rank, int pageCount) {
  if (pageCount <= 0) {
    return 0;
  }
  return _normalizeRank(rank).clamp(0, pageCount - 1);
}

int _toInt(Object? value) {
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  return 0;
}
