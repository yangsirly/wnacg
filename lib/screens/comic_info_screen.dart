import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/downloads.dart'
    show downloadStatusFailed, downloadStatusPending, downloadStatusSuccess;
import 'package:wnacg/backend/favorite_membership.dart' as fm;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/translation_visibility.dart';
import 'package:wnacg/lab/comments/comments_sheet.dart';
import 'package:wnacg/lab/discover/creator_watch.dart'
    show parseCreatorTitleCandidates;
import 'package:wnacg/lab/discover/creator_watch_screen.dart';
import 'package:wnacg/lab/discover/discover_access.dart' as discover_access;
import 'package:wnacg/lab/discover/discover_filter.dart';
import 'package:wnacg/lab/discover/discover_store.dart'
    show normalizeDiscoverOrigin;
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_detail_feedback.dart';
import 'package:wnacg/lab/recommend/recommend_stats.dart';
import 'package:wnacg/lab/shelf/later_button.dart';
import 'package:wnacg/lab/shelf/later_controller.dart';
import 'package:wnacg/lab/shelf/shelf_models.dart';

import '../basic/commons.dart';
import '../configs/content_convert.dart';
import '../configs/host.dart' as host_config;
import '../configs/login_state.dart';
import '../configs/themes.dart' show appShouldReduceMotion;
import 'browser_screen.dart';
import 'comic_reader_screen.dart';
import 'components/comic_detail_overview.dart';
import 'components/comic_detail_selectable_title.dart';
import 'components/comic_detail_tag_chip.dart';
import 'components/comic_detail_tags.dart';
import 'components/content_builder.dart';
import 'components/detail_cover_motion.dart';
import 'components/detail_preview.dart';
import 'components/favorite_feedback_button.dart';
import 'components/favorite_folder_picker.dart';
import 'components/images.dart';
import 'components/quick_resume.dart';
import 'components/series_detail_preview.dart';
import 'favourite_screen.dart';

const Key comicInfoCoverTapKey = Key('COMIC_INFO_COVER_TAP');
const Key comicInfoUploaderLinkKey = Key('COMIC_INFO_UPLOADER_LINK');
const Key comicInfoUploaderPlainKey = Key('COMIC_INFO_UPLOADER_PLAIN');
const Key comicInfoFavoriteSuccessSnackBarKey =
    Key('COMIC_INFO_FAVORITE_SUCCESS_SNACKBAR');
const Key comicInfoFavoriteConfirmedIconKey =
    Key('COMIC_INFO_FAVORITE_CONFIRMED_ICON');
const Key comicInfoFavoriteUnfilledIconKey =
    Key('COMIC_INFO_FAVORITE_UNFILLED_ICON');
const Key comicInfoFavoriteUnverifiedIconKey =
    Key('COMIC_INFO_FAVORITE_UNVERIFIED_ICON');
const Key comicInfoFavoriteSubmittingKey =
    Key('COMIC_INFO_FAVORITE_SUBMITTING');
const Key comicInfoFavoriteLoadingKey = Key('COMIC_INFO_FAVORITE_LOADING');
const Key comicInfoStaleSourceBannerKey = Key('COMIC_INFO_STALE_SOURCE_BANNER');
const Key comicInfoChapterToggleKey = Key('COMIC_INFO_CHAPTER_TOGGLE');
const Key comicInfoDirectoryButtonKey = Key('COMIC_INFO_DIRECTORY_BUTTON');
const Key comicInfoQuickActionsKey = Key('COMIC_INFO_QUICK_ACTIONS');
const Key comicInfoLaterButtonKey = Key('COMIC_INFO_LATER_BUTTON');
const Key comicInfoCommentsButtonKey = Key('COMIC_INFO_COMMENTS_BUTTON');

/// 写入后的同夹回查最多读取的页数：覆盖第 2 页成员，但不遍历整个收藏库；
/// 超出范围时保留“待确认”，不猜成功。
const int _favoriteReadbackMaxPages = 2;

class ComicInfoScreen extends StatefulWidget {
  final ComicSimple comicSimple;
  final RecommendStatsAttribution? recommendationAttribution;
  final Future<bool> Function(BuildContext context)? _openLoginForTest;
  final ShelfLaterController? _laterControllerForTest;

  const ComicInfoScreen(
    this.comicSimple, {
    super.key,
    this.recommendationAttribution,
    @visibleForTesting
    Future<bool> Function(BuildContext context)? openLoginForTest,
    @visibleForTesting ShelfLaterController? laterControllerForTest,
  }) : _openLoginForTest = openLoginForTest,
       _laterControllerForTest = laterControllerForTest;

  @override
  State<StatefulWidget> createState() => _ComicInfoScreenState();
}

class _ComicDownloadStatus {
  final int completedCount;
  final int pendingCount;
  final int failedCount;
  final int totalCount;
  final Set<int> coveredIds;

  const _ComicDownloadStatus({
    required this.completedCount,
    required this.pendingCount,
    required this.failedCount,
    required this.totalCount,
    required this.coveredIds,
  });

  bool get isAllCovered =>
      totalCount > 0 && completedCount + pendingCount >= totalCount;

  bool get isAllCompleted => totalCount > 0 && completedCount >= totalCount;
}

class _SeriesProgress {
  final Map<int, ChapterViewLog> logs;
  final ({int index, int lastPage})? latest;

  const _SeriesProgress({
    this.logs = const <int, ChapterViewLog>{},
    this.latest,
  });

  static const _SeriesProgress empty = _SeriesProgress();

  bool get hasResumeProgress =>
      latest != null && (latest!.index > 0 || latest!.lastPage > 0);
}

enum _DetailFavoriteVisualState {
  confirmed,
  unverifiedPending,
  unfilled,
}

enum _FavoriteBusyPhase {
  none,
  loadingFolders,
  waitingForUser,
  checkingFolder,
  submitting,
}

class _ComicInfoScreenState extends State<ComicInfoScreen> with RouteAware {
  late Future<site.ComicDetailResult> _detailFuture;
  ValueNotifier<int> _positionNotifier = ValueNotifier<int>(0);
  ValueNotifier<_SeriesProgress> _seriesProgressNotifier =
      ValueNotifier<_SeriesProgress>(_SeriesProgress.empty);
  ValueNotifier<_ComicDownloadStatus?> _downloadStatusNotifier =
      ValueNotifier<_ComicDownloadStatus?>(null);
  final List<ChangeNotifier> _retiredNotifiers = <ChangeNotifier>[];
  List<ComicSimple> _loadedChapters = const <ComicSimple>[];
  bool _chaptersExpanded = false;
  int _progressLoadSeq = 0;
  int _downloadStatusSeq = 0;
  ComicTranslationStatus? _cachedTranslationStatus;
  ModalRoute<void>? _subscribedRoute;
  bool _favouriting = false;
  _FavoriteBusyPhase _favoriteBusyPhase = _FavoriteBusyPhase.none;
  (account.AccountSessionToken, int, int)? _probingFavoriteDetail;
  int _favoriteProbeSeq = 0;
  (account.AccountSessionToken, int, int, bool?, int)? _unverifiedFavorite;
  account.AccountSessionToken? _confirmedDirectToken;
  bool _openingPreview = false;
  final _detailMessenger = GlobalKey<ScaffoldMessengerState>();
  final GlobalKey _chapterHeaderKey = GlobalKey();
  ValueNotifier<bool> _coverSettled = ValueNotifier<bool>(false);
  bool _detailCoverDone = false;
  late String _detailHost;
  bool _detailLoaded = false;
  int _detailGeneration = 0;
  int _detailHostGeneration = 0;
  int _hostGeneration = 0;
  int _renderedHostGeneration = 0;
  int _favoriteGeneration = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route != null && !identical(route, _subscribedRoute)) {
      if (_subscribedRoute != null) {
        routeObserver.unsubscribe(this);
      }
      routeObserver.subscribe(this, route);
      _subscribedRoute = route;
    }
  }

  @override
  void didPopNext() {
    scheduleMicrotask(() {
      if (!mounted) return;
      if (!_isDetailHostCurrent ||
          (!_detailLoaded && _detailHostGeneration != _hostGeneration)) {
        _reloadDetail();
        return;
      }
      if (_renderedHostGeneration != _hostGeneration) {
        setState(() {});
      }
      if (_clearStaleFavoriteTransientState()) {
        setState(() {});
      }
      if (_loadedChapters.isNotEmpty) {
        unawaited(_refreshSeriesProgress(_loadedChapters));
      } else {
        unawaited(_refreshStandalonePosition());
      }
      unawaited(_refreshDownloadStatus(_detailFuture));
      _maybeScheduleFavoriteProbe();
    });
  }

  bool get _isDetailHostCurrent => _detailHost == host_config.host;

  bool _isCurrentDetailScope({
    required int detailGeneration,
    required int hostGeneration,
    String? expectedHost,
  }) {
    return mounted &&
        detailGeneration == _detailGeneration &&
        hostGeneration == _hostGeneration &&
        _isDetailHostCurrent &&
        (expectedHost == null || _detailHost == expectedHost);
  }

  void _reloadDetail() {
    if (!mounted) return;
    _chaptersExpanded = false;
    _progressLoadSeq++;
    _downloadStatusSeq++;
    _favoriteGeneration++;
    _resetFavoriteTransientState();
    _loadedChapters = const <ComicSimple>[];
    _seriesProgressNotifier.value = _SeriesProgress.empty;
    _downloadStatusNotifier.value = null;
    setState(() {
      _detailFuture = _startDetailLoad();
    });
    unawaited(_refreshStandalonePosition());
    unawaited(_refreshDownloadStatus(_detailFuture));
  }

  Future<site.ComicDetailResult> _startDetailLoad() {
    _detailHost = host_config.host;
    _detailLoaded = false;
    _detailGeneration++;
    _detailHostGeneration = _hostGeneration;
    _detailCoverDone = widget.comicSimple.cover.trim().isEmpty;
    if (_coverSettled.value != _detailCoverDone) {
      _coverSettled.value = _detailCoverDone;
    }
    final future = _loadDetail(
      generation: _detailGeneration,
      hostGeneration: _hostGeneration,
      requestHost: _detailHost,
    );
    // Ensure _detailFuture always has an error observer even if the screen is
    // disposed before build() subscribes (e.g. retry immediately followed by
    // pop), while still delivering errors to FutureBuilder/ContentBuilder.
    future.ignore();
    return future;
  }

  Future<site.ComicDetailResult> _loadDetail({
    required int generation,
    required int hostGeneration,
    required String requestHost,
  }) async {
    final cacheEpoch = comicTranslationCacheEpoch;
    final comicId = widget.comicSimple.id;
    final detail = await methods.comicDetail(comicId);
    if (!_isCurrentDetailScope(
          detailGeneration: generation,
          hostGeneration: hostGeneration,
          expectedHost: requestHost,
        ) ||
        comicId != widget.comicSimple.id) {
      return detail;
    }
    _detailLoaded = true;
    _loadedChapters = detail.chapters.comics;
    unawaited(
      _recordDiscoverDetailMetadata(
        detail: detail,
        generation: generation,
        hostGeneration: hostGeneration,
        origin: requestHost,
        comicId: comicId,
      ),
    );
    final decision = resolveComicTranslationDecision(
      comic: widget.comicSimple,
      comicInfo: detail.info.comicInfo,
    );
    if (decision.status != ComicTranslationStatus.unknown) {
      _cachedTranslationStatus = decision.status;
    }
    if (_loadedChapters.isEmpty) {
      unawaited(
        syncStandaloneComicTranslationCache(
          comic: widget.comicSimple,
          decision: decision,
          expectedEpoch: cacheEpoch,
        ).catchError((_) {}),
      );
    } else {
      unawaited(_refreshSeriesProgress(_loadedChapters));
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _maybeScheduleFavoriteProbe();
      }
    });
    return detail;
  }

  Future<void> _recordDiscoverDetailMetadata({
    required site.ComicDetailResult detail,
    required int generation,
    required int hostGeneration,
    required String origin,
    required int comicId,
  }) async {
    try {
      if (!discoverFilterMetadata.needsMetadata) return;
      await discover_access.loadDiscoverEnabled();
      final enabled = discover_access.discoverEnabled.value;
      if (!enabled ||
          !_isCurrentDetailScope(
            detailGeneration: generation,
            hostGeneration: hostGeneration,
            expectedHost: origin,
          ) ||
          comicId != widget.comicSimple.id) {
        return;
      }
      final info = detail.info;
      discoverFilterMetadata.recordFetchedDetail(
        enabled: enabled,
        origin: normalizeDiscoverOrigin(origin),
        comicId: comicId,
        metadata: DiscoverDetailMetadata(
          tags: info.comicInfo.tags,
          uploaderName: info.uploader.name,
          uploaderUid: info.uploader.uid ?? '',
        ),
      );
    } catch (_) {
      // Optional local Discover indexing must never affect detail loading.
    }
  }

  Future<void> _loadCachedTranslationStatus() async {
    final comicId = widget.comicSimple.id;
    try {
      final cached = await loadCachedComicTranslationStatus(comicId);
      if (mounted &&
          comicId == widget.comicSimple.id &&
          cached != null &&
          _cachedTranslationStatus == null) {
        _cachedTranslationStatus = cached;
      }
    } catch (_) {
      // Best-effort local lookup; unknown defaults to visible.
    }
  }

  Future<void> _refreshStandalonePosition() async {
    final seq = ++_progressLoadSeq;
    try {
      final nextPosition = await methods.loadViewLog(widget.comicSimple.id);
      if (!mounted || seq != _progressLoadSeq) return;
      if (_positionNotifier.value != nextPosition) {
        _positionNotifier.value = nextPosition;
      }
    } catch (_) {
      // Best-effort local read; preserve existing value on error.
    }
  }

  Future<void> _refreshSeriesProgress(List<ComicSimple> chapters) async {
    final seq = ++_progressLoadSeq;
    final detailGeneration = _detailGeneration;
    final hostGeneration = _hostGeneration;
    try {
      final logs = await loadChapterViewLogs(
        chapters.map((c) => c.id).toList(growable: false),
      );
      if (seq != _progressLoadSeq ||
          !_isCurrentDetailScope(
            detailGeneration: detailGeneration,
            hostGeneration: hostGeneration,
          )) {
        return;
      }
      final latest = selectLatestReadChapter(chapters, logs);
      _seriesProgressNotifier.value = _SeriesProgress(
        logs: logs,
        latest: latest,
      );
    } catch (_) {
      // Best-effort local batch read; preserve existing state on error.
    }
  }

  Future<void> _refreshDownloadStatus(
    Future<site.ComicDetailResult> detailFuture,
  ) async {
    final seq = ++_downloadStatusSeq;
    final detailGeneration = _detailGeneration;
    final hostGeneration = _hostGeneration;
    final status = await _loadDownloadStatusFor(detailFuture);
    if (seq != _downloadStatusSeq ||
        !_isCurrentDetailScope(
          detailGeneration: detailGeneration,
          hostGeneration: hostGeneration,
        )) {
      return;
    }
    _downloadStatusNotifier.value = status;
  }

  Future<_ComicDownloadStatus?> _loadDownloadStatusFor(
    Future<site.ComicDetailResult> detailFuture,
  ) async {
    final site.ComicDetailResult detail;
    try {
      detail = await detailFuture;
    } catch (_) {
      return null;
    }
    try {
      final chapters = detail.chapters.comics;
      if (chapters.isEmpty) {
        final comicId = widget.comicSimple.id;
        final has = await methods.hasDownload(comicId);
        if (!has) {
          return const _ComicDownloadStatus(
            completedCount: 0,
            pendingCount: 0,
            failedCount: 0,
            totalCount: 1,
            coveredIds: <int>{},
          );
        }
        final ComicDownloadInfoDto info;
        try {
          info = await methods.downloadInfo(comicId);
        } on StateError {
          return const _ComicDownloadStatus(
            completedCount: 0,
            pendingCount: 0,
            failedCount: 0,
            totalCount: 1,
            coveredIds: <int>{},
          );
        }
        if (info.deleting) {
          return const _ComicDownloadStatus(
            completedCount: 0,
            pendingCount: 0,
            failedCount: 0,
            totalCount: 1,
            coveredIds: <int>{},
          );
        }
        if (info.status == downloadStatusSuccess) {
          return _ComicDownloadStatus(
            completedCount: 1,
            pendingCount: 0,
            failedCount: 0,
            totalCount: 1,
            coveredIds: <int>{comicId},
          );
        }
        if (info.status == downloadStatusPending) {
          return _ComicDownloadStatus(
            completedCount: 0,
            pendingCount: 1,
            failedCount: 0,
            totalCount: 1,
            coveredIds: <int>{comicId},
          );
        }
        return _ComicDownloadStatus(
          completedCount: 0,
          pendingCount: 0,
          failedCount: info.status == downloadStatusFailed ? 1 : 0,
          totalCount: 1,
          coveredIds: const <int>{},
        );
      }
      final res = await methods.downloads();
      final rowById = <int, ComicDownloadDto>{
        for (final d in res.downloads)
          if (!d.deleting) d.id: d,
      };
      final completedIds = <int>{};
      final pendingIds = <int>{};
      final failedIds = <int>{};
      for (final chapter in chapters) {
        final row = rowById[chapter.id];
        if (row == null) continue;
        if (row.status == downloadStatusSuccess) {
          completedIds.add(chapter.id);
        } else if (row.status == downloadStatusPending) {
          pendingIds.add(chapter.id);
        } else if (row.status == downloadStatusFailed) {
          failedIds.add(chapter.id);
        }
      }
      return _ComicDownloadStatus(
        completedCount: completedIds.length,
        pendingCount: pendingIds.length,
        failedCount: failedIds.length,
        totalCount: chapters.length,
        coveredIds: <int>{...completedIds, ...pendingIds},
      );
    } catch (_) {
      return null;
    }
  }

  String _buildDownloadConfirmTip({
    required List<ComicSimple> chapters,
    required _ComicDownloadStatus status,
    required int targetCount,
  }) {
    if (chapters.isEmpty) {
      if (status.failedCount > 0) {
        return '上次下载失败，重试下载这个漫画吗？';
      }
      return '下载这个漫画吗？';
    }
    if (status.completedCount == 0 &&
        status.pendingCount == 0 &&
        status.failedCount == 0) {
      return '这是合集，下载全部 $targetCount 话吗？';
    }
    if (status.pendingCount == 0 &&
        status.failedCount == 0 &&
        status.completedCount > 0) {
      return '已下载 ${status.completedCount}/${chapters.length} 话，下载剩余 $targetCount 话吗？';
    }
    final remainingCount = targetCount > status.failedCount
        ? targetCount - status.failedCount
        : 0;
    final parts = <String>[
      if (status.completedCount > 0) '已下载 ${status.completedCount} 话',
      if (status.pendingCount > 0) '排队中 ${status.pendingCount} 话',
      if (status.failedCount > 0) '失败 ${status.failedCount} 话',
    ];
    final String action;
    if (remainingCount > 0 && status.failedCount > 0) {
      action = '下载剩余 $remainingCount 话并重试失败的 ${status.failedCount} 话吗？';
    } else if (status.failedCount > 0) {
      action = '重试失败的 ${status.failedCount} 话吗？';
    } else {
      action = '下载剩余 $remainingCount 话吗？';
    }
    return '共 ${chapters.length} 话（${parts.join('，')}），$action';
  }

  void _onDetailHostChanged(Object? _) {
    if (!mounted) return;
    final currentHost = host_config.host;
    if (currentHost == _detailHost &&
        (_detailLoaded || _detailHostGeneration == _hostGeneration)) {
      return;
    }
    _hostGeneration++;
    _favoriteGeneration++;
    _resetFavoriteTransientState();
    if (_subscribedRoute?.isCurrent == false) {
      // Off-route (e.g. Settings or dialog): defer reload until didPopNext()
      // and avoid rebuilding DetailPreview on intermediate A->B->A switches.
      return;
    }
    _reloadDetail();
  }

  void _onFavoriteSessionChanged(Object? _) {
    _favoriteGeneration++;
    _resetFavoriteTransientState();
    _rebuildSafely();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _maybeScheduleFavoriteProbe();
      }
    });
  }

  void _retireNotifiers(List<ChangeNotifier> notifiers) {
    _retiredNotifiers.addAll(notifiers);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final notifier in notifiers) {
        if (_retiredNotifiers.remove(notifier)) {
          notifier.dispose();
        }
      }
    });
  }

  void _markCoverSettled(int generation) {
    if (!mounted || generation != _detailGeneration) return;
    _detailCoverDone = true;
    final next = _isDetailHostCurrent;
    if (_coverSettled.value == next) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || generation != _detailGeneration) return;
        _coverSettled.value = _isDetailHostCurrent;
      });
      return;
    }
    _coverSettled.value = next;
  }

  @override
  void initState() {
    super.initState();
    host_config.hostEvent.subscribe(_onDetailHostChanged);
    loginEvent.subscribe(_onFavoriteSessionChanged);
    fm.favorites.addListener(_onFavoriteMembershipChanged);
    _cachedTranslationStatus =
        peekCachedComicTranslationStatus(widget.comicSimple.id);
    _detailFuture = _startDetailLoad();
    unawaited(_refreshStandalonePosition());
    unawaited(_refreshDownloadStatus(_detailFuture));
    unawaited(_loadCachedTranslationStatus());
  }

  @override
  void didUpdateWidget(covariant ComicInfoScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.comicSimple.id != widget.comicSimple.id) {
      _chaptersExpanded = false;
      _progressLoadSeq++;
      _downloadStatusSeq++;
      _favoriteGeneration++;
      _resetFavoriteTransientState();
      _loadedChapters = const <ComicSimple>[];
      _cachedTranslationStatus =
          peekCachedComicTranslationStatus(widget.comicSimple.id);
      final oldPosition = _positionNotifier;
      final oldSeriesProgress = _seriesProgressNotifier;
      final oldDownloadStatus = _downloadStatusNotifier;
      final oldCoverSettled = _coverSettled;
      _positionNotifier = ValueNotifier<int>(0);
      _seriesProgressNotifier = ValueNotifier<_SeriesProgress>(
        _SeriesProgress.empty,
      );
      _downloadStatusNotifier = ValueNotifier<_ComicDownloadStatus?>(null);
      _coverSettled = ValueNotifier<bool>(
        widget.comicSimple.cover.trim().isEmpty,
      );
      _retireNotifiers(<ChangeNotifier>[
        oldPosition,
        oldSeriesProgress,
        oldDownloadStatus,
        oldCoverSettled,
      ]);
      _detailFuture = _startDetailLoad();
      unawaited(_refreshStandalonePosition());
      unawaited(_refreshDownloadStatus(_detailFuture));
      unawaited(_loadCachedTranslationStatus());
    }
  }

  @override
  void dispose() {
    _progressLoadSeq++;
    _downloadStatusSeq++;
    _favoriteGeneration++;
    if (_subscribedRoute != null) {
      routeObserver.unsubscribe(this);
      _subscribedRoute = null;
    }
    host_config.hostEvent.unsubscribe(_onDetailHostChanged);
    loginEvent.unsubscribe(_onFavoriteSessionChanged);
    fm.favorites.removeListener(_onFavoriteMembershipChanged);
    for (final notifier in _retiredNotifiers) {
      notifier.dispose();
    }
    _retiredNotifiers.clear();
    _coverSettled.dispose();
    _positionNotifier.dispose();
    _seriesProgressNotifier.dispose();
    _downloadStatusNotifier.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ScaffoldMessenger(
      key: _detailMessenger,
      child: _buildScaffold(context),
    );
  }

  Widget _buildScaffold(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: CcText(widget.comicSimple.title),
        actions: [
          FutureBuilder<site.ComicDetailResult>(
            future: _detailFuture,
            builder: (BuildContext context,
                AsyncSnapshot<site.ComicDetailResult> snapshot1) {
              if (snapshot1.hasError ||
                  snapshot1.connectionState != ConnectionState.done) {
                return Container();
              }
              final detail = snapshot1.requireData;
              return ValueListenableBuilder<_ComicDownloadStatus?>(
                valueListenable: _downloadStatusNotifier,
                builder: (BuildContext context, _ComicDownloadStatus? status,
                    Widget? _) {
                  if (status == null) {
                    return Container();
                  }
                  if (status.isAllCovered) {
                    final doneLabel = status.isAllCompleted ? '已下载' : '已加入下载队列';
                    return IconButton(
                      key: const Key('DOWNLOAD_DONE_BUTTON'),
                      tooltip: doneLabel,
                      onPressed: () {
                        if (!_ensureCurrentDetailOrigin()) return;
                        defaultToast(context, doneLabel);
                      },
                      icon: const Icon(Icons.download_done),
                    );
                  } else {
                    return IconButton(
                      key: const Key('DOWNLOAD_BUTTON'),
                      tooltip: status.failedCount > 0 ? '重试下载' : '下载',
                      onPressed: () async {
                        if (!_ensureCurrentDetailOrigin()) return;
                        final hostGeneration = _hostGeneration;
                        final detailGeneration = _detailGeneration;
                        final detailOrigin = _detailHost;
                        final chapters = detail.chapters.comics;
                        final List<ComicSimple> targets;
                        if (chapters.isNotEmpty) {
                          targets = chapters
                              .where((c) => !status.coveredIds.contains(c.id))
                              .map(_chapterComic)
                              .toList();
                        } else {
                          targets = <ComicSimple>[widget.comicSimple];
                        }
                        if (targets.isEmpty || !context.mounted) return;
                        final tip = _buildDownloadConfirmTip(
                          chapters: chapters,
                          status: status,
                          targetCount: targets.length,
                        );
                        var confirm = await confirmDialog(context, "下载", tip);
                        if (!mounted || !context.mounted) return;
                        if (confirm) {
                          if (!_isCurrentDetailScope(
                            detailGeneration: detailGeneration,
                            hostGeneration: hostGeneration,
                            expectedHost: detailOrigin,
                          )) {
                            _showDetailFeedback('分流已切换，已取消本次下载');
                            return;
                          }
                          await methods.pushToDownloads(targets);
                          if (!mounted || !context.mounted) return;
                          if (detailGeneration == _detailGeneration &&
                              _detailHost == host_config.host) {
                            unawaited(_refreshDownloadStatus(_detailFuture));
                          }
                          defaultToast(context, "已加入下载队列");
                        }
                      },
                      icon: const Icon(Icons.download),
                    );
                  }
                },
              );
            },
          ),
        ],
      ),
      body: _body(),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 22),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              _favouriteButton(),
              const SizedBox(width: 12),
              _directoryButton(),
              Expanded(
                child: Align(
                  alignment: Alignment.bottomRight,
                  heightFactor: 1,
                  child: _readingActions(),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStaleSourceBanner(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Container(
      key: comicInfoStaleSourceBannerKey,
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: colorScheme.secondaryContainer,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Icon(
            Icons.info_outline,
            size: 18,
            color: colorScheme.onSecondaryContainer,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '当前已切换分流，以下内容来自原分流',
              style: TextStyle(
                fontSize: 13,
                color: colorScheme.onSecondaryContainer,
              ),
            ),
          ),
          TextButton(
            onPressed: _reloadDetail,
            child: const Text('重新加载'),
          ),
        ],
      ),
    );
  }

  Widget _buildHeaderTitle() {
    return CcBuilder(
      (_) => ComicDetailSelectableTitle(
        ccConvert(widget.comicSimple.title),
      ),
    );
  }

  Widget _buildCover({
    required double imageWidth,
    required double imageHeight,
    required int generation,
    required site.ComicDetailResult? detail,
  }) {
    final canOpen = detail != null;
    return Semantics(
      button: canOpen ? true : null,
      label: canOpen ? '从第一页开始阅读' : null,
      child: ComicDetailCoverTarget(
        child: Material(
          borderRadius: BorderRadius.circular(4),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: comicInfoCoverTapKey,
            onTap: canOpen ? () => _openCover(detail) : null,
            child: ComicImage(
              key: ValueKey<int>(generation),
              url: widget.comicSimple.cover,
              width: imageWidth,
              height: imageHeight,
              onTrueSize: (_) => _markCoverSettled(generation),
              onNetworkError: () => _markCoverSettled(generation),
            ),
          ),
        ),
      ),
    );
  }

  Widget? _buildUploader({
    required BuildContext context,
    required ComicInfoResult item,
    required String uploaderName,
    required String detailOrigin,
    required bool hasUploaderRoute,
    required Color subColor,
  }) {
    if (uploaderName.isEmpty) {
      return null;
    }
    return GestureDetector(
      key: hasUploaderRoute
          ? comicInfoUploaderLinkKey
          : comicInfoUploaderPlainKey,
      onTap: item.uploader.hasValidListRoute
          ? () {
              if (!_ensureCurrentDetailOrigin() ||
                  host_config.host != detailOrigin) {
                return;
              }
              Navigator.of(context).push(MaterialPageRoute<void>(
                builder: (_) => BrowserScreen(
                  uploader: item.uploader,
                  uploaderOrigin: detailOrigin,
                ),
              ));
            }
          : null,
      onLongPress: () {
        confirmCopy(context, uploaderName);
      },
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.person_outline,
            size: 14,
            color: subColor,
          ),
          const SizedBox(width: 4),
          Flexible(
            child: CcText(
              '上传者：$uploaderName',
              textAlign: TextAlign.start,
              style: TextStyle(
                fontSize: 12,
                color: hasUploaderRoute
                    ? Theme.of(context).colorScheme.primary
                    : subColor,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLoadingBody(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final imageWidth = detailCoverWidth(size);
    final imageHeight = imageWidth * coverHeight / coverWidth;
    final generation = _detailGeneration;
    final detailOriginIsCurrent = _isDetailHostCurrent;
    final colorScheme = Theme.of(context).colorScheme;
    return CustomScrollView(
      slivers: [
        if (!detailOriginIsCurrent)
          SliverToBoxAdapter(
            key: const ValueKey<String>('detail-stale-banner'),
            child: _buildStaleSourceBanner(context),
          ),
        SliverToBoxAdapter(
          key: const ValueKey<String>('detail-header'),
          child: ComicDetailOverview(
            coverWidth: imageWidth,
            cover: _buildCover(
              imageWidth: imageWidth,
              imageHeight: imageHeight,
              generation: generation,
              detail: null,
            ),
            title: _buildHeaderTitle(),
          ),
        ),
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
            child: Center(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: colorScheme.secondary,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    '加载中',
                    style: TextStyle(
                      fontSize: 13,
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _body() {
    return ContentBuilder<site.ComicDetailResult>(
      future: _detailFuture,
      onRefresh: () async {
        _reloadDetail();
      },
      loadingBuilder: _buildLoadingBody,
      successBuilder: (BuildContext context,
          AsyncSnapshot<site.ComicDetailResult> snapshot) {
        final detail = snapshot.requireData;
        final item = detail.info;
        final uploaderName = item.uploader.name.trim();
        final labels = site.filterVisibleComicLabels(item.comicInfo.labels);
        final tags = item.comicInfo.tags; // The parser already removes edit controls.
        final preview = detail.preview;
        final generation = _detailGeneration;
        final detailHostGeneration = _detailHostGeneration;
        final hostGeneration = _hostGeneration;
        final detailOrigin = _detailHost;
        final detailOriginIsCurrent = _isDetailHostCurrent;
        if (detailOriginIsCurrent && _subscribedRoute?.isCurrent != false) {
          _renderedHostGeneration = hostGeneration;
        }
        final hasUploaderRoute =
            item.uploader.hasValidListRoute && detailOriginIsCurrent;
        final description = item.comicInfo.description.trim();
        final size = MediaQuery.sizeOf(context);
        final imageWidth = detailCoverWidth(size);
        final imageHeight = imageWidth * coverHeight / coverWidth;
        final subColor = Color.alphaBlend(
          Colors.grey.shade500.withAlpha(80),
          (Theme.of(context).textTheme.bodyLarge?.color ?? Colors.black),
        );
        final chapters = detail.chapters.comics;
        final firstValidChapterIndex =
            chapters.indexWhere((chapter) => chapter.id > 0);
        final hasStandalonePreview = preview != null && chapters.isEmpty;
        final hasSeriesPreview = firstValidChapterIndex >= 0;
        final hasPreview = hasStandalonePreview || hasSeriesPreview;
        return CustomScrollView(
          slivers: [
            if (!detailOriginIsCurrent)
              SliverToBoxAdapter(
                key: const ValueKey<String>('detail-stale-banner'),
                child: _buildStaleSourceBanner(context),
              ),
            SliverToBoxAdapter(
              key: const ValueKey<String>('detail-header'),
              child: ComicDetailOverview(
                coverWidth: imageWidth,
                cover: _buildCover(
                  imageWidth: imageWidth,
                  imageHeight: imageHeight,
                  generation: generation,
                  detail: detail,
                ),
                title: _buildHeaderTitle(),
                labels: labels,
                chapterCount: chapters.length,
                uploader: _buildUploader(
                  context: context,
                  item: item,
                  uploaderName: uploaderName,
                  detailOrigin: detailOrigin,
                  hasUploaderRoute: hasUploaderRoute,
                  subColor: subColor,
                ),
              ),
            ),
            SliverToBoxAdapter(
              key: ValueKey<String>('secondary-actions-$generation'),
              child: _ComicInfoSecondaryActions(
                comic: widget.comicSimple,
                tags: tags,
                laterController: widget._laterControllerForTest,
              ),
            ),
            if (tags.isNotEmpty)
              ComicDetailTagSliver(
                key: ValueKey<String>('tags-$generation'),
                tags: tags,
                tagBuilder: _buildTag,
                reservePreview: hasPreview,
              ),
            if (hasStandalonePreview)
              SliverToBoxAdapter(
                child: DetailPreview(
                  key: ValueKey<String>('preview-$generation'),
                  preview: preview,
                  coverSettled: _coverSettled,
                  enabled: detailOriginIsCurrent,
                  onOpenPage: (page) =>
                      unawaited(_openPreview(page, item.comicInfo)),
                  loadOriginalPages: _loadPreviewPages,
                  onOpenOriginalPage: (pages, index) =>
                      _openStandaloneOriginalPreview(
                    comicInfo: item.comicInfo,
                    generation: generation,
                    hostGeneration: hostGeneration,
                    expectedHost: detailOrigin,
                    pages: pages,
                    pageIndex: index,
                  ),
                ),
              )
            else if (hasSeriesPreview)
              SliverToBoxAdapter(
                child: SeriesDetailPreview(
                  key: ValueKey<String>(
                    'series-preview-$detailHostGeneration-$generation-${chapters[firstValidChapterIndex].id}',
                  ),
                  chapterId: chapters[firstValidChapterIndex].id,
                  coverSettled: _coverSettled,
                  enabled: detailOriginIsCurrent,
                  onOpen: (pages, index) => _openSeriesPreview(
                    detail: detail,
                    generation: generation,
                    hostGeneration: hostGeneration,
                    expectedHost: detailOrigin,
                    chapterIndex: firstValidChapterIndex,
                    pages: pages,
                    pageIndex: index,
                  ),
                ),
              ),
            if (description.isNotEmpty)
              SliverToBoxAdapter(
                child: Container(
                  margin: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.grey.withAlpha(20),
                    borderRadius: const BorderRadius.all(Radius.circular(6.0)),
                  ),
                  child: GestureDetector(
                    onLongPress: () {
                      confirmCopy(context, description);
                    },
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '简介',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: subColor,
                          ),
                        ),
                        const SizedBox(height: 4),
                        CcText(
                          description,
                          style: const TextStyle(
                            fontSize: 13,
                            height: 1.4,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            if (chapters.isNotEmpty) ...[
              SliverToBoxAdapter(
                child: KeyedSubtree(
                  key: _chapterHeaderKey,
                  child: _buildChapterHeader(chapters.length),
                ),
              ),
              if (_chaptersExpanded)
                SliverList.builder(
                  itemCount: chapters.length,
                  addAutomaticKeepAlives: false,
                  itemBuilder: (BuildContext context, int index) {
                    return _buildChapterTile(
                      chapters: chapters,
                      index: index,
                      seriesInfo: detail.info.comicInfo,
                    );
                  },
                ),
            ],
          ],
        );
      },
    );
  }

  Widget _directoryButton() {
    return FutureBuilder<site.ComicDetailResult>(
      future: _detailFuture,
      builder: (BuildContext context,
          AsyncSnapshot<site.ComicDetailResult> snapshot) {
        if (snapshot.connectionState != ConnectionState.done ||
            snapshot.hasError ||
            snapshot.requireData.chapters.comics.length < 2) {
          return const SizedBox.shrink();
        }
        return Padding(
          padding: const EdgeInsets.only(top: 8, right: 4),
          child: FloatingActionButton.small(
            key: comicInfoDirectoryButtonKey,
            heroTag: 'comic_info_directory',
            tooltip: '目录',
            child: const Icon(Icons.format_list_bulleted),
            onPressed: () {
              if (!mounted) return;
              final reduceMotion = appShouldReduceMotion(context);
              if (!_chaptersExpanded) {
                setState(() => _chaptersExpanded = true);
              }
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (!mounted) return;
                final chapterHeaderContext = _chapterHeaderKey.currentContext;
                final duration = reduceMotion
                    ? Duration.zero
                    : const Duration(milliseconds: 220);
                if (chapterHeaderContext == null) return;
                unawaited(
                  Scrollable.ensureVisible(
                    chapterHeaderContext,
                    alignment: 0.15,
                    duration: duration,
                    curve: Curves.easeOutCubic,
                  ),
                );
              });
            },
          ),
        );
      },
    );
  }

  Widget _readingActions() {
    return FutureBuilder<site.ComicDetailResult>(
      future: _detailFuture,
      builder: (BuildContext context,
          AsyncSnapshot<site.ComicDetailResult> detailSnap) {
        if (detailSnap.hasError) {
          return const SizedBox.shrink();
        }
        final isReady = detailSnap.connectionState == ConnectionState.done;
        final detail = isReady ? detailSnap.requireData : null;
        final chapters = detail?.chapters.comics ?? const <ComicSimple>[];
        final detailInfo = detail?.info.comicInfo;

        if (isReady && chapters.isNotEmpty) {
          return ValueListenableBuilder<_SeriesProgress>(
            valueListenable: _seriesProgressNotifier,
            builder: (BuildContext context, _SeriesProgress progress, _) {
              final hasResume = progress.hasResumeProgress;
              final latest = progress.latest;
              final primaryLabel = hasResume && latest != null
                  ? (latest.lastPage > 0
                      ? '继续第 ${latest.index + 1} 章 · 第 ${latest.lastPage + 1} 页'
                      : '继续第 ${latest.index + 1} 章')
                  : '开始阅读';
              return DetailReadingActionGroup(
                hasProgress: hasResume,
                primaryLabel: primaryLabel,
                heroTag: hasResume
                    ? 'comic_info_continue_read'
                    : 'comic_info_read',
                reservedLeftWidth: chapters.length >= 2 ? 120 : 76,
                onPrimaryPressed: () {
                  final series = chapters.map(_chapterComic).toList();
                  final targetIndex = hasResume && latest != null
                      ? latest.index.clamp(0, series.length - 1)
                      : 0;
                  final targetRank =
                      hasResume && latest != null ? latest.lastPage : 0;
                  _openReader(
                    series[targetIndex],
                    initRank: targetRank,
                    chapters: series,
                    chapterIndex: targetIndex,
                    series: widget.comicSimple,
                    seriesInfo: detailInfo,
                  );
                },
                onRestartPressed: hasResume
                    ? () {
                        final series = chapters.map(_chapterComic).toList();
                        _openReader(
                          series.first,
                          initRank: 0,
                          chapters: series,
                          chapterIndex: 0,
                          series: widget.comicSimple,
                          seriesInfo: detailInfo,
                        );
                      }
                    : null,
              );
            },
          );
        }

        return ValueListenableBuilder<int>(
          valueListenable: _positionNotifier,
          builder: (BuildContext context, int position, _) {
            if (!isReady && position <= 0) {
              return const SizedBox.shrink();
            }
            final hasProgress = position > 0;
            return DetailReadingActionGroup(
              hasProgress: hasProgress,
              primaryLabel:
                  hasProgress ? '继续第 ${position + 1} 页' : '开始阅读',
              heroTag: hasProgress
                  ? 'comic_info_continue_read'
                  : 'comic_info_read',
              reservedLeftWidth: 76,
              onPrimaryPressed: () {
                _openReader(
                  widget.comicSimple,
                  initRank: hasProgress ? position : 0,
                  comicInfo: detailInfo,
                  cachedTranslationStatus:
                      detailInfo == null ? _cachedTranslationStatus : null,
                );
              },
              onRestartPressed: hasProgress && isReady
                  ? () {
                      _openReader(
                        widget.comicSimple,
                        initRank: 0,
                        comicInfo: detailInfo,
                      );
                    }
                  : null,
            );
          },
        );
      },
    );
  }

  void _rebuildSafely() {
    if (!mounted) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          setState(() {});
        }
      });
      return;
    }
    setState(() {});
  }

  void _resetFavoriteTransientState() {
    _probingFavoriteDetail = null;
    _favoriteProbeSeq++;
    _unverifiedFavorite = null;
    _confirmedDirectToken = null;
  }

  account.AccountSessionToken? _activeMembershipToken() {
    if (!_isDetailHostCurrent) {
      return null;
    }
    final String normalizedOrigin;
    try {
      normalizedOrigin = account.normalizeHttpsOrigin(_detailHost);
    } catch (_) {
      return null;
    }
    if (loginState == LoginState.success) {
      final token = loginSessionToken;
      if (token != null &&
          token.origin == normalizedOrigin &&
          account.isCurrentSession(token)) {
        return token;
      }
      return null;
    }
    final direct = _confirmedDirectToken;
    if (loginState != LoginState.success &&
        direct != null &&
        direct.origin == normalizedOrigin &&
        account.isCurrentSession(direct)) {
      return direct;
    }
    return null;
  }

  bool _isUnverifiedPending(account.AccountSessionToken? activeToken) {
    final pending = _unverifiedFavorite;
    if (pending == null || !_isDetailHostCurrent) {
      return false;
    }
    final (token, comicId, detailGen, baseMembership, baseRemovalStamp) =
        pending;
    if (comicId != widget.comicSimple.id ||
        detailGen != _detailGeneration ||
        !account.isCurrentSession(token) ||
        (activeToken != null && activeToken != token)) {
      return false;
    }
    final current = fm.favorites.contains(token, comicId);
    if (current == true) {
      return false;
    }
    // Only this comic's own resolution clears the marker; unrelated mutations
    // leave its membership unchanged.
    if (current == false) {
      if (baseMembership == true) {
        return false;
      }
      // Known false before submission stays pending unless a newer explicit
      // same-comic removal is recorded; fresh read-only negatives do not
      // advance the removal stamp.
      if (fm.favorites.explicitRemovalStamp(token, comicId) >
          baseRemovalStamp) {
        return false;
      }
    }
    return true;
  }

  bool _clearStaleFavoriteTransientState() {
    var changed = false;
    final token = _activeMembershipToken();
    if (_unverifiedFavorite != null && !_isUnverifiedPending(token)) {
      _unverifiedFavorite = null;
      changed = true;
    }
    if (_confirmedDirectToken != null &&
        !account.isCurrentSession(_confirmedDirectToken!)) {
      _confirmedDirectToken = null;
      changed = true;
    }
    return changed;
  }

  void _onFavoriteMembershipChanged() {
    if (!mounted) return;
    _clearStaleFavoriteTransientState();
    _rebuildSafely();
  }

  void _maybeScheduleFavoriteProbe() {
    final comicId = widget.comicSimple.id;
    if (!mounted ||
        comicId <= 0 ||
        !_detailLoaded ||
        !_isDetailHostCurrent ||
        _subscribedRoute?.isCurrent == false ||
        _favouriting ||
        loginState != LoginState.success) {
      return;
    }
    final token = _activeMembershipToken();
    if (token == null) {
      return;
    }
    final cached = fm.favorites.contains(token, comicId);
    if (cached == true) {
      return;
    }
    final key = (token, comicId, _detailGeneration);
    if (_probingFavoriteDetail == key) {
      return;
    }
    _probingFavoriteDetail = key;
    final probeSeq = ++_favoriteProbeSeq;
    final detailGeneration = _detailGeneration;
    final hostGeneration = _hostGeneration;
    final origin = _detailHost;
    final removalStampBefore = fm.favorites.explicitRemovalStamp(
      token,
      comicId,
    );
    unawaited(() async {
      try {
        if (cached == false) {
          // 已缓存的 false 可能过期：每次显式触发（进入详情/返回路由/切换
          // 会话）仅用已验证的单作品状态路由复核一次，不抓取整库页面。
          final status = await account.favoriteStatus(
            host: origin,
            comicId: comicId,
            expectedSession: token,
          );
          if (status == true &&
              _favoriteProbeSeq == probeSeq &&
              _isCurrentDetailScope(
                detailGeneration: detailGeneration,
                hostGeneration: hostGeneration,
                expectedHost: origin,
              ) &&
              widget.comicSimple.id == comicId &&
              _activeMembershipToken() == token &&
              fm.favorites.explicitRemovalStamp(token, comicId) ==
                  removalStampBefore) {
            fm.favorites.recordPage(token, <int>[comicId]);
          }
        } else {
          await fm.favorites.probe(token, comicId);
        }
      } catch (_) {
        // Failed/unknown probes stay uncached so a later explicit route return
        // may recheck; never retried automatically.
      } finally {
        if (_favoriteProbeSeq == probeSeq) {
          _probingFavoriteDetail = null;
        }
      }
    }());
  }

  _DetailFavoriteVisualState _resolveFavoriteVisualState() {
    final token = _activeMembershipToken();
    if (token != null &&
        fm.favorites.contains(token, widget.comicSimple.id) == true) {
      return _DetailFavoriteVisualState.confirmed;
    }
    if (_isUnverifiedPending(token)) {
      return _DetailFavoriteVisualState.unverifiedPending;
    }
    return _DetailFavoriteVisualState.unfilled;
  }

  bool _isNoLoginError(Object error) {
    if (error is account.AccountSessionChangedException) {
      return false;
    }
    if (error is account.AccountException) {
      return error.kind == account.AccountErrorKind.noLogin;
    }
    return '$error'.contains('NO_LOGIN');
  }

  account.AccountSessionToken? _captureFavoriteSessionToken(
    String origin, {
    required account.AccountSessionToken? observedLoginToken,
  }) {
    final String normalizedOrigin;
    try {
      normalizedOrigin = account.normalizeHttpsOrigin(origin);
    } catch (_) {
      return null;
    }
    if (observedLoginToken != null &&
        observedLoginToken.origin == normalizedOrigin) {
      return observedLoginToken;
    }
    try {
      return account.currentSessionToken(host: normalizedOrigin);
    } catch (_) {
      return null;
    }
  }

  Future<void> _promptLoginForFavorite(bool Function() stillCurrent) async {
    if (!mounted || !stillCurrent()) return;
    final goLogin = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) {
        return AlertDialog(
          title: const Text('请先登录'),
          content: const Text('收藏功能需要先登录当前分流账号，是否前往登录？'),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('去登录'),
            ),
          ],
        );
      },
    );
    if (goLogin != true || !mounted || !stillCurrent()) {
      return;
    }
    final opener = widget._openLoginForTest ?? loginDialog;
    await opener(context);
  }

  Future<void> _promptEmptyFavoritePartitions(
    bool Function() stillCurrent,
  ) async {
    if (!mounted || !stillCurrent()) return;
    final goManage = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) {
        return AlertDialog(
          title: const Text('没有可用收藏夹'),
          content: const Text('当前账号还没有可用收藏夹，请先前往收藏页的「收藏夹管理」中手动创建后再收藏。'),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('知道了'),
            ),
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('前往收藏'),
            ),
          ],
        );
      },
    );
    if (goManage != true || !mounted || !stillCurrent()) {
      return;
    }
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (BuildContext context) {
        return const FavouriteScreen();
      }),
    );
  }

  void _showDetailFeedback(
    String message, {
    Key? key,
    SnackBarAction? action,
  }) {
    if (!mounted || _subscribedRoute?.isCurrent == false) return;
    _detailMessenger.currentState
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        key: key,
        content: Text(message),
        action: action,
        duration: const Duration(seconds: 2),
        persist: false,
      ));
  }

  void _notifyStaleDetailSource() {
    _showDetailFeedback(
      '当前详情来自原分流，请重新加载或切回原分流',
      action: SnackBarAction(
        label: '重新加载',
        onPressed: _reloadDetail,
      ),
    );
  }

  bool _ensureCurrentDetailOrigin() {
    if (_isDetailHostCurrent) return true;
    setState(() {});
    _notifyStaleDetailSource();
    return false;
  }

  void _showFavoriteFeedback(
    String message, {
    bool confirmed = false,
    SnackBarAction? action,
  }) {
    _showDetailFeedback(
      message,
      key: confirmed ? comicInfoFavoriteSuccessSnackBarKey : null,
      action: action,
    );
  }

  String _favoriteErrorMessage(
    Object error, {
    required bool loadingFolders,
  }) {
    if (error is TimeoutException) {
      return loadingFolders ? '网络异常，加载收藏夹失败' : '网络异常，收藏失败';
    }
    if (error is account.AccountException) {
      if (error.stage == account.AccountFailureStage.challengeOrBlocked) {
        return loadingFolders ? '站点返回验证拦截，加载收藏夹失败' : '站点返回验证拦截，收藏失败';
      }
      if (error.kind == account.AccountErrorKind.crossOriginBlocked) {
        return '检测到跨站跳转并已拦截，请检查分流后重试';
      }
      if (error.kind == account.AccountErrorKind.network) {
        return loadingFolders ? '网络异常，加载收藏夹失败' : '网络异常，收藏失败';
      }
    }
    return loadingFolders ? '加载收藏夹失败，请稍后重试' : '收藏失败';
  }

  bool _isAmbiguousReadbackError(Object error) {
    if (_isNoLoginError(error) || error is account.AccountStorageException) {
      return false;
    }
    if (error is TimeoutException) {
      return true;
    }
    if (error is account.AccountException) {
      return error.kind == account.AccountErrorKind.network &&
          error.stage != account.AccountFailureStage.challengeOrBlocked;
    }
    return false;
  }

  /// Bounded positive readback of [comicId] in one folder (at most
  /// [_favoriteReadbackMaxPages] pages). Used before re-checking an existing
  /// pair and after a manual submission. Absence of proof returns `false`.
  Future<bool> _readbackFavoriteInFolder({
    required String origin,
    required int partitionId,
    required int comicId,
    required account.AccountSessionToken sessionToken,
    required bool Function() stillCurrent,
  }) async {
    for (var page = 1; page <= _favoriteReadbackMaxPages; page++) {
      if (!stillCurrent()) return false;
      final result = await account.favoriteFolderReadback(
        host: origin,
        partitionId: partitionId,
        page: page,
        expectedSession: sessionToken,
      );
      if (!stillCurrent()) return false;
      if (result.currentPage == page &&
          result.comics.any((item) => item.id == comicId)) {
        return true;
      }
      if (result.currentPage != page || result.maxPage <= page) {
        break;
      }
    }
    return false;
  }

  Future<bool> _confirmDuplicateFavoriteWarning({String? detail}) async {
    if (!mounted) return false;
    final warning = detail == null
        ? '上次提交结果尚未确认，且未能在目标收藏夹中找到该漫画。继续提交可能重复收藏。'
        : '上次提交结果尚未确认，检查目标收藏夹失败，$detail。继续提交可能重复收藏。';
    final proceed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) {
        return AlertDialog(
          title: const Text('可能重复收藏'),
          content: Text(warning),
          actions: <Widget>[
            TextButton(
              key: const Key('FAVORITE_DUPLICATE_WARNING_CANCEL'),
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('取消'),
            ),
            TextButton(
              key: const Key('FAVORITE_DUPLICATE_WARNING_PROCEED'),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('仍要提交'),
            ),
          ],
        );
      },
    );
    return proceed == true;
  }

  Future<void> _handleFavouritePressed() async {
    if (_favouriting) return;
    if (!_ensureCurrentDetailOrigin()) return;
    final generation = _favoriteGeneration;
    final detailGeneration = _detailGeneration;
    final origin = _detailHost;
    final comicId = widget.comicSimple.id;
    final sessionVersion = loginSessionVersion;
    final observedLoginToken = loginSessionToken;
    final sessionToken = _captureFavoriteSessionToken(
      origin,
      observedLoginToken: observedLoginToken,
    );
    if (sessionToken == null || !account.isCurrentSession(sessionToken)) {
      return;
    }
    _favouriting = true;
    _favoriteBusyPhase = _FavoriteBusyPhase.loadingFolders;
    if (mounted) {
      // A local state change makes the press visible before the first await;
      // the fixed-size button prevents the detail layout from shifting.
      setState(() {});
    }
    var loadingFolders = true;
    var addLockStarted = false;
    int? lockedFolderId;
    bool stillCurrent() =>
        mounted &&
        _favoriteGeneration == generation &&
        _detailGeneration == detailGeneration &&
        _detailHost == origin &&
        host_config.host == origin &&
        widget.comicSimple.id == comicId &&
        _subscribedRoute?.isCurrent != false &&
        loginSessionVersion == sessionVersion &&
        loginSessionToken == observedLoginToken &&
        account.isCurrentSession(sessionToken);
    try {
      final result = await account.favoriteFoldersForSelection(
        host: origin,
        expectedSession: sessionToken,
      );
      if (!mounted || !stillCurrent()) return;
      final partitions = result.partitionList;
      if (partitions.isEmpty) {
        _favoriteBusyPhase = _FavoriteBusyPhase.waitingForUser;
        if (mounted) {
          setState(() {});
        }
        await _promptEmptyFavoritePartitions(stillCurrent);
        return;
      }
      final validFolders = partitions
          .where(isValidFavoriteFolder)
          .toList(growable: false);
      if (validFolders.isEmpty) {
        _showFavoriteFeedback('没有有效的目标收藏夹');
        return;
      }

      // Every add — including a single-folder account or an already-favorited
      // comic — requires explicit manual selection and confirmation.
      final alreadyFavorite =
          fm.favorites.contains(sessionToken, comicId) == true;
      _favoriteBusyPhase = _FavoriteBusyPhase.waitingForUser;
      if (mounted) {
        setState(() {});
      }
      final target = await showFavoriteFolderPicker(
        context,
        folders: validFolders,
        alreadyFavorite: alreadyFavorite,
      );
      if (target == null) return;
      if (!stillCurrent()) {
        if (mounted && host_config.host != origin) {
          _showDetailFeedback('分流已切换，已取消本次收藏');
        }
        return;
      }
      if (!isValidFavoriteFolder(target)) {
        _showFavoriteFeedback('无法确认目标收藏夹');
        return;
      }

      loadingFolders = false;
      _favoriteBusyPhase = _FavoriteBusyPhase.checkingFolder;
      if (mounted) {
        setState(() {});
      }
      final start = fm.favorites.beginAdd(sessionToken, comicId, target.id);
      if (start == fm.FavoriteAddStart.busy ||
          start == fm.FavoriteAddStart.stale) {
        return;
      }
      addLockStarted = true;
      lockedFolderId = target.id;

      // Same-folder repeats and globally known membership require a bounded
      // positive readback of the selected folder before any new write.
      if (start == fm.FavoriteAddStart.recheck || alreadyFavorite) {
        var alreadyInFolder = false;
        Object? readbackError;
        try {
          alreadyInFolder = await _readbackFavoriteInFolder(
            origin: origin,
            partitionId: target.id,
            comicId: comicId,
            sessionToken: sessionToken,
            stillCurrent: stillCurrent,
          );
        } on account.AccountSessionChangedException {
          return;
        } catch (error, stackTrace) {
          if (!stillCurrent()) return;
          if (start != fm.FavoriteAddStart.recheck ||
              !_isAmbiguousReadbackError(error)) {
            Error.throwWithStackTrace(error, stackTrace);
          }
          readbackError = error;
        }
        if (!stillCurrent()) return;
        if (alreadyInFolder) {
          _unverifiedFavorite = null;
          if (observedLoginToken == null) {
            _confirmedDirectToken = sessionToken;
          }
          fm.favorites.added(sessionToken, comicId);
          _showFavoriteFeedback('已在该收藏夹，无需重复添加');
          return;
        }
        if (start == fm.FavoriteAddStart.recheck) {
          _favoriteBusyPhase = _FavoriteBusyPhase.waitingForUser;
          if (mounted) {
            setState(() {});
          }
          final proceed = await _confirmDuplicateFavoriteWarning(
            detail: readbackError == null
                ? null
                : _favoriteErrorMessage(
                    readbackError,
                    loadingFolders: false,
                  ),
          );
          if (!stillCurrent()) {
            if (mounted && host_config.host != origin) {
              _showDetailFeedback('分流已切换，已取消本次收藏');
            }
            return;
          }
          if (!proceed) return;
        }
      }

      _favoriteBusyPhase = _FavoriteBusyPhase.submitting;
      if (mounted) {
        setState(() {});
      }
      if (!stillCurrent()) return;

      // Preserve the single Stable write. Only a bounded same-folder readback
      // may support positive feedback; the write is never automatically retried.
      await account.favoriteComic(
        host: origin,
        comicId: comicId,
        partitionId: target.id,
        expectedSession: sessionToken,
      );
      if (!stillCurrent()) return;
      var confirmed = false;
      try {
        confirmed = await _readbackFavoriteInFolder(
          origin: origin,
          partitionId: target.id,
          comicId: comicId,
          sessionToken: sessionToken,
          stillCurrent: stillCurrent,
        );
      } on account.AccountSessionChangedException {
        return;
      } catch (_) {
        // The submission returned successfully; absence of proof is not failure.
      }
      if (!stillCurrent()) return;
      if (confirmed) {
        _unverifiedFavorite = null;
        if (observedLoginToken == null) {
          _confirmedDirectToken = sessionToken;
        }
        fm.favorites.added(sessionToken, comicId);
        widget.recommendationAttribution?.confirmFavorite(workId: comicId);
        _showFavoriteFeedback('收藏成功', confirmed: true);
      } else {
        final knownMembership = fm.favorites.contains(sessionToken, comicId);
        if (knownMembership != true) {
          _unverifiedFavorite = (
            sessionToken,
            comicId,
            detailGeneration,
            knownMembership,
            fm.favorites.explicitRemovalStamp(sessionToken, comicId),
          );
        }
        _showFavoriteFeedback(
          '已提交，尚未确认是否加入该收藏夹',
          confirmed: false,
        );
      }
    } on account.AccountSessionChangedException {
      return;
    } catch (error) {
      if (!stillCurrent()) return;
      if (error is account.AccountStorageException) {
        _showFavoriteFeedback(error.message);
        return;
      }
      if (_isNoLoginError(error)) {
        _favoriteBusyPhase = _FavoriteBusyPhase.waitingForUser;
        if (mounted) {
          setState(() {});
        }
        await _promptLoginForFavorite(stillCurrent);
        return;
      }
      _showFavoriteFeedback(
        _favoriteErrorMessage(error, loadingFolders: loadingFolders),
        action: SnackBarAction(
          label: '重试',
          onPressed: () {
            if (mounted) {
              unawaited(_handleFavouritePressed());
            }
          },
        ),
      );
    } finally {
      if (addLockStarted) {
        fm.favorites.endAdd(sessionToken, comicId, lockedFolderId!);
      }
      _favouriting = false;
      _favoriteBusyPhase = _FavoriteBusyPhase.none;
      if (mounted) {
        setState(() {});
      }
    }
  }

  Widget _favouriteButton() {
    return FutureBuilder<site.ComicDetailResult>(
      future: _detailFuture,
      builder: (BuildContext context,
          AsyncSnapshot<site.ComicDetailResult> snapshot) {
        if (snapshot.connectionState == ConnectionState.done &&
            !snapshot.hasError) {
          final colorScheme = Theme.of(context).colorScheme;
          final visualState = _resolveFavoriteVisualState();
          final reduceMotion = appShouldReduceMotion(context);
          // Choosing a folder (or reviewing a passive warning) is not a
          // network phase: retain the idle membership icon and tooltip while
          // the button remains locked by [onPressed] below.
          final busy = _favouriting &&
              _favoriteBusyPhase != _FavoriteBusyPhase.waitingForUser;
          final String tooltip;
          final Color backgroundColor;
          final Color foregroundColor;
          final Widget iconChild;

          if (busy) {
            switch (_favoriteBusyPhase) {
              case _FavoriteBusyPhase.submitting:
                tooltip = '正在提交收藏';
              case _FavoriteBusyPhase.checkingFolder:
                tooltip = '正在确认收藏夹';
              case _FavoriteBusyPhase.loadingFolders:
              case _FavoriteBusyPhase.waitingForUser:
              case _FavoriteBusyPhase.none:
                tooltip = '正在加载收藏夹';
            }
            backgroundColor = colorScheme.secondaryContainer;
            foregroundColor = colorScheme.onSecondaryContainer;
            iconChild = reduceMotion
                ? Icon(
                    Icons.hourglass_top,
                    key: _favoriteBusyPhase == _FavoriteBusyPhase.submitting
                        ? comicInfoFavoriteSubmittingKey
                        : comicInfoFavoriteLoadingKey,
                  )
                : SizedBox(
                    key: _favoriteBusyPhase == _FavoriteBusyPhase.submitting
                        ? comicInfoFavoriteSubmittingKey
                        : comicInfoFavoriteLoadingKey,
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.2,
                      color: colorScheme.onSecondaryContainer,
                    ),
                  );
          } else {
            switch (visualState) {
              case _DetailFavoriteVisualState.confirmed:
                tooltip = '已收藏（点击选择收藏夹）';
                backgroundColor = colorScheme.primary;
                foregroundColor = colorScheme.onPrimary;
                iconChild = const Icon(
                  Icons.favorite,
                  key: comicInfoFavoriteConfirmedIconKey,
                );
              case _DetailFavoriteVisualState.unverifiedPending:
                tooltip = '收藏待确认（点击重新选择收藏夹）';
                backgroundColor = colorScheme.tertiaryContainer;
                foregroundColor = colorScheme.onTertiaryContainer;
                iconChild = const Stack(
                  key: comicInfoFavoriteUnverifiedIconKey,
                  alignment: Alignment.center,
                  clipBehavior: Clip.none,
                  children: [
                    Icon(Icons.favorite_border),
                    Positioned(
                      right: -5,
                      top: -5,
                      child: Icon(Icons.schedule, size: 12),
                    ),
                  ],
                );
              case _DetailFavoriteVisualState.unfilled:
                tooltip = '收藏';
                backgroundColor = colorScheme.surface;
                foregroundColor = colorScheme.onSurfaceVariant;
                iconChild = const Icon(
                  Icons.favorite_border,
                  key: comicInfoFavoriteUnfilledIconKey,
                );
            }
          }

          return FavoriteFeedbackButton(
            buttonKey: const Key('FAVOURITE_BUTTON'),
            tooltip: tooltip,
            backgroundColor: backgroundColor,
            foregroundColor: foregroundColor,
            icon: iconChild,
            busy: busy,
            confirmed: !busy &&
                visualState == _DetailFavoriteVisualState.confirmed,
            reduceMotion: reduceMotion,
            onPressed: _favouriting ? null : _handleFavouritePressed,
          );
        }
        return const SizedBox.shrink();
      },
    );
  }

  ComicSimple _chapterComic(ComicSimple chapter) {
    return ComicSimple(
      id: chapter.id,
      title: chapter.title,
      cover: chapter.cover.isNotEmpty ? chapter.cover : widget.comicSimple.cover,
      favouriteId: chapter.favouriteId,
    );
  }

  void _openCover(site.ComicDetailResult detail) {
    if (!mounted || !_ensureCurrentDetailOrigin()) return;
    final chapters = detail.chapters.comics.map(_chapterComic).toList();
    final info = detail.info.comicInfo;
    if (chapters.isEmpty) {
      _openReader(widget.comicSimple, comicInfo: info);
    } else {
      _openReader(chapters.first, chapters: chapters,
          series: widget.comicSimple, seriesInfo: info);
    }
  }

  void _openStandaloneOriginalPreview({
    required ComicInfo comicInfo,
    required int generation,
    required int hostGeneration,
    required String expectedHost,
    required ComicPagesResult pages,
    required int pageIndex,
  }) {
    if (!mounted || _subscribedRoute?.isCurrent == false) return;
    if (!_ensureCurrentDetailOrigin()) return;
    if (!_isCurrentDetailScope(
      detailGeneration: generation,
      hostGeneration: hostGeneration,
      expectedHost: expectedHost,
    )) {
      return;
    }
    if (pageIndex < 0) return;
    _openReader(
      widget.comicSimple,
      comicInfo: comicInfo,
      initRank: pageIndex,
      preloadedPages: pages,
    );
  }

  void _openSeriesPreview({
    required site.ComicDetailResult detail,
    required int generation,
    required int hostGeneration,
    required String expectedHost,
    required int chapterIndex,
    required ComicPagesResult pages,
    required int pageIndex,
  }) {
    if (!mounted || _subscribedRoute?.isCurrent == false) return;
    if (!_ensureCurrentDetailOrigin()) return;
    if (!_isCurrentDetailScope(
      detailGeneration: generation,
      hostGeneration: hostGeneration,
      expectedHost: expectedHost,
    )) {
      return;
    }
    if (pageIndex < 0) return;
    final all = detail.chapters.comics.map(_chapterComic).toList();
    if (chapterIndex < 0 || chapterIndex >= all.length) return;
    final firstChild = all[chapterIndex];
    if (firstChild.id <= 0) return;
    _openReader(
      firstChild,
      initRank: pageIndex,
      chapters: all,
      chapterIndex: chapterIndex,
      series: widget.comicSimple,
      seriesInfo: detail.info.comicInfo,
      preloadedPages: pages,
    );
  }

  Future<ComicPagesResult> _loadPreviewPages() async {
    if (!_isDetailHostCurrent || _subscribedRoute?.isCurrent == false) {
      throw StateError('Preview no longer belongs to the active detail route.');
    }
    final hostGeneration = _hostGeneration;
    final generation = _detailGeneration;
    final comicId = widget.comicSimple.id;
    final result = await methods.comicPages(comicId);
    if (!_isCurrentDetailScope(
          detailGeneration: generation,
          hostGeneration: hostGeneration,
        ) ||
        comicId != widget.comicSimple.id ||
        _subscribedRoute?.isCurrent == false) {
      throw StateError('Preview no longer belongs to the active detail route.');
    }
    return result;
  }

  Future<void> _openPreview(site.ComicPreviewThumbnail thumbnail, ComicInfo info) async {
    if (_openingPreview) return;
    if (!_ensureCurrentDetailOrigin()) return;
    _openingPreview = true;
    final hostGeneration = _hostGeneration;
    final detailGeneration = _detailGeneration;
    try {
      final pages = await _loadPreviewPages();
      if (!mounted ||
          !_isCurrentDetailScope(
            detailGeneration: detailGeneration,
            hostGeneration: hostGeneration,
          ) ||
          _subscribedRoute?.isCurrent == false) {
        return;
      }
      final index = resolveDetailPreviewPageIndex(thumbnail, pages.pages);
      if (index == null) {
        defaultToast(context, '暂无法确认预览对应的页面');
        return;
      }
      _openReader(widget.comicSimple, initRank: index, comicInfo: info, preloadedPages: pages);
    } catch (_) {
      if (mounted && hostGeneration == _hostGeneration && detailGeneration == _detailGeneration &&
          _subscribedRoute?.isCurrent != false) {
        defaultToast(context, '暂无法打开预览对应的页面');
      }
    } finally {
      _openingPreview = false;
    }
  }

  void _openReader(
    ComicSimple comic, {
    int initRank = 0,
    List<ComicSimple> chapters = const [],
    int chapterIndex = 0,
    ComicSimple? series,
    ComicInfo? comicInfo,
    ComicInfo? seriesInfo,
    ComicTranslationStatus? cachedTranslationStatus,
    ComicPagesResult? preloadedPages,
  }) {
    if (!mounted || _subscribedRoute?.isCurrent == false) {
      return;
    }
    if (!_ensureCurrentDetailOrigin()) {
      return;
    }
    final origin = _detailHost;
    // Reading history is recorded only when ComicReaderScreen actually mounts.
    Navigator.of(context).push(MaterialPageRoute(builder: (BuildContext context) {
      return ComicReaderScreen(
        comic: comic,
        chapters: chapters,
        chapterIndex: chapterIndex,
        series: series,
        comicInfo: comicInfo,
        seriesInfo: seriesInfo,
        cachedTranslationStatus: cachedTranslationStatus,
        onCompletion: widget.recommendationAttribution == null
            ? null
            : () => widget.recommendationAttribution!.confirmCompletion(
                  workId: widget.comicSimple.id,
                ),
        completionWorkId: widget.comicSimple.id,
        initRank: initRank,
        loadResult: () {
          if (host_config.host != origin) {
            return Future.error(StateError('阅读入口属于原分流。'));
          }
          if (preloadedPages != null) {
            return Future<ComicPagesResult>.value(preloadedPages);
          }
          return methods.comicPages(comic.id);
        },
      );
    }));
  }

  void _toggleChaptersExpanded() {
    if (!mounted) return;
    setState(() {
      _chaptersExpanded = !_chaptersExpanded;
    });
  }

  Widget _buildChapterHeader(int chapterCount) {
    return ValueListenableBuilder<_SeriesProgress>(
      valueListenable: _seriesProgressNotifier,
      builder: (BuildContext context, _SeriesProgress progress, _) {
        final reduceMotion = appShouldReduceMotion(context);
        final colorScheme = Theme.of(context).colorScheme;
        final latest = progress.latest;
        final expanded = _chaptersExpanded;
        final titleWidget = Text(
          '章节 ($chapterCount)',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.bold,
          ),
        );
        return Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Semantics(
            container: true,
            button: true,
            expanded: expanded,
            onTapHint: expanded ? '收起章节列表' : '展开章节列表',
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                key: comicInfoChapterToggleKey,
                onTap: _toggleChaptersExpanded,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 48),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 8,
                    ),
                    child: Row(
                      children: [
                        if (latest == null)
                          Expanded(child: titleWidget)
                        else ...[
                          titleWidget,
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              latest.lastPage > 0
                                  ? '上次读到：第 ${latest.index + 1} 章 · 第 ${latest.lastPage + 1} 页'
                                  : '上次读到：第 ${latest.index + 1} 章',
                              textAlign: TextAlign.end,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                color: colorScheme.primary,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ],
                        const SizedBox(width: 4),
                        ExcludeSemantics(
                          child: AnimatedRotation(
                            turns: expanded ? 0.5 : 0.0,
                            duration: reduceMotion
                                ? Duration.zero
                                : const Duration(milliseconds: 180),
                            curve: Curves.easeOutCubic,
                            child: Icon(
                              Icons.expand_more,
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ],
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

  Widget _buildChapterTile({
    required List<ComicSimple> chapters,
    required int index,
    required ComicInfo seriesInfo,
  }) {
    final chapter = chapters[index];
    return ValueListenableBuilder<_SeriesProgress>(
      valueListenable: _seriesProgressNotifier,
      builder: (BuildContext context, _SeriesProgress progress, _) {
        final colorScheme = Theme.of(context).colorScheme;
        final latest = progress.latest;
        final log = progress.logs[chapter.id];
        final isLatest = latest?.index == index;
        final String? badgeText;
        if (isLatest) {
          badgeText = log != null && log.lastPage > 0
              ? '上次 · 第${log.lastPage + 1}页'
              : '上次读到';
        } else if (log != null) {
          badgeText = log.lastPage > 0 ? '已读 · 第${log.lastPage + 1}页' : '已读';
        } else {
          badgeText = null;
        }
        return ListTile(
          tileColor: isLatest
              ? colorScheme.primaryContainer.withValues(alpha: 0.35)
              : null,
          title: CcText(
            chapter.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: isLatest
                ? TextStyle(
                    fontWeight: FontWeight.w600,
                    color: colorScheme.primary,
                  )
                : null,
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (badgeText != null) ...[
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: isLatest
                        ? colorScheme.primary.withValues(alpha: 0.14)
                        : colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    badgeText,
                    maxLines: 1,
                    softWrap: false,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight:
                          isLatest ? FontWeight.w600 : FontWeight.normal,
                      color: isLatest
                          ? colorScheme.primary
                          : colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
              ],
              Icon(
                isLatest
                    ? Icons.bookmark_rounded
                    : Icons.menu_book_outlined,
                color: isLatest ? colorScheme.primary : null,
              ),
            ],
          ),
          onTap: () async {
            if (!_ensureCurrentDetailOrigin()) return;
            final hostGeneration = _hostGeneration;
            final detailGeneration = _detailGeneration;
            final series = chapters.map(_chapterComic).toList();
            final comic = series[index];
            var pos = log?.lastPage ?? 0;
            try {
              pos = await methods.loadViewLog(comic.id);
            } catch (_) {}
            if (!mounted) return;
            if (!_isCurrentDetailScope(
              detailGeneration: detailGeneration,
              hostGeneration: hostGeneration,
            )) {
              _notifyStaleDetailSource();
              return;
            }
            _openReader(
              comic,
              initRank: pos,
              chapters: series,
              chapterIndex: index,
              series: widget.comicSimple,
              seriesInfo: seriesInfo,
            );
          },
        );
      },
    );
  }

  Widget _buildTag(String tag) {
    return CcBuilder(
      (context) => ComicDetailTagChip(
        tag: tag,
        label: ccConvert(tag),
        onSearch: (rawTag) {
          Navigator.of(context)
              .push(MaterialPageRoute(builder: (BuildContext context) {
            return BrowserScreen(tag: rawTag);
          }));
        },
      ),
    );
  }
}

/// Compact secondary actions row placed directly under the detail header and
/// before tags (also when the comic has no tags), never after the previews.
/// Comments stay click-to-load (no request until the button is tapped) and
/// expose the sheet's official reply entry; later toggle reuses [LaterButton]
/// with an always-visible state label. Opt-in tag preference feedback buttons
/// are mounted only when already enabled and the work has non-empty tags so
/// disabled/untagged details render with zero extra spacing or layout shift.
class _ComicInfoSecondaryActions extends StatefulWidget {
  final ComicSimple comic;
  final List<String> tags;
  final ShelfLaterController? laterController;

  const _ComicInfoSecondaryActions({
    required this.comic,
    this.tags = const <String>[],
    this.laterController,
  });

  @override
  State<_ComicInfoSecondaryActions> createState() =>
      _ComicInfoSecondaryActionsState();
}

class _ComicInfoSecondaryActionsState
    extends State<_ComicInfoSecondaryActions> {
  bool _listeningRecommend = false;
  bool _optInRequested = false;
  bool _showRecommendFeedback = false;

  bool get _hasEligibleTags =>
      widget.comic.id > 0 && widget.tags.any((tag) => tag.trim().isNotEmpty);

  void _syncRecommendState() {
    final eligible = _hasEligibleTags;
    if (eligible && !_listeningRecommend) {
      labTagRecommendController.addListener(_onRecommendChanged);
      _listeningRecommend = true;
    } else if (!eligible && _listeningRecommend) {
      labTagRecommendController.removeListener(_onRecommendChanged);
      _listeningRecommend = false;
    }
    if (eligible &&
        !_optInRequested &&
        !labTagRecommendController.isOptInLoaded) {
      _optInRequested = true;
      unawaited(labTagRecommendController.ensureOptInLoaded());
    }
    _showRecommendFeedback = eligible && labTagRecommendController.isEnabled;
  }

  void _onRecommendChanged() {
    final next = _hasEligibleTags && labTagRecommendController.isEnabled;
    if (next != _showRecommendFeedback && mounted) {
      setState(() {
        _showRecommendFeedback = next;
      });
    }
  }

  @override
  void initState() {
    super.initState();
    _syncRecommendState();
  }

  @override
  void didUpdateWidget(covariant _ComicInfoSecondaryActions oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncRecommendState();
  }

  @override
  void dispose() {
    if (_listeningRecommend) {
      labTagRecommendController.removeListener(_onRecommendChanged);
      _listeningRecommend = false;
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final comic = widget.comic;
    final laterController = widget.laterController;
    final controller = laterController ?? labShelfLaterController;
    final foreground = colorScheme.onSurface.withValues(alpha: 0.88);
    const tapTarget = BoxConstraints(minWidth: 48, minHeight: 48);
    final commentsStyle = TextButton.styleFrom(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      minimumSize: const Size(48, 48),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      foregroundColor: foreground,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      textStyle: theme.textTheme.bodySmall?.copyWith(
        fontSize: 13,
        fontWeight: FontWeight.w500,
      ),
    );

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Wrap(
        key: comicInfoQuickActionsKey,
        alignment: WrapAlignment.center,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        runSpacing: 6,
        children: [
          ValueListenableBuilder<Map<int, ShelfMarker>>(
            valueListenable: controller.markersListenable,
            builder: (BuildContext context, Map<int, ShelfMarker> markers, _) {
              final isLater = markers[comic.id]?.readLater == true;
              return Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ConstrainedBox(
                    constraints: tapTarget,
                    child: LaterButton(
                      key: comicInfoLaterButtonKey,
                      comic: comic,
                      controller: laterController,
                    ),
                  ),
                  Flexible(
                    child: ExcludeSemantics(
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () {
                          unawaited(
                            toggleLaterWithFeedback(
                              context,
                              comic,
                              controller: controller,
                            ),
                          );
                        },
                        child: ConstrainedBox(
                          constraints: tapTarget,
                          child: Align(
                            widthFactor: 1,
                            heightFactor: 1,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4,
                              ),
                              child: Text(
                                isLater ? '已稍后再看' : '稍后再看',
                                maxLines: 1,
                                softWrap: false,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  fontSize: 13,
                                  fontWeight: isLater
                                      ? FontWeight.w600
                                      : FontWeight.w500,
                                  color: isLater
                                      ? colorScheme.primary
                                      : foreground,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
          if (parseCreatorTitleCandidates(comic.title).isNotEmpty)
            CreatorWatchButton(title: comic.title),
          Tooltip(
            message: '查看只读评论，可前往官网发表或回复',
            child: TextButton(
              key: comicInfoCommentsButtonKey,
              style: commentsStyle,
              onPressed: () {
                unawaited(
                  showComicComments(
                    context,
                    comic.id,
                    showOfficialCommentEntry: true,
                  ),
                );
              },
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.chat_bubble_outline, size: 16),
                  SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      '评论',
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (_showRecommendFeedback)
            RecommendDetailFeedbackButtons(
              comicId: comic.id,
              tags: widget.tags,
            ),
        ],
      ),
    );
  }
}
