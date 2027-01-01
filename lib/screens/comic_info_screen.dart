import 'dart:async';
import 'dart:io' show FileSystemException;
import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/downloads.dart'
    show
        downloadStatusFailed,
        downloadStatusPaused,
        downloadStatusPending,
        downloadStatusSuccess;
import 'package:wnacg/backend/favorite_membership.dart' as fm;
import 'package:wnacg/backend/jm_id_lookup.dart';
import 'package:wnacg/backend/offline.dart' show OfflineDownloadImageException;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/translation_visibility.dart';
import 'package:wnacg/lab/comments/comments_sheet.dart';
import 'package:wnacg/lab/discover/creator_watch.dart'
    show parseCreatorTitleCandidates;
import 'package:wnacg/lab/discover/creator_watch_screen.dart';
import 'package:wnacg/lab/discover/discover_filter.dart';
import 'package:wnacg/lab/discover/discover_store.dart'
    show normalizeDiscoverOrigin;
import 'package:wnacg/lab/recommend/comic_tag_cache.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_detail_feedback.dart';
import 'package:wnacg/lab/recommend/recommend_stats.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart'
    show normalizeRecommendTagList;
import 'package:wnacg/lab/share/reading_list_picker_sheet.dart';
import 'package:wnacg/lab/share/reading_list_store.dart';
import 'package:wnacg/lab/shelf/later_button.dart';
import 'package:wnacg/lab/shelf/later_controller.dart';
import 'package:wnacg/lab/shelf/shelf_models.dart';
import 'package:wnacg/lab/shelf/shelf_note_sheet.dart';
import 'package:wnacg/lab/shelf/shelf_store.dart'
    show ShelfMarkerStorageException;
import 'package:wnacg/screens/components/main_tab_header.dart'
    show openRecommendDiscoveryScreen;

import '../basic/commons.dart';
import '../configs/content_convert.dart';
import '../configs/host.dart' as host_config;
import '../configs/login_state.dart';
import '../configs/themes.dart' show appShouldReduceMotion;
import 'browser_screen.dart';
import 'comic_reader_screen.dart';
import 'components/comic_description_card.dart';
import 'components/comic_detail_overview.dart';
import 'components/comic_detail_selectable_title.dart';
import 'components/comic_detail_tag_chip.dart';
import 'components/comic_detail_tags.dart';
import 'components/content_builder.dart';
import 'components/detail_cover_motion.dart';
import 'components/detail_preview.dart';
import 'components/error_types.dart';
import 'components/favorite_feedback_button.dart';
import 'components/favorite_folder_picker.dart';
import 'components/images.dart';
import 'components/quick_resume.dart';
import 'components/search_exclusion_template_sheet.dart';
import 'components/series_detail_preview.dart';
import 'download_info_screen.dart';
import 'downloads_screen.dart';
import 'favourite_screen.dart';
import 'official_comic_webview_screen.dart';
import 'search_screen.dart';

const Key comicInfoCoverTapKey = Key('COMIC_INFO_COVER_TAP');
const Key comicInfoUploaderLinkKey = Key('COMIC_INFO_UPLOADER_LINK');
const Key comicInfoUploaderPlainKey = Key('COMIC_INFO_UPLOADER_PLAIN');
const Key comicInfoFavoriteSuccessSnackBarKey = Key(
  'COMIC_INFO_FAVORITE_SUCCESS_SNACKBAR',
);
const Key comicInfoFavoriteConfirmedIconKey = Key(
  'COMIC_INFO_FAVORITE_CONFIRMED_ICON',
);
const Key comicInfoFavoriteUnfilledIconKey = Key(
  'COMIC_INFO_FAVORITE_UNFILLED_ICON',
);
const Key comicInfoFavoriteUnverifiedIconKey = Key(
  'COMIC_INFO_FAVORITE_UNVERIFIED_ICON',
);
const Key comicInfoFavoriteSubmittingKey = Key(
  'COMIC_INFO_FAVORITE_SUBMITTING',
);
const Key comicInfoFavoriteLoadingKey = Key('COMIC_INFO_FAVORITE_LOADING');
const Key comicInfoStaleSourceBannerKey = Key('COMIC_INFO_STALE_SOURCE_BANNER');
const Key comicInfoChapterToggleKey = Key('COMIC_INFO_CHAPTER_TOGGLE');
const Key comicInfoDirectoryButtonKey = Key('COMIC_INFO_DIRECTORY_BUTTON');
const Key comicInfoChapterSheetKey = Key('COMIC_INFO_CHAPTER_SHEET');
const Key comicInfoChapterSheetCloseKey = Key('COMIC_INFO_CHAPTER_SHEET_CLOSE');
const Key comicInfoChapterSheetDownloadAllKey = Key(
  'COMIC_INFO_CHAPTER_SHEET_DOWNLOAD_ALL',
);
const Key comicInfoChapterSheetResumeKey = Key(
  'COMIC_INFO_CHAPTER_SHEET_RESUME',
);
const Key comicInfoChapterSheetSortKey = Key('COMIC_INFO_CHAPTER_SHEET_SORT');
const Key comicInfoChapterSheetFilterAllKey = Key(
  'COMIC_INFO_CHAPTER_SHEET_FILTER_ALL',
);
const Key comicInfoChapterSheetFilterUnreadKey = Key(
  'COMIC_INFO_CHAPTER_SHEET_FILTER_UNREAD',
);
const Key comicInfoChapterSheetFilterDownloadedKey = Key(
  'COMIC_INFO_CHAPTER_SHEET_FILTER_DOWNLOADED',
);
const Key comicInfoChapterSheetSelectToggleKey = Key(
  'COMIC_INFO_CHAPTER_SHEET_SELECT_TOGGLE',
);
const Key comicInfoChapterSheetResetFiltersKey = Key(
  'COMIC_INFO_CHAPTER_SHEET_RESET_FILTERS',
);
const Key comicInfoChapterSheetSelectionBarKey = Key(
  'COMIC_INFO_CHAPTER_SHEET_SELECTION_BAR',
);
const Key comicInfoChapterSheetSelectAllVisibleKey = Key(
  'COMIC_INFO_CHAPTER_SHEET_SELECT_ALL_VISIBLE',
);
const Key comicInfoChapterSheetClearSelectionKey = Key(
  'COMIC_INFO_CHAPTER_SHEET_CLEAR_SELECTION',
);
const Key comicInfoChapterSheetDownloadSelectedKey = Key(
  'COMIC_INFO_CHAPTER_SHEET_DOWNLOAD_SELECTED',
);
const Key comicInfoChapterSheetMarkReadKey = Key(
  'COMIC_INFO_CHAPTER_SHEET_MARK_READ',
);
const Key comicInfoChapterSheetMarkUnreadKey = Key(
  'COMIC_INFO_CHAPTER_SHEET_MARK_UNREAD',
);
const Key comicInfoChapterSheetMarkPreviousReadKey = Key(
  'COMIC_INFO_CHAPTER_SHEET_MARK_PREVIOUS_READ',
);
const Key comicInfoChapterSheetDeleteSelectedKey = Key(
  'COMIC_INFO_CHAPTER_SHEET_DELETE_SELECTED',
);
const Key comicInfoChapterSheetBulkProgressKey = Key(
  'COMIC_INFO_CHAPTER_SHEET_BULK_PROGRESS',
);
const Key comicInfoChapterSheetBulkProgressBarKey = Key(
  'COMIC_INFO_CHAPTER_SHEET_BULK_PROGRESS_BAR',
);
const Key comicInfoChapterSheetBulkProgressLabelKey = Key(
  'COMIC_INFO_CHAPTER_SHEET_BULK_PROGRESS_LABEL',
);
const Key comicInfoFloatingActionsKey = Key('COMIC_INFO_FLOATING_ACTIONS');
const Key comicInfoQuickActionsKey = Key('COMIC_INFO_QUICK_ACTIONS');
const Key comicInfoLaterButtonKey = Key('COMIC_INFO_LATER_BUTTON');
const Key comicInfoReadingListButtonKey = Key('COMIC_INFO_READING_LIST_BUTTON');
const Key comicInfoNoteButtonKey = Key('COMIC_INFO_NOTE_BUTTON');
const Key comicInfoNoteCardKey = Key('COMIC_INFO_NOTE_CARD');
const Key comicInfoNoteEditButtonKey = Key('COMIC_INFO_NOTE_EDIT_BUTTON');
const Key comicInfoNoteExpandButtonKey = Key('COMIC_INFO_NOTE_EXPAND_BUTTON');
const Key comicInfoCommentsButtonKey = Key('COMIC_INFO_COMMENTS_BUTTON');
const Key comicInfoFindSimilarButtonKey = Key('COMIC_INFO_FIND_SIMILAR_BUTTON');
const Key comicInfoDownloadBusyKey = Key('COMIC_INFO_DOWNLOAD_BUSY');
const Key comicInfoCopyLinkButtonKey = Key('COMIC_INFO_COPY_LINK_BUTTON');
const Key comicInfoOverflowMenuButtonKey = Key(
  'COMIC_INFO_OVERFLOW_MENU_BUTTON',
);
const Key comicInfoOpenInWebViewButtonKey = Key(
  'COMIC_INFO_OPEN_IN_WEBVIEW_BUTTON',
);
const Key comicInfoRefreshButtonKey = Key('COMIC_INFO_REFRESH_BUTTON');
const Key comicInfoRefreshBusyKey = Key('COMIC_INFO_REFRESH_BUSY');
const Key comicInfoRefreshErrorSnackBarKey = Key(
  'COMIC_INFO_REFRESH_ERROR_SNACKBAR',
);

/// Builds a clean canonical HTTPS detail URL for [comicId] using
/// [preferredHost], falling back to the active mirror origin or
/// [host_config.defaultSiteHost].
///
/// Returns `null` when [comicId] is not positive. Strips credentials, query
/// parameters, and fragments via [host_config.normalizeValidHttpsHost].
String? buildCanonicalWnacgComicUrl(int comicId, {String? preferredHost}) {
  if (comicId <= 0) return null;
  final origin =
      host_config.normalizeValidHttpsHost(preferredHost ?? '') ??
      host_config.normalizeValidHttpsHost(
        host_config.activeHostOrNull() ?? '',
      ) ??
      host_config.defaultSiteHost;
  return '$origin/photos-index-aid-$comicId.html';
}

/// 写入后的同夹回查最多读取的页数：覆盖第 2 页成员，但不遍历整个收藏库；
/// 超出范围时保留“待确认”，不猜成功。
const int _favoriteReadbackMaxPages = 2;

class ComicInfoScreen extends StatefulWidget {
  final ComicSimple comicSimple;
  final RecommendStatsAttribution? recommendationAttribution;
  final Future<bool> Function(BuildContext context)? _openLoginForTest;
  final ShelfLaterController? _laterControllerForTest;
  final ReadingListStore? _readingListStoreForTest;
  final Future<void> Function(List<ComicSimple> targets)?
  _pushToDownloadsForTest;
  final Future<void> Function(int id, int initRank)?
  _saveChapterProgressForTest;
  final Future<void> Function(Iterable<int> ids, int initRank)?
  _saveChapterProgressBatchForTest;
  final Future<void> Function(int id)? _clearHistoryByIdForTest;
  final Future<void> Function(Iterable<int> ids)? _clearHistoryByIdsForTest;
  final Future<void> Function(
    BuildContext context,
    int comicId,
    String? preferredHost,
  )?
  _openInWebViewForTest;

  const ComicInfoScreen(
    this.comicSimple, {
    super.key,
    this.recommendationAttribution,
    @visibleForTesting
    Future<bool> Function(BuildContext context)? openLoginForTest,
    @visibleForTesting ShelfLaterController? laterControllerForTest,
    @visibleForTesting ReadingListStore? readingListStoreForTest,
    @visibleForTesting
    Future<void> Function(List<ComicSimple> targets)? pushToDownloadsForTest,
    @visibleForTesting
    Future<void> Function(int id, int initRank)? saveChapterProgressForTest,
    @visibleForTesting
    Future<void> Function(Iterable<int> ids, int initRank)?
    saveChapterProgressBatchForTest,
    @visibleForTesting Future<void> Function(int id)? clearHistoryByIdForTest,
    @visibleForTesting
    Future<void> Function(Iterable<int> ids)? clearHistoryByIdsForTest,
    @visibleForTesting
    Future<void> Function(
      BuildContext context,
      int comicId,
      String? preferredHost,
    )?
    openInWebViewForTest,
  }) : _openLoginForTest = openLoginForTest,
       _laterControllerForTest = laterControllerForTest,
       _readingListStoreForTest = readingListStoreForTest,
       _pushToDownloadsForTest = pushToDownloadsForTest,
       _saveChapterProgressForTest = saveChapterProgressForTest,
       _saveChapterProgressBatchForTest = saveChapterProgressBatchForTest,
       _clearHistoryByIdForTest = clearHistoryByIdForTest,
       _clearHistoryByIdsForTest = clearHistoryByIdsForTest,
       _openInWebViewForTest = openInWebViewForTest;

  @override
  State<StatefulWidget> createState() => _ComicInfoScreenState();
}

class _ComicDownloadStatus {
  final int completedCount;
  final int pendingCount;
  final int pausedCount;
  final int failedCount;
  final int totalCount;
  final Set<int> coveredIds;
  final Set<int> completedIds;
  final Set<int> pendingIds;
  final Set<int> pausedIds;
  final Set<int> failedIds;
  final ComicDownloadDto? standaloneDownload;

  const _ComicDownloadStatus({
    required this.completedCount,
    required this.pendingCount,
    this.pausedCount = 0,
    required this.failedCount,
    required this.totalCount,
    required this.coveredIds,
    this.completedIds = const <int>{},
    this.pendingIds = const <int>{},
    this.pausedIds = const <int>{},
    this.failedIds = const <int>{},
    this.standaloneDownload,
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

enum _DetailFavoriteVisualState { confirmed, unverifiedPending, unfilled }

enum _FavoriteBusyPhase {
  none,
  loadingFolders,
  waitingForUser,
  checkingFolder,
  submitting,
}

enum _ChapterSheetFilter { all, unread, downloaded }

class _ComicInfoScreenState extends State<ComicInfoScreen>
    with RouteAware, SingleTickerProviderStateMixin {
  late Future<site.ComicDetailResult> _detailFuture;
  ValueNotifier<int> _positionNotifier = ValueNotifier<int>(0);
  ValueNotifier<_SeriesProgress> _seriesProgressNotifier =
      ValueNotifier<_SeriesProgress>(_SeriesProgress.empty);
  ValueNotifier<_ComicDownloadStatus?> _downloadStatusNotifier =
      ValueNotifier<_ComicDownloadStatus?>(null);
  final List<ChangeNotifier> _retiredNotifiers = <ChangeNotifier>[];
  List<ComicSimple> _loadedChapters = const <ComicSimple>[];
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
  Object? _openingPreviewId;
  bool _downloadBusy = false;
  bool _enqueuingDownload = false;
  bool _chapterBulkActionBusy = false;
  bool _chapterBulkActionConfirming = false;
  String? _chapterBulkActionLabel;
  int _chapterBulkActionCompleted = 0;
  int _chapterBulkActionTotal = 0;
  final Set<int> _enqueuingChapterIds = <int>{};
  final ValueNotifier<int> _enqueuingChaptersRevision = ValueNotifier<int>(0);
  int _downloadActionSeq = 0;
  final _detailMessenger = GlobalKey<ScaffoldMessengerState>();
  final _chapterSheetMessenger = GlobalKey<ScaffoldMessengerState>();
  final _overlayStackKey = GlobalKey();
  final _directoryButtonAnchorKey = GlobalKey();
  final _chapterCardContentKey = GlobalKey();
  final _latestChapterRowKey = GlobalKey();
  late final AnimationController _chapterSheetController;
  late final Animation<double> _chapterSheetCurve;
  late final ScrollController _chapterScrollController;
  site.ComicDetailResult? _chapterSheetDetail;
  Rect? _chapterAnchorRect;
  bool _chapterSheetOpen = false;
  bool _navigatingFromChapterSheet = false;
  bool _chapterSortDescending = false;
  _ChapterSheetFilter _chapterFilter = _ChapterSheetFilter.all;
  bool _chapterMultiSelectMode = false;
  final Set<int> _selectedChapterIds = <int>{};
  ValueNotifier<bool> _coverSettled = ValueNotifier<bool>(false);
  bool _detailCoverDone = false;
  late String _detailHost;
  bool _detailLoaded = false;
  bool _refreshing = false;
  Future<void>? _refreshFuture;
  int _refreshSeq = 0;
  int _detailGeneration = 0;
  int _detailHostGeneration = 0;
  int _hostGeneration = 0;
  int _renderedHostGeneration = 0;
  int _favoriteGeneration = 0;
  String? _jmId;
  int _jmIdGeneration = 0;
  bool _jmIdCacheLookupPending = false;
  bool _jmIdBackgroundLookupPending = false;

  bool get _jmIdLookupPending =>
      widget.comicSimple.id > 0 &&
      _jmId == null &&
      (_jmIdCacheLookupPending || _jmIdBackgroundLookupPending);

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
    if (_chapterSheetOpen && !_navigatingFromChapterSheet) {
      return;
    }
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
      unawaited(_loadCachedJmId());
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

  void _resetChapterBulkActionState() {
    _chapterBulkActionBusy = false;
    _chapterBulkActionConfirming = false;
    _chapterBulkActionLabel = null;
    _chapterBulkActionCompleted = 0;
    _chapterBulkActionTotal = 0;
  }

  void _reloadDetail() {
    if (!mounted) return;
    _refreshSeq++;
    _refreshFuture = null;
    _refreshing = false;
    _progressLoadSeq++;
    _downloadStatusSeq++;
    _downloadActionSeq++;
    _downloadBusy = false;
    _enqueuingDownload = false;
    _resetChapterBulkActionState();
    _enqueuingChapterIds.clear();
    _enqueuingChaptersRevision.value++;
    _openingPreview = false;
    _openingPreviewId = null;
    _favoriteGeneration++;
    _resetFavoriteTransientState();
    _loadedChapters = const <ComicSimple>[];
    _seriesProgressNotifier.value = _SeriesProgress.empty;
    _downloadStatusNotifier.value = null;
    _resetChapterSheetState();
    setState(() {
      _detailFuture = _startDetailLoad();
    });
    unawaited(_refreshStandalonePosition());
    unawaited(_refreshDownloadStatus(_detailFuture));
  }

  Future<void> _refreshDetail() {
    final existing = _refreshFuture;
    if (existing != null) {
      return existing;
    }
    if (!mounted) {
      return Future<void>.value();
    }
    final comicId = widget.comicSimple.id;
    if (comicId <= 0) {
      return Future<void>.value();
    }
    if (!_detailLoaded || !_isDetailHostCurrent) {
      _reloadDetail();
      return Future<void>.value();
    }
    final generation = _detailGeneration;
    final hostGeneration = _hostGeneration;
    final requestHost = _detailHost;
    final cacheEpoch = comicTranslationCacheEpoch;
    final refreshSeq = ++_refreshSeq;

    setState(() {
      _refreshing = true;
    });

    final future = () async {
      try {
        final detail = await methods.comicDetail(comicId);
        if (refreshSeq != _refreshSeq ||
            !_isCurrentDetailScope(
              detailGeneration: generation,
              hostGeneration: hostGeneration,
              expectedHost: requestHost,
            ) ||
            comicId != widget.comicSimple.id) {
          return;
        }
        final refreshedFuture = Future<site.ComicDetailResult>.value(detail);
        refreshedFuture.ignore();
        _detailLoaded = true;
        _loadedChapters = detail.chapters.comics;
        if (_chapterSheetOpen) {
          _chapterSheetDetail = detail;
        }
        unawaited(
          Zone.root.run(
            () => _recordPassiveComicTagCache(
              origin: requestHost,
              comicId: comicId,
              comicInfo: detail.info.comicInfo,
            ),
          ),
        );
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
        setState(() {
          _detailFuture = refreshedFuture;
        });
        if (_loadedChapters.isEmpty) {
          _seriesProgressNotifier.value = _SeriesProgress.empty;
          unawaited(
            syncStandaloneComicTranslationCache(
              comic: widget.comicSimple,
              decision: decision,
              expectedEpoch: cacheEpoch,
            ).catchError((_) {}),
          );
          unawaited(_refreshStandalonePosition());
        } else {
          unawaited(_refreshSeriesProgress(_loadedChapters));
        }
        unawaited(_refreshDownloadStatus(refreshedFuture));
        unawaited(_loadCachedJmId());
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted &&
              _isCurrentDetailScope(
                detailGeneration: generation,
                hostGeneration: hostGeneration,
                expectedHost: requestHost,
              )) {
            _maybeScheduleFavoriteProbe();
          }
        });
      } catch (error) {
        if (refreshSeq != _refreshSeq ||
            !_isCurrentDetailScope(
              detailGeneration: generation,
              hostGeneration: hostGeneration,
              expectedHost: requestHost,
            ) ||
            comicId != widget.comicSimple.id) {
          return;
        }
        if (_detailLoaded) {
          final isNetwork = errorType('$error') == errorTypeNetwork;
          _showDetailFeedback(
            isNetwork ? '刷新失败，请检查网络' : '刷新失败，请稍后重试',
            key: comicInfoRefreshErrorSnackBarKey,
          );
        }
      } finally {
        if (refreshSeq == _refreshSeq) {
          _refreshFuture = null;
          if (mounted && _refreshing) {
            setState(() {
              _refreshing = false;
            });
          } else {
            _refreshing = false;
          }
        }
      }
    }();
    _refreshFuture = future;
    return future;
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
      Zone.root.run(
        () => _recordPassiveComicTagCache(
          origin: requestHost,
          comicId: comicId,
          comicInfo: detail.info.comicInfo,
        ),
      ),
    );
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

  Future<void> _recordPassiveComicTagCache({
    required String origin,
    required int comicId,
    required ComicInfo comicInfo,
  }) async {
    try {
      final normalizedOrigin = normalizeComicTagCacheOrigin(origin);
      if (normalizedOrigin.isEmpty || comicId <= 0) return;
      await sharedComicTagCache.putMetadataBatch(
        normalizedOrigin,
        <int, ({List<String> tags, int? pageCount, int? favoriteCount})>{
          comicId: (
            tags: comicInfo.tags,
            pageCount: comicInfo.pageCount,
            favoriteCount: comicInfo.favoriteCount,
          ),
        },
      );
    } catch (_) {
      // Passive local metadata capture must never affect detail loading.
    }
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
      if (!_isCurrentDetailScope(
            detailGeneration: generation,
            hostGeneration: hostGeneration,
            expectedHost: origin,
          ) ||
          comicId != widget.comicSimple.id) {
        return;
      }
      final info = detail.info;
      discoverFilterMetadata.recordFetchedDetail(
        enabled: true,
        origin: normalizeDiscoverOrigin(origin),
        comicId: comicId,
        metadata: DiscoverDetailMetadata(
          tags: info.comicInfo.tags,
          title: widget.comicSimple.title,
          uploaderName: info.uploader.name,
          uploaderUid: info.uploader.uid ?? '',
          totalPages: info.comicInfo.pageCount,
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
            completedIds: <int>{comicId},
            standaloneDownload: ComicDownloadDto(
              host: info.host,
              id: info.id,
              cover: info.cover,
              title: info.title,
              status: info.status,
              coverDownload: info.coverDownload,
              fetchedInfo: true,
              fetchPage: true,
              pageCount: info.pageCount,
              pageDown: info.pageDown,
              deleting: info.deleting,
              coverPath: '',
            ),
          );
        }
        if (info.status == downloadStatusPending) {
          return _ComicDownloadStatus(
            completedCount: 0,
            pendingCount: 1,
            failedCount: 0,
            totalCount: 1,
            coveredIds: <int>{comicId},
            pendingIds: <int>{comicId},
          );
        }
        final isPaused = info.status == downloadStatusPaused;
        final isFailed = info.status == downloadStatusFailed;
        return _ComicDownloadStatus(
          completedCount: 0,
          pendingCount: 0,
          pausedCount: isPaused ? 1 : 0,
          failedCount: isFailed ? 1 : 0,
          totalCount: 1,
          coveredIds: const <int>{},
          pausedIds: isPaused ? <int>{comicId} : const <int>{},
          failedIds: isFailed ? <int>{comicId} : const <int>{},
        );
      }
      final statuses = await methods.downloadStatusesByIds(
        chapters.map((chapter) => chapter.id),
      );
      final completedIds = <int>{};
      final pendingIds = <int>{};
      final pausedIds = <int>{};
      final failedIds = <int>{};
      for (final chapter in chapters) {
        final status = statuses[chapter.id];
        if (status == null) continue;
        if (status == downloadStatusSuccess) {
          completedIds.add(chapter.id);
        } else if (status == downloadStatusPending) {
          pendingIds.add(chapter.id);
        } else if (status == downloadStatusPaused) {
          pausedIds.add(chapter.id);
        } else if (status == downloadStatusFailed) {
          failedIds.add(chapter.id);
        }
      }
      return _ComicDownloadStatus(
        completedCount: completedIds.length,
        pendingCount: pendingIds.length,
        pausedCount: pausedIds.length,
        failedCount: failedIds.length,
        totalCount: chapters.length,
        coveredIds: <int>{...completedIds, ...pendingIds},
        completedIds: completedIds,
        pendingIds: pendingIds,
        pausedIds: pausedIds,
        failedIds: failedIds,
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
      if (status.pausedCount > 0) {
        return '上次下载已暂停，继续下载这个漫画吗？';
      }
      return '下载这个漫画吗？';
    }
    if (status.completedCount == 0 &&
        status.pendingCount == 0 &&
        status.pausedCount == 0 &&
        status.failedCount == 0) {
      return '这是合集，下载全部 $targetCount 话吗？';
    }
    if (status.pendingCount == 0 &&
        status.pausedCount == 0 &&
        status.failedCount == 0 &&
        status.completedCount > 0) {
      return '已下载 ${status.completedCount}/${chapters.length} 话，下载剩余 $targetCount 话吗？';
    }
    final remainingCount = targetCount > status.failedCount + status.pausedCount
        ? targetCount - status.failedCount - status.pausedCount
        : 0;
    final parts = <String>[
      if (status.completedCount > 0) '已下载 ${status.completedCount} 话',
      if (status.pendingCount > 0) '排队中 ${status.pendingCount} 话',
      if (status.pausedCount > 0) '已暂停 ${status.pausedCount} 话',
      if (status.failedCount > 0) '失败 ${status.failedCount} 话',
    ];
    final String action;
    if (remainingCount > 0 &&
        status.failedCount > 0 &&
        status.pausedCount > 0) {
      action =
          '下载剩余 $remainingCount 话、继续 ${status.pausedCount} 话并重试失败的 ${status.failedCount} 话吗？';
    } else if (remainingCount > 0 && status.failedCount > 0) {
      action = '下载剩余 $remainingCount 话并重试失败的 ${status.failedCount} 话吗？';
    } else if (remainingCount > 0 && status.pausedCount > 0) {
      action = '下载剩余 $remainingCount 话并继续暂停的 ${status.pausedCount} 话吗？';
    } else if (status.failedCount > 0 && status.pausedCount > 0) {
      action = '继续暂停的 ${status.pausedCount} 话并重试失败的 ${status.failedCount} 话吗？';
    } else if (status.failedCount > 0) {
      action = '重试失败的 ${status.failedCount} 话吗？';
    } else if (status.pausedCount > 0) {
      action = '继续暂停的 ${status.pausedCount} 话吗？';
    } else {
      action = '下载剩余 $remainingCount 话吗？';
    }
    return '共 ${chapters.length} 话（${parts.join('，')}），$action';
  }

  void _onDetailHostChanged() {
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

  void _onFavoriteSessionChanged() {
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
    _chapterSheetController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 260),
      reverseDuration: const Duration(milliseconds: 220),
    );
    _chapterSheetCurve = CurvedAnimation(
      parent: _chapterSheetController,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    _chapterScrollController = ScrollController();
    _chapterSheetController.addStatusListener(_onChapterSheetStatusChanged);
    host_config.hostEvent.addListener(_onDetailHostChanged);
    loginEvent.addListener(_onFavoriteSessionChanged);
    fm.favorites.addListener(_onFavoriteMembershipChanged);
    _cachedTranslationStatus = peekCachedComicTranslationStatus(
      widget.comicSimple.id,
    );
    _jmId = peekCachedJmId(widget.comicSimple.id);
    _jmIdCacheLookupPending = widget.comicSimple.id > 0 && _jmId == null;
    _jmIdBackgroundLookupPending = false;
    _detailFuture = _startDetailLoad();
    unawaited(_refreshStandalonePosition());
    unawaited(_refreshDownloadStatus(_detailFuture));
    unawaited(_loadCachedTranslationStatus());
    unawaited(_loadCachedJmId());
  }

  @override
  void didUpdateWidget(covariant ComicInfoScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.comicSimple.id != widget.comicSimple.id) {
      _refreshSeq++;
      _refreshFuture = null;
      _refreshing = false;
      _progressLoadSeq++;
      _downloadStatusSeq++;
      _downloadActionSeq++;
      _downloadBusy = false;
      _enqueuingDownload = false;
      _enqueuingChapterIds.clear();
      _enqueuingChaptersRevision.value++;
      _openingPreview = false;
      _openingPreviewId = null;
      _favoriteGeneration++;
      _jmIdGeneration++;
      _jmId = peekCachedJmId(widget.comicSimple.id);
      _jmIdCacheLookupPending = widget.comicSimple.id > 0 && _jmId == null;
      _jmIdBackgroundLookupPending = false;
      _resetFavoriteTransientState();
      _resetChapterSheetState();
      _loadedChapters = const <ComicSimple>[];
      _cachedTranslationStatus = peekCachedComicTranslationStatus(
        widget.comicSimple.id,
      );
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
      unawaited(_loadCachedJmId());
    }
  }

  @override
  void dispose() {
    _refreshSeq++;
    _refreshFuture = null;
    _refreshing = false;
    _progressLoadSeq++;
    _downloadStatusSeq++;
    _downloadActionSeq++;
    _favoriteGeneration++;
    _jmIdGeneration++;
    if (_subscribedRoute != null) {
      routeObserver.unsubscribe(this);
      _subscribedRoute = null;
    }
    host_config.hostEvent.removeListener(_onDetailHostChanged);
    loginEvent.removeListener(_onFavoriteSessionChanged);
    fm.favorites.removeListener(_onFavoriteMembershipChanged);
    for (final notifier in _retiredNotifiers) {
      notifier.dispose();
    }
    _retiredNotifiers.clear();
    _coverSettled.dispose();
    _positionNotifier.dispose();
    _seriesProgressNotifier.dispose();
    _downloadStatusNotifier.dispose();
    _enqueuingChaptersRevision.dispose();
    _chapterScrollController.dispose();
    _chapterSheetController
      ..removeStatusListener(_onChapterSheetStatusChanged)
      ..dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_chapterSheetOpen,
      onPopInvokedWithResult: (bool didPop, Object? _) {
        if (didPop) return;
        if (_chapterSheetOpen) {
          _closeChaptersPopover();
        }
      },
      child: ScaffoldMessenger(
        key: _detailMessenger,
        child: Stack(
          key: _overlayStackKey,
          fit: StackFit.expand,
          children: [
            _buildScaffold(context),
            if (_chapterSheetOpen && _chapterSheetDetail != null)
              _buildAnchoredChapterPopover(context, _chapterSheetDetail!),
          ],
        ),
      ),
    );
  }

  Widget _buildScaffold(BuildContext context) {
    final canCopyComic = widget.comicSimple.id > 0;
    return Scaffold(
      appBar: AppBar(
        title: CcText(widget.comicSimple.title),
        actions: [
          IconButton(
            key: comicInfoRefreshButtonKey,
            tooltip: '刷新',
            onPressed: _refreshing || !canCopyComic
                ? null
                : () => unawaited(_refreshDetail()),
            icon: _refreshing
                ? SizedBox(
                    key: comicInfoRefreshBusyKey,
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Theme.of(context).colorScheme.onSurface,
                    ),
                  )
                : const Icon(Icons.refresh_rounded),
          ),
          IconButton(
            key: comicInfoCopyLinkButtonKey,
            tooltip: '复制链接',
            onPressed: canCopyComic ? () => unawaited(_copyComicLink()) : null,
            icon: const Icon(Icons.link_rounded),
          ),
          FutureBuilder<site.ComicDetailResult>(
            future: _detailFuture,
            builder:
                (
                  BuildContext context,
                  AsyncSnapshot<site.ComicDetailResult> snapshot1,
                ) {
                  if (snapshot1.hasError ||
                      snapshot1.connectionState != ConnectionState.done) {
                    return Container();
                  }
                  final detail = snapshot1.requireData;
                  return ValueListenableBuilder<_ComicDownloadStatus?>(
                    valueListenable: _downloadStatusNotifier,
                    builder:
                        (
                          BuildContext context,
                          _ComicDownloadStatus? status,
                          Widget? _,
                        ) {
                          if (status == null) {
                            return Container();
                          }
                          if (status.isAllCovered) {
                            final isStandaloneCompleted =
                                detail.chapters.comics.isEmpty &&
                                status.isAllCompleted &&
                                status.standaloneDownload != null;
                            final doneLabel = status.isAllCompleted
                                ? '查看已下载'
                                : '查看下载队列';
                            return IconButton(
                              key: const Key('DOWNLOAD_DONE_BUTTON'),
                              tooltip: doneLabel,
                              onPressed: () {
                                if (!_ensureCurrentDetailOrigin()) return;
                                Navigator.of(context).push(
                                  MaterialPageRoute(
                                    builder: (BuildContext context) {
                                      if (isStandaloneCompleted) {
                                        return DownloadInfoScreen(
                                          status.standaloneDownload!,
                                        );
                                      }
                                      return const DownloadsScreen();
                                    },
                                  ),
                                );
                              },
                              icon: const Icon(Icons.download_done),
                            );
                          } else if (_enqueuingDownload) {
                            return IconButton(
                              key: const Key('DOWNLOAD_BUTTON'),
                              tooltip: '正在加入下载队列',
                              onPressed: null,
                              icon: SizedBox(
                                key: comicInfoDownloadBusyKey,
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Theme.of(
                                    context,
                                  ).colorScheme.onSurface,
                                ),
                              ),
                            );
                          } else {
                            return IconButton(
                              key: const Key('DOWNLOAD_BUTTON'),
                              tooltip: status.failedCount > 0
                                  ? '重试下载'
                                  : (status.pausedCount > 0 ? '继续下载' : '下载'),
                              onPressed: () => unawaited(
                                _handleDownloadAll(context, detail, status),
                              ),
                              icon: const Icon(Icons.download),
                            );
                          }
                        },
                  );
                },
          ),
          PopupMenuButton<_ComicInfoOverflowAction>(
            key: comicInfoOverflowMenuButtonKey,
            tooltip: '更多操作',
            onSelected: (action) {
              switch (action) {
                case _ComicInfoOverflowAction.openInWebView:
                  unawaited(_openInWebView());
              }
            },
            itemBuilder: (menuContext) =>
                <PopupMenuEntry<_ComicInfoOverflowAction>>[
                  PopupMenuItem<_ComicInfoOverflowAction>(
                    key: comicInfoOpenInWebViewButtonKey,
                    value: _ComicInfoOverflowAction.openInWebView,
                    enabled: canCopyComic,
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.public_outlined, size: 18),
                        SizedBox(width: 8),
                        Text('在网页中查看'),
                      ],
                    ),
                  ),
                ],
          ),
        ],
      ),
      body: Stack(
        children: [
          _body(),
          Positioned(
            left: 20,
            right: 20,
            bottom: MediaQuery.paddingOf(context).bottom + 33,
            child: _buildFloatingActions(context),
          ),
        ],
      ),
    );
  }

  Widget _buildFloatingActions(BuildContext context) {
    return Row(
      key: comicInfoFloatingActionsKey,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [_directoryButton(), _favouriteButton()],
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Align(
            alignment: Alignment.bottomRight,
            heightFactor: 1,
            child: _readingActions(),
          ),
        ),
      ],
    );
  }

  Future<void> _runConfirmedDownloadAction(
    BuildContext context, {
    required String dialogTitle,
    required String confirmMessage,
    required String staleScopeMessage,
    required String failureMessage,
    required String successMessage,
    required Future<void> Function() action,
    bool clearMultiSelect = false,
    bool trackEnqueuing = false,
    bool notifyBusyChange = false,
  }) async {
    if (!context.mounted) return;
    final hostGeneration = _hostGeneration;
    final detailGeneration = _detailGeneration;
    final detailOrigin = _detailHost;
    final actionSeq = ++_downloadActionSeq;
    if (notifyBusyChange) {
      setState(() {
        _downloadBusy = true;
      });
    } else {
      _downloadBusy = true;
    }
    try {
      final confirm = await confirmDialog(context, dialogTitle, confirmMessage);
      if (!mounted || !context.mounted) return;
      if (!confirm) return;
      if (!_isCurrentDetailScope(
        detailGeneration: detailGeneration,
        hostGeneration: hostGeneration,
        expectedHost: detailOrigin,
      )) {
        _showDetailFeedback(staleScopeMessage);
        return;
      }
      if (trackEnqueuing) {
        setState(() {
          _enqueuingDownload = true;
        });
      }
      try {
        await action();
      } catch (_) {
        if (mounted &&
            _isCurrentDetailScope(
              detailGeneration: detailGeneration,
              hostGeneration: hostGeneration,
              expectedHost: detailOrigin,
            )) {
          _showDetailFeedback(failureMessage);
        }
        return;
      }
      if (!mounted || !context.mounted) return;
      if (_isCurrentDetailScope(
        detailGeneration: detailGeneration,
        hostGeneration: hostGeneration,
        expectedHost: detailOrigin,
      )) {
        if (clearMultiSelect) {
          setState(() {
            _clearChapterMultiSelectState();
          });
        }
        unawaited(_refreshDownloadStatus(_detailFuture));
      }
      defaultToast(context, successMessage);
    } finally {
      if (actionSeq == _downloadActionSeq) {
        final shouldClearEnqueuing = trackEnqueuing && _enqueuingDownload;
        if (mounted && (notifyBusyChange || shouldClearEnqueuing)) {
          setState(() {
            _downloadBusy = false;
            if (shouldClearEnqueuing) {
              _enqueuingDownload = false;
            }
          });
        } else {
          _downloadBusy = false;
          if (shouldClearEnqueuing) {
            _enqueuingDownload = false;
          }
        }
      }
    }
  }

  Future<void> _handleDownloadAll(
    BuildContext context,
    site.ComicDetailResult detail,
    _ComicDownloadStatus status,
  ) async {
    if (_downloadBusy) return;
    if (!_ensureCurrentDetailOrigin()) return;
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
    await _runConfirmedDownloadAction(
      context,
      dialogTitle: '下载',
      confirmMessage: tip,
      staleScopeMessage: '分流已切换，已取消本次下载',
      failureMessage: '加入下载队列失败，请稍后重试',
      successMessage: '已加入下载队列',
      action: () => _pushToDownloads(targets),
      trackEnqueuing: true,
    );
  }

  Future<void> _handleDownloadSelected(
    BuildContext context,
    site.ComicDetailResult detail,
    _ComicDownloadStatus status,
  ) async {
    if (_downloadBusy) return;
    if (!_ensureCurrentDetailOrigin()) return;
    final selectedIds = Set<int>.of(_selectedChapterIds);
    if (selectedIds.isEmpty) return;
    final chapters = detail.chapters.comics;
    final targets = chapters
        .where(
          (c) =>
              selectedIds.contains(c.id) && !status.coveredIds.contains(c.id),
        )
        .map(_chapterComic)
        .toList();
    if (targets.isEmpty) {
      if (context.mounted) {
        defaultToast(context, '所选章节均已下载或在队列中');
      }
      return;
    }
    if (!context.mounted) return;
    final skippedCount = selectedIds.length - targets.length;
    final tip = skippedCount > 0
        ? '已选 ${selectedIds.length} 话中 $skippedCount 话已下载或在队列中，下载剩余 ${targets.length} 话吗？'
        : '下载已选中的 ${targets.length} 话吗？';
    await _runConfirmedDownloadAction(
      context,
      dialogTitle: '下载',
      confirmMessage: tip,
      staleScopeMessage: '分流已切换，已取消本次下载',
      failureMessage: '加入下载队列失败，请稍后重试',
      successMessage: '已加入下载队列',
      action: () => _pushToDownloads(targets),
      clearMultiSelect: true,
      trackEnqueuing: true,
    );
  }

  Future<void> _saveChapterProgress(int id, int initRank) async {
    final override = widget._saveChapterProgressForTest;
    if (override != null) {
      await override(id, initRank);
      return;
    }
    await methods.saveChapterProgress(id, initRank);
  }

  Future<void> _saveChapterProgressBatch(
    Iterable<int> ids,
    int initRank,
  ) async {
    final override = widget._saveChapterProgressBatchForTest;
    if (override != null) {
      await override(ids, initRank);
      return;
    }
    await methods.saveChapterProgressBatch(ids, initRank);
  }

  Future<void> _clearChapterHistoryById(int id) async {
    final override = widget._clearHistoryByIdForTest;
    if (override != null) {
      await override(id);
      return;
    }
    await methods.clearHistoryById(id);
  }

  Future<void> _clearChapterHistoryByIds(Iterable<int> ids) async {
    final override = widget._clearHistoryByIdsForTest;
    if (override != null) {
      await override(ids);
      return;
    }
    await methods.clearHistoryByIds(ids);
  }

  Future<void> _runChapterBulkProgressAction(
    BuildContext context, {
    required List<int> targetIds,
    required List<ComicSimple> chapters,
    required String busyLabel,
    required Future<void> Function(int chapterId) onChapter,
    Future<void> Function(List<int> chapterIds)? onBatch,
    required String successMessage,
    String? confirmTitle,
    String? confirmMessage,
    bool confirmDestructive = false,
    bool checkExpectedHost = true,
  }) async {
    assert(
      (confirmTitle == null) == (confirmMessage == null),
      'confirmTitle and confirmMessage must both be provided or both omitted',
    );
    final detailGeneration = _detailGeneration;
    final hostGeneration = _hostGeneration;
    final expectedHost = checkExpectedHost ? _detailHost : null;

    if (confirmTitle != null && confirmMessage != null) {
      if (!context.mounted) return;
      _chapterBulkActionConfirming = true;
      final bool confirm;
      try {
        confirm = await confirmDialog(
          context,
          confirmTitle,
          confirmMessage,
          isDestructive: confirmDestructive,
        );
      } finally {
        if (detailGeneration == _detailGeneration &&
            hostGeneration == _hostGeneration) {
          _chapterBulkActionConfirming = false;
        }
      }
      if (!confirm ||
          !mounted ||
          !_isCurrentDetailScope(
            detailGeneration: detailGeneration,
            hostGeneration: hostGeneration,
            expectedHost: expectedHost,
          )) {
        return;
      }
    }

    setState(() {
      _chapterBulkActionBusy = true;
      _chapterBulkActionLabel = busyLabel;
      _chapterBulkActionCompleted = 0;
      _chapterBulkActionTotal = targetIds.length;
    });
    try {
      if (onBatch != null) {
        if (!_isCurrentDetailScope(
          detailGeneration: detailGeneration,
          hostGeneration: hostGeneration,
          expectedHost: expectedHost,
        )) {
          return;
        }
        await onBatch(targetIds);
        if (mounted &&
            _isCurrentDetailScope(
              detailGeneration: detailGeneration,
              hostGeneration: hostGeneration,
              expectedHost: expectedHost,
            )) {
          setState(() {
            _chapterBulkActionCompleted = targetIds.length;
          });
        }
      } else {
        var completed = 0;
        for (final id in targetIds) {
          if (!_isCurrentDetailScope(
            detailGeneration: detailGeneration,
            hostGeneration: hostGeneration,
            expectedHost: expectedHost,
          )) {
            return;
          }
          await onChapter(id);
          completed++;
          if (mounted &&
              _isCurrentDetailScope(
                detailGeneration: detailGeneration,
                hostGeneration: hostGeneration,
                expectedHost: expectedHost,
              )) {
            setState(() {
              _chapterBulkActionCompleted = completed;
            });
          }
        }
      }
      if (!mounted ||
          !_isCurrentDetailScope(
            detailGeneration: detailGeneration,
            hostGeneration: hostGeneration,
            expectedHost: expectedHost,
          )) {
        return;
      }
      await _refreshSeriesProgress(chapters);
      if (!mounted ||
          !_isCurrentDetailScope(
            detailGeneration: detailGeneration,
            hostGeneration: hostGeneration,
            expectedHost: expectedHost,
          )) {
        return;
      }
      setState(() {
        _clearChapterMultiSelectState();
      });
      if (context.mounted) {
        defaultToast(context, successMessage);
      }
    } catch (_) {
      if (mounted &&
          _isCurrentDetailScope(
            detailGeneration: detailGeneration,
            hostGeneration: hostGeneration,
            expectedHost: expectedHost,
          )) {
        _showDetailFeedback('更新阅读状态失败，请稍后重试');
      }
    } finally {
      if (detailGeneration == _detailGeneration &&
          hostGeneration == _hostGeneration) {
        if (mounted) {
          setState(_resetChapterBulkActionState);
        } else {
          _resetChapterBulkActionState();
        }
      }
    }
  }

  Future<void> _handleMarkSelectedRead(
    BuildContext context,
    List<ComicSimple> chapters,
    _SeriesProgress progress,
  ) async {
    if (_chapterBulkActionBusy || _chapterBulkActionConfirming) return;
    final selectedIds = Set<int>.of(_selectedChapterIds);
    if (selectedIds.isEmpty) return;
    final targetIds = chapters
        .where(
          (chapter) =>
              selectedIds.contains(chapter.id) &&
              !progress.logs.containsKey(chapter.id),
        )
        .map((chapter) => chapter.id)
        .toList(growable: false);
    if (targetIds.isEmpty) {
      if (context.mounted) {
        defaultToast(context, '所选章节均已标记已读');
      }
      return;
    }
    await _runChapterBulkProgressAction(
      context,
      targetIds: targetIds,
      chapters: chapters,
      busyLabel: '标记已读',
      onChapter: (id) => _saveChapterProgress(id, 0),
      onBatch: widget._saveChapterProgressForTest == null
          ? (ids) => _saveChapterProgressBatch(ids, 0)
          : null,
      successMessage: '已标记 ${targetIds.length} 话为已读',
      checkExpectedHost: false,
    );
  }

  Future<void> _handleMarkSelectedUnread(
    BuildContext context,
    List<ComicSimple> chapters,
    _SeriesProgress progress,
  ) async {
    if (_chapterBulkActionBusy || _chapterBulkActionConfirming) return;
    final selectedIds = Set<int>.of(_selectedChapterIds);
    if (selectedIds.isEmpty) return;
    final targetIds = chapters
        .where(
          (chapter) =>
              selectedIds.contains(chapter.id) &&
              progress.logs.containsKey(chapter.id),
        )
        .map((chapter) => chapter.id)
        .toList(growable: false);
    if (targetIds.isEmpty) {
      if (context.mounted) {
        defaultToast(context, '所选章节均未读');
      }
      return;
    }
    await _runChapterBulkProgressAction(
      context,
      targetIds: targetIds,
      chapters: chapters,
      busyLabel: '标记未读',
      onChapter: _clearChapterHistoryById,
      onBatch: widget._clearHistoryByIdForTest == null
          ? _clearChapterHistoryByIds
          : null,
      successMessage: '已标记 ${targetIds.length} 话为未读',
      confirmTitle: '标记 ${targetIds.length} 话为未读',
      confirmMessage:
          '确定清除已选中的 ${targetIds.length} 话本地阅读历史与阅读进度吗？仅清除阅读记录，不会删除本地下载或收藏。',
      confirmDestructive: true,
    );
  }

  int? _minSelectedSourceIndex(List<ComicSimple> chapters) {
    if (_selectedChapterIds.isEmpty) return null;
    for (var i = 0; i < chapters.length; i++) {
      if (_selectedChapterIds.contains(chapters[i].id)) {
        return i;
      }
    }
    return null;
  }

  int _countPreviousUnreadChapters(
    List<ComicSimple> chapters,
    int minSelectedIndex,
    _SeriesProgress progress,
  ) {
    var count = 0;
    for (var i = 0; i < minSelectedIndex && i < chapters.length; i++) {
      if (!progress.logs.containsKey(chapters[i].id)) {
        count++;
      }
    }
    return count;
  }

  Future<void> _handleMarkPreviousRead(
    BuildContext context,
    List<ComicSimple> chapters,
    _SeriesProgress progress,
  ) async {
    if (_chapterBulkActionBusy || _chapterBulkActionConfirming) return;
    final minSelectedIndex = _minSelectedSourceIndex(chapters);
    if (minSelectedIndex == null || minSelectedIndex <= 0) return;
    final targetIds = <int>[];
    for (var i = 0; i < minSelectedIndex; i++) {
      final id = chapters[i].id;
      if (!progress.logs.containsKey(id)) {
        targetIds.add(id);
      }
    }
    if (targetIds.isEmpty) {
      if (context.mounted) {
        defaultToast(context, '此前章节均已标记已读');
      }
      return;
    }
    await _runChapterBulkProgressAction(
      context,
      targetIds: targetIds,
      chapters: chapters,
      busyLabel: '标记此前已读',
      onChapter: (id) => _saveChapterProgress(id, 0),
      onBatch: widget._saveChapterProgressForTest == null
          ? (ids) => _saveChapterProgressBatch(ids, 0)
          : null,
      successMessage: '已标记此前 ${targetIds.length} 话为已读',
      confirmTitle: '标记此前 ${targetIds.length} 话为已读',
      confirmMessage: '确定将此前的 ${targetIds.length} 话未读章节标记为已读吗？',
    );
  }

  List<int> _selectedDeletableDownloadIds(
    List<ComicSimple> chapters,
    _ComicDownloadStatus? status,
  ) {
    if (status == null || _selectedChapterIds.isEmpty) {
      return const <int>[];
    }
    return chapters
        .where(
          (chapter) =>
              _selectedChapterIds.contains(chapter.id) &&
              (status.completedIds.contains(chapter.id) ||
                  status.pendingIds.contains(chapter.id) ||
                  status.pausedIds.contains(chapter.id) ||
                  status.failedIds.contains(chapter.id)),
        )
        .map((chapter) => chapter.id)
        .toList(growable: false);
  }

  Future<void> _handleDeleteSelectedDownloads(
    BuildContext context,
    site.ComicDetailResult detail,
    _ComicDownloadStatus status,
  ) async {
    if (_downloadBusy ||
        _chapterBulkActionBusy ||
        _chapterBulkActionConfirming) {
      return;
    }
    final targetIds = _selectedDeletableDownloadIds(
      detail.chapters.comics,
      status,
    );
    if (targetIds.isEmpty) return;
    if (!context.mounted) return;
    await _runConfirmedDownloadAction(
      context,
      dialogTitle: '删除下载',
      confirmMessage: '确定删除已选中的 ${targetIds.length} 话本地下载吗？',
      staleScopeMessage: '分流已切换，已取消本次删除',
      failureMessage: '删除下载失败，请稍后重试',
      successMessage: '已删除 ${targetIds.length} 话下载',
      action: () => methods.deleteDownloadsByIds(targetIds),
      clearMultiSelect: true,
      notifyBusyChange: true,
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
          TextButton(onPressed: _reloadDetail, child: const Text('重新加载')),
        ],
      ),
    );
  }

  Widget _buildHeaderTitle() {
    return CcBuilder(
      (_) => ComicDetailSelectableTitle(ccConvert(widget.comicSimple.title)),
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
              resizeToDisplay: true,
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
              Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => BrowserScreen(
                    uploader: item.uploader,
                    uploaderOrigin: detailOrigin,
                  ),
                ),
              );
            }
          : null,
      onLongPress: () {
        confirmCopy(context, uploaderName);
      },
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.person_outline, size: 14, color: subColor),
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
        SliverToBoxAdapter(
          child: SizedBox(height: MediaQuery.paddingOf(context).bottom + 148),
        ),
      ],
    );
  }

  Widget _body() {
    return ContentBuilder<site.ComicDetailResult>(
      future: _detailFuture,
      refreshOnHostChange: false,
      onRefresh: () async {
        _reloadDetail();
      },
      loadingBuilder: _buildLoadingBody,
      successBuilder:
          (
            BuildContext context,
            AsyncSnapshot<site.ComicDetailResult> snapshot,
          ) {
            final detail = snapshot.requireData;
            final item = detail.info;
            final uploaderName = item.uploader.name.trim();
            final labels = site.filterVisibleComicLabels(item.comicInfo.labels);
            final tags = item
                .comicInfo
                .tags; // The parser already removes edit controls.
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
            final firstValidChapterIndex = chapters.indexWhere(
              (chapter) => chapter.id > 0,
            );
            final hasStandalonePreview = preview != null && chapters.isEmpty;
            final hasSeriesPreview = firstValidChapterIndex >= 0;
            final hasPreview = hasStandalonePreview || hasSeriesPreview;
            return RefreshIndicator(
              onRefresh: _refreshDetail,
              child: CustomScrollView(
                physics: const AlwaysScrollableScrollPhysics(),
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
                      jmId: _jmId,
                      reserveJmIdSlot: _jmIdLookupPending,
                      onCopyJmId: _jmId != null
                          ? () => unawaited(_copyJmId(_jmId!))
                          : null,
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
                      readingListStore: widget._readingListStoreForTest,
                    ),
                  ),
                  SliverToBoxAdapter(
                    key: ValueKey<String>('local-note-$generation'),
                    child: _ComicInfoLocalNoteCard(
                      comic: widget.comicSimple,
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
                        openingTileId: _openingPreviewId,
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
                      child: ComicDescriptionCard(
                        description: description,
                        margin: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                      ),
                    ),
                  SliverToBoxAdapter(
                    child: SizedBox(
                      height: MediaQuery.paddingOf(context).bottom + 148,
                    ),
                  ),
                ],
              ),
            );
          },
    );
  }

  Widget _directoryButton() {
    return FutureBuilder<site.ComicDetailResult>(
      future: _detailFuture,
      builder:
          (
            BuildContext context,
            AsyncSnapshot<site.ComicDetailResult> snapshot,
          ) {
            if (snapshot.connectionState != ConnectionState.done ||
                snapshot.hasError) {
              return const SizedBox.shrink();
            }
            final detail = snapshot.requireData;
            final chapters = detail.chapters.comics;
            if (chapters.isEmpty) {
              return const SizedBox.shrink();
            }
            final colorScheme = Theme.of(context).colorScheme;
            final isDark = Theme.of(context).brightness == Brightness.dark;
            final fab = SizedBox(
              width: 50,
              height: 50,
              child: FloatingActionButton(
                key: comicInfoDirectoryButtonKey,
                heroTag: 'comic_info_directory',
                tooltip: '目录',
                elevation: isDark ? 6 : 4,
                highlightElevation: 6,
                backgroundColor: colorScheme.surfaceContainerHigh,
                foregroundColor: colorScheme.onSurface,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                  side: BorderSide(
                    color: colorScheme.outlineVariant.withValues(
                      alpha: isDark ? 0.65 : 0.9,
                    ),
                    width: 0.9,
                  ),
                ),
                child: const Icon(Icons.format_list_bulleted),
                onPressed: () {
                  if (!mounted) return;
                  _openChaptersPopover(context, detail);
                },
              ),
            );
            return Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: SizedBox(
                key: _directoryButtonAnchorKey,
                width: 50,
                height: 50,
                child: AnimatedBuilder(
                  animation: _chapterSheetController,
                  child: fab,
                  builder: (BuildContext _, Widget? child) {
                    final t = _chapterSheetController.value;
                    final hideButton = _chapterSheetOpen && t >= 0.42;
                    final opacity =
                        (1.0 -
                                Curves.easeOut.transform(
                                  (t / 0.42).clamp(0.0, 1.0),
                                ))
                            .clamp(0.0, 1.0);
                    return IgnorePointer(
                      ignoring: _chapterSheetOpen,
                      child: Offstage(
                        offstage: hideButton,
                        child: Opacity(opacity: opacity, child: child),
                      ),
                    );
                  },
                ),
              ),
            );
          },
    );
  }

  Widget _readingActions() {
    return FutureBuilder<site.ComicDetailResult>(
      future: _detailFuture,
      builder:
          (
            BuildContext context,
            AsyncSnapshot<site.ComicDetailResult> detailSnap,
          ) {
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
                    reservedLeftWidth: 76,
                    onPrimaryPressed: () {
                      final series = chapters.map(_chapterComic).toList();
                      final targetIndex = hasResume && latest != null
                          ? latest.index.clamp(0, series.length - 1)
                          : 0;
                      final targetRank = hasResume && latest != null
                          ? latest.lastPage
                          : 0;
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
                  primaryLabel: hasProgress ? '继续第 ${position + 1} 页' : '开始阅读',
                  heroTag: hasProgress
                      ? 'comic_info_continue_read'
                      : 'comic_info_read',
                  reservedLeftWidth: 76,
                  onPrimaryPressed: () {
                    _openReader(
                      widget.comicSimple,
                      initRank: hasProgress ? position : 0,
                      comicInfo: detailInfo,
                      cachedTranslationStatus: detailInfo == null
                          ? _cachedTranslationStatus
                          : null,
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
      MaterialPageRoute(
        builder: (BuildContext context) {
          return const FavouriteScreen();
        },
      ),
    );
  }

  Future<void> _copyComicLink() async {
    final url = buildCanonicalWnacgComicUrl(
      widget.comicSimple.id,
      preferredHost: _detailHost,
    );
    if (url == null) return;
    var copied = false;
    try {
      await Clipboard.setData(ClipboardData(text: url));
      copied = true;
    } on PlatformException {
      // Clipboard unavailable.
    } on MissingPluginException {
      // Platform does not support clipboard.
    }
    if (!mounted) return;
    _showDetailFeedback(copied ? '已复制链接' : '无法复制链接');
  }

  Future<void> _openInWebView() async {
    final comicId = widget.comicSimple.id;
    if (comicId <= 0) return;
    final openForTest = widget._openInWebViewForTest;
    if (openForTest != null) {
      await openForTest(context, comicId, _detailHost);
      return;
    }
    await openOfficialComicWebView(
      context,
      comicId: comicId,
      title: widget.comicSimple.title,
      preferredHost: _detailHost,
    );
  }

  Future<void> _copyJmId(String jmId) async {
    final normalized = normalizeJmNumericId(jmId);
    if (normalized == null) return;
    final text = 'JM$normalized';
    var copied = false;
    try {
      await Clipboard.setData(ClipboardData(text: text));
      copied = true;
    } on PlatformException {
      // Clipboard unavailable.
    } on MissingPluginException {
      // Platform does not support clipboard.
    }
    if (!mounted) return;
    _showDetailFeedback(copied ? '已复制 $text' : '无法复制 JM 号');
  }

  Future<void> _loadCachedJmId() async {
    final comicId = widget.comicSimple.id;
    final generation = _jmIdGeneration;
    if (comicId <= 0) {
      if ((_jmId != null || _jmIdCacheLookupPending) && mounted) {
        setState(() {
          _jmId = null;
          _jmIdCacheLookupPending = false;
        });
      } else {
        _jmId = null;
        _jmIdCacheLookupPending = false;
      }
      return;
    }
    try {
      final cached = await loadCachedJmId(comicId);
      if (!mounted ||
          generation != _jmIdGeneration ||
          widget.comicSimple.id != comicId) {
        return;
      }
      if (cached != _jmId || _jmIdCacheLookupPending) {
        setState(() {
          _jmId = cached;
          _jmIdCacheLookupPending = false;
        });
      }
    } finally {
      if (generation == _jmIdGeneration &&
          widget.comicSimple.id == comicId &&
          _jmIdCacheLookupPending) {
        if (mounted) {
          setState(() {
            _jmIdCacheLookupPending = false;
          });
        } else {
          _jmIdCacheLookupPending = false;
        }
      }
    }
  }

  Future<void> _triggerJmIdLookupInBackground() async {
    final comicId = widget.comicSimple.id;
    final title = widget.comicSimple.title;
    final generation = _jmIdGeneration;
    if (comicId <= 0 || title.trim().isEmpty) return;
    if (_jmId == null && !_jmIdBackgroundLookupPending) {
      if (mounted) {
        setState(() {
          _jmIdBackgroundLookupPending = true;
        });
      } else {
        _jmIdBackgroundLookupPending = true;
      }
    }
    try {
      final resolved = await resolveJmIdForComicInBackground(
        comicId: comicId,
        title: title,
      );
      if (!mounted ||
          generation != _jmIdGeneration ||
          widget.comicSimple.id != comicId) {
        return;
      }
      final shouldUpdateJmId = resolved != null && resolved != _jmId;
      if (shouldUpdateJmId || _jmIdBackgroundLookupPending) {
        setState(() {
          if (shouldUpdateJmId) {
            _jmId = resolved;
          }
          _jmIdBackgroundLookupPending = false;
        });
      }
    } finally {
      if (generation == _jmIdGeneration &&
          widget.comicSimple.id == comicId &&
          _jmIdBackgroundLookupPending) {
        if (mounted) {
          setState(() {
            _jmIdBackgroundLookupPending = false;
          });
        } else {
          _jmIdBackgroundLookupPending = false;
        }
      }
    }
  }

  void _showDetailFeedback(String message, {Key? key, SnackBarAction? action}) {
    if (!mounted) return;
    if (_chapterSheetOpen) {
      final sheetMessenger = _chapterSheetMessenger.currentState;
      if (sheetMessenger != null) {
        sheetMessenger
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              key: key,
              content: Text(message),
              action: action,
              duration: const Duration(seconds: 2),
              persist: false,
            ),
          );
        return;
      }
    }
    if (_subscribedRoute?.isCurrent == false) return;
    _detailMessenger.currentState
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          key: key,
          content: Text(message),
          action: action,
          duration: const Duration(seconds: 2),
          persist: false,
        ),
      );
  }

  void _notifyStaleDetailSource() {
    _showDetailFeedback(
      '当前详情来自原分流，请重新加载或切回原分流',
      action: SnackBarAction(label: '重新加载', onPressed: _reloadDetail),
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

  String _favoriteErrorMessage(Object error, {required bool loadingFolders}) {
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
                : _favoriteErrorMessage(readbackError, loadingFolders: false),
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
        _showFavoriteFeedback('已提交，尚未确认是否加入该收藏夹', confirmed: false);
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
      builder:
          (
            BuildContext context,
            AsyncSnapshot<site.ComicDetailResult> snapshot,
          ) {
            if (snapshot.connectionState == ConnectionState.done &&
                !snapshot.hasError) {
              final colorScheme = Theme.of(context).colorScheme;
              final visualState = _resolveFavoriteVisualState();
              final reduceMotion = appShouldReduceMotion(context);
              // Choosing a folder (or reviewing a passive warning) is not a
              // network phase: retain the idle membership icon and tooltip while
              // the button remains locked by [onPressed] below.
              final busy =
                  _favouriting &&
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
                    backgroundColor = colorScheme.surfaceContainerHigh;
                    foregroundColor = colorScheme.onSurface;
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
                confirmed:
                    !busy &&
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
      cover: chapter.cover.isNotEmpty
          ? chapter.cover
          : widget.comicSimple.cover,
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
      _openReader(
        chapters.first,
        chapters: chapters,
        series: widget.comicSimple,
        seriesInfo: info,
      );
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

  Future<void> _pushToDownloads(List<ComicSimple> targets) {
    final override = widget._pushToDownloadsForTest;
    if (override != null) {
      return override(targets);
    }
    return methods.pushToDownloads(targets);
  }

  Future<void> _enqueueSingleChapterDownload(
    ComicSimple chapter, {
    required bool isRetry,
  }) async {
    if (_enqueuingChapterIds.contains(chapter.id)) return;
    if (!_ensureCurrentDetailOrigin()) return;
    final hostGeneration = _hostGeneration;
    final detailGeneration = _detailGeneration;
    final detailOrigin = _detailHost;
    final actionSeq = _downloadActionSeq;
    setState(() {
      _enqueuingChapterIds.add(chapter.id);
      _enqueuingChaptersRevision.value++;
    });
    try {
      await _pushToDownloads(<ComicSimple>[_chapterComic(chapter)]);
      if (!mounted) return;
      if (!_isCurrentDetailScope(
        detailGeneration: detailGeneration,
        hostGeneration: hostGeneration,
        expectedHost: detailOrigin,
      )) {
        return;
      }
      unawaited(_refreshDownloadStatus(_detailFuture));
      defaultToast(context, isRetry ? '已重新加入下载队列' : '已加入下载队列');
    } catch (_) {
      if (mounted &&
          _isCurrentDetailScope(
            detailGeneration: detailGeneration,
            hostGeneration: hostGeneration,
            expectedHost: detailOrigin,
          )) {
        _showDetailFeedback(isRetry ? '重试下载失败，请稍后重试' : '加入下载队列失败，请稍后重试');
      }
    } finally {
      if (actionSeq == _downloadActionSeq) {
        if (mounted) {
          setState(() {
            _enqueuingChapterIds.remove(chapter.id);
            _enqueuingChaptersRevision.value++;
          });
        } else {
          _enqueuingChapterIds.remove(chapter.id);
          _enqueuingChaptersRevision.value++;
        }
      }
    }
  }

  Future<void> _openPreview(
    site.ComicPreviewThumbnail thumbnail,
    ComicInfo info,
  ) async {
    if (_openingPreview) return;
    if (!_ensureCurrentDetailOrigin()) return;
    final hostGeneration = _hostGeneration;
    final detailGeneration = _detailGeneration;
    setState(() {
      _openingPreview = true;
      _openingPreviewId = thumbnail.photoId;
    });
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
      _openReader(
        widget.comicSimple,
        initRank: index,
        comicInfo: info,
        preloadedPages: pages,
      );
    } catch (_) {
      if (mounted &&
          hostGeneration == _hostGeneration &&
          detailGeneration == _detailGeneration &&
          _subscribedRoute?.isCurrent != false) {
        defaultToast(context, '暂无法打开预览对应的页面');
      }
    } finally {
      if (detailGeneration == _detailGeneration &&
          hostGeneration == _hostGeneration) {
        if (mounted) {
          setState(() {
            _openingPreview = false;
            _openingPreviewId = null;
          });
        } else {
          _openingPreview = false;
          _openingPreviewId = null;
        }
      }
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
    final detailGeneration = _detailGeneration;
    final hostGeneration = _hostGeneration;
    final initialCompleted =
        _downloadStatusNotifier.value?.completedIds.contains(comic.id) ?? false;
    // Reading history is recorded only when ComicReaderScreen actually mounts.
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (BuildContext context) {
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
            loadResult: () async {
              if (host_config.host != origin) {
                throw StateError('阅读入口属于原分流。');
              }
              if (preloadedPages != null) {
                return preloadedPages;
              }
              final isDownloaded =
                  mounted &&
                      detailGeneration == _detailGeneration &&
                      hostGeneration == _hostGeneration
                  ? (_downloadStatusNotifier.value?.completedIds.contains(
                          comic.id,
                        ) ??
                        initialCompleted)
                  : initialCompleted;
              if (isDownloaded) {
                try {
                  return await methods.offlineDownloadPages(comic.id);
                } on OfflineDownloadImageException {
                  if (context.mounted) {
                    defaultToast(context, '本地下载不可用，已切换在线加载');
                  }
                } on FileSystemException {
                  if (context.mounted) {
                    defaultToast(context, '本地下载不可用，已切换在线加载');
                  }
                } catch (_) {
                  if (context.mounted) {
                    defaultToast(context, '本地下载不可用，已切换在线加载');
                  }
                }
                if (host_config.host != origin) {
                  throw StateError('阅读入口属于原分流。');
                }
              }
              return methods.comicPages(comic.id);
            },
          );
        },
      ),
    );
    // Fire-and-forget: never block entering the reader.
    unawaited(_triggerJmIdLookupInBackground());
  }

  void _clearChapterMultiSelectState() {
    _chapterMultiSelectMode = false;
    _selectedChapterIds.clear();
  }

  void _onChapterSheetStatusChanged(AnimationStatus status) {
    if (!mounted) return;
    if (status == AnimationStatus.dismissed) {
      if (_chapterSheetOpen || _chapterSheetDetail != null) {
        setState(() {
          _chapterSheetOpen = false;
          _chapterSheetDetail = null;
          _navigatingFromChapterSheet = false;
          _clearChapterMultiSelectState();
        });
      }
    } else if (status == AnimationStatus.completed) {
      setState(() {});
    }
  }

  void _resetChapterSheetState() {
    _chapterSheetController.stop();
    _chapterSheetController.value = 0.0;
    _chapterSheetOpen = false;
    _chapterSheetDetail = null;
    _navigatingFromChapterSheet = false;
    _chapterAnchorRect = null;
    _chapterSortDescending = false;
    _chapterFilter = _ChapterSheetFilter.all;
    _clearChapterMultiSelectState();
  }

  List<({int sourceIndex, ComicSimple chapter})> _buildVisibleChapterEntries(
    List<ComicSimple> chapters,
    _SeriesProgress progress,
    _ComicDownloadStatus? downloadStatus,
  ) {
    final entries = <({int sourceIndex, ComicSimple chapter})>[];
    final count = chapters.length;
    for (var i = 0; i < count; i++) {
      final sourceIndex = _chapterSortDescending ? count - 1 - i : i;
      final chapter = chapters[sourceIndex];
      final include = switch (_chapterFilter) {
        _ChapterSheetFilter.all => true,
        _ChapterSheetFilter.unread => !progress.logs.containsKey(chapter.id),
        _ChapterSheetFilter.downloaded =>
          downloadStatus?.completedIds.contains(chapter.id) ?? false,
      };
      if (include) {
        entries.add((sourceIndex: sourceIndex, chapter: chapter));
      }
    }
    return entries;
  }

  void _scrollToChapterSourceIndex(
    int sourceIndex,
    List<ComicSimple> chapters, {
    required bool animate,
  }) {
    if (!mounted ||
        !_chapterSheetOpen ||
        !_chapterScrollController.hasClients) {
      return;
    }
    final visibleEntries = _buildVisibleChapterEntries(
      chapters,
      _seriesProgressNotifier.value,
      _downloadStatusNotifier.value,
    );
    final displayIndex = visibleEntries.indexWhere(
      (entry) => entry.sourceIndex == sourceIndex,
    );
    if (displayIndex < 0) return;

    final position = _chapterScrollController.position;
    if (position.maxScrollExtent <= 0.0) return;
    final largeText = MediaQuery.textScalerOf(context).scale(1.0) >= 1.35;
    final estimatedExtent = largeText ? 86.0 : 62.0;
    final double rawTarget;
    if (displayIndex == 0) {
      rawTarget = position.minScrollExtent;
    } else if (displayIndex >= visibleEntries.length - 1) {
      rawTarget = position.maxScrollExtent;
    } else {
      rawTarget =
          displayIndex * estimatedExtent - position.viewportDimension * 0.35;
    }
    final targetOffset = rawTarget.clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );

    if (animate && !appShouldReduceMotion(context)) {
      unawaited(
        _chapterScrollController
            .animateTo(
              targetOffset,
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOutCubic,
            )
            .whenComplete(() {
              _refineScrollToChapter(displayIndex, visibleEntries.length);
            }),
      );
    } else {
      _chapterScrollController.jumpTo(targetOffset);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _refineScrollToChapter(displayIndex, visibleEntries.length);
      });
    }
  }

  void _refineScrollToChapter(int displayIndex, int totalVisible) {
    if (!mounted ||
        !_chapterSheetOpen ||
        !_chapterScrollController.hasClients) {
      return;
    }
    if (_chapterScrollController.position.maxScrollExtent <= 0.0) {
      return;
    }
    final rowContext = _latestChapterRowKey.currentContext;
    if (rowContext != null) {
      unawaited(
        Scrollable.ensureVisible(
          rowContext,
          alignment: 0.35,
          duration: Duration.zero,
        ),
      );
      return;
    }
    if (displayIndex >= totalVisible - 1) {
      final pos = _chapterScrollController.position;
      if (pos.pixels < pos.maxScrollExtent) {
        _chapterScrollController.jumpTo(pos.maxScrollExtent);
      }
    }
  }

  void _jumpToLastReadChapter(List<ComicSimple> chapters) {
    final latest = _seriesProgressNotifier.value.latest;
    if (latest == null) return;
    final visibleEntries = _buildVisibleChapterEntries(
      chapters,
      _seriesProgressNotifier.value,
      _downloadStatusNotifier.value,
    );
    final isVisible = visibleEntries.any(
      (entry) => entry.sourceIndex == latest.index,
    );
    final shouldAnimate = !appShouldReduceMotion(context);
    if (!isVisible && _chapterFilter != _ChapterSheetFilter.all) {
      setState(() {
        _chapterFilter = _ChapterSheetFilter.all;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _scrollToChapterSourceIndex(
          latest.index,
          chapters,
          animate: shouldAnimate,
        );
      });
      return;
    }
    _scrollToChapterSourceIndex(latest.index, chapters, animate: shouldAnimate);
  }

  Rect? _measureDirectoryAnchorRect() {
    final stackBox =
        _overlayStackKey.currentContext?.findRenderObject() as RenderBox?;
    final buttonBox =
        _directoryButtonAnchorKey.currentContext?.findRenderObject()
            as RenderBox?;
    if (stackBox == null ||
        buttonBox == null ||
        !stackBox.attached ||
        !buttonBox.attached) {
      return null;
    }
    final topLeft = buttonBox.localToGlobal(Offset.zero, ancestor: stackBox);
    return topLeft & buttonBox.size;
  }

  void _openChaptersPopover(
    BuildContext context,
    site.ComicDetailResult detail,
  ) {
    if (!mounted || _chapterSheetOpen) return;
    final reduceMotion = appShouldReduceMotion(context);
    _chapterAnchorRect = _measureDirectoryAnchorRect();
    _navigatingFromChapterSheet = false;
    _clearChapterMultiSelectState();
    setState(() {
      _chapterSheetDetail = detail;
      _chapterSheetOpen = true;
    });
    if (reduceMotion) {
      _chapterSheetController.value = 1.0;
    } else {
      _chapterSheetController.forward(from: 0.0);
    }
    if (detail.chapters.comics.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_chapterSheetOpen) return;
        final latest = _seriesProgressNotifier.value.latest;
        if (latest != null) {
          _scrollToChapterSourceIndex(
            latest.index,
            detail.chapters.comics,
            animate: false,
          );
        }
      });
    }
  }

  void _closeChaptersPopover({bool immediate = false}) {
    if (!mounted || !_chapterSheetOpen) return;
    final reduceMotion = immediate || appShouldReduceMotion(context);
    if (reduceMotion) {
      _chapterSheetController.stop();
      _chapterSheetController.value = 0.0;
      setState(() {
        _chapterSheetOpen = false;
        _chapterSheetDetail = null;
        _navigatingFromChapterSheet = false;
        _clearChapterMultiSelectState();
      });
      return;
    }
    _clearChapterMultiSelectState();
    _chapterSheetController.reverse();
  }

  Widget _buildAnchoredChapterPopover(
    BuildContext outerContext,
    site.ComicDetailResult detail,
  ) {
    final chapters = detail.chapters.comics;
    final reduceMotion = appShouldReduceMotion(outerContext);
    final theme = Theme.of(outerContext);
    final colorScheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final padding = MediaQuery.paddingOf(outerContext);
    final hasResume = _seriesProgressNotifier.value.latest != null;

    final cardBg = isDark
        ? colorScheme.surfaceContainerHigh
        : colorScheme.surface;
    final borderColor = colorScheme.outlineVariant.withValues(
      alpha: isDark ? 0.42 : 0.58,
    );

    Widget buildCardContent({required bool compactHeight}) {
      return ListenableBuilder(
        listenable: Listenable.merge(<Listenable>[
          _seriesProgressNotifier,
          _downloadStatusNotifier,
        ]),
        builder: (BuildContext context, _) {
          final progress = _seriesProgressNotifier.value;
          final downloadStatus = _downloadStatusNotifier.value;
          final visibleEntries = _buildVisibleChapterEntries(
            chapters,
            progress,
            downloadStatus,
          );
          return Column(
            key: _chapterCardContentKey,
            mainAxisSize: MainAxisSize.max,
            children: [
              _buildChaptersDialogHeader(
                outerContext: outerContext,
                detail: detail,
                chapters: chapters,
                visibleCount: visibleEntries.length,
                compactHeight: compactHeight,
              ),
              if (chapters.isNotEmpty)
                _buildChapterSheetToolbar(
                  outerContext: outerContext,
                  compactHeight: compactHeight,
                ),
              Divider(
                height: 1,
                thickness: 0.6,
                indent: 18,
                endIndent: 18,
                color: colorScheme.outlineVariant.withValues(
                  alpha: isDark ? 0.30 : 0.45,
                ),
              ),
              if (chapters.isEmpty)
                Expanded(
                  child: SingleChildScrollView(
                    child: _buildEmptyChaptersState(colorScheme),
                  ),
                )
              else if (visibleEntries.isEmpty)
                Expanded(
                  child: SingleChildScrollView(
                    child: _buildEmptyFilteredChaptersState(colorScheme),
                  ),
                )
              else
                Expanded(
                  child: ListView.separated(
                    controller: _chapterScrollController,
                    padding: const EdgeInsets.fromLTRB(10, 6, 10, 10),
                    itemCount: visibleEntries.length,
                    addAutomaticKeepAlives: false,
                    separatorBuilder: (_, index) => Divider(
                      height: 1,
                      thickness: 0.55,
                      indent: 54,
                      endIndent: 14,
                      color: colorScheme.outlineVariant.withValues(
                        alpha: isDark ? 0.22 : 0.34,
                      ),
                    ),
                    itemBuilder: (BuildContext _, int index) {
                      final entry = visibleEntries[index];
                      return _buildChapterTile(
                        chapters: chapters,
                        sourceIndex: entry.sourceIndex,
                        seriesInfo: detail.info.comicInfo,
                      );
                    },
                  ),
                ),
              if (_chapterMultiSelectMode && chapters.isNotEmpty)
                _buildChapterSelectionBar(
                  outerContext: outerContext,
                  detail: detail,
                  visibleEntries: visibleEntries,
                  progress: progress,
                  downloadStatus: downloadStatus,
                ),
            ],
          );
        },
      );
    }

    return ScaffoldMessenger(
      key: _chapterSheetMessenger,
      child: Scaffold(
        backgroundColor: Colors.transparent,
        resizeToAvoidBottomInset: false,
        body: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            final stackW = constraints.maxWidth;
            final stackH = constraints.maxHeight;
            final double targetLeft = stackW >= 252.0
                ? 16.0
                : (stackW * 0.04).clamp(0.0, 16.0);
            final double maxAvailableWidth = math.max(
              0.0,
              stackW - targetLeft * 2,
            );
            final double targetWidth = math.min(440.0, maxAvailableWidth);

            final fallbackAnchor = Rect.fromLTWH(
              math.min(20.0, targetLeft),
              math.max(
                padding.top,
                stackH - (padding.bottom + 33.0 + 50.0 + 10.0 + 50.0),
              ),
              math.min(50.0, targetWidth),
              math.min(
                50.0,
                math.max(0.0, stackH - padding.top - padding.bottom),
              ),
            );
            final anchor = _chapterAnchorRect ?? fallbackAnchor;

            final double topInset = padding.top + 8.0;
            final double bottomInset = padding.bottom + 8.0;
            final double usableHeight = math.max(
              0.0,
              stackH - topInset - bottomInset,
            );
            final bool isCompactViewport =
                stackH < padding.top + padding.bottom + 320.0;
            final double anchorBottom;
            final double maxHeight;
            if (isCompactViewport) {
              anchorBottom = bottomInset;
              maxHeight = usableHeight;
            } else {
              final double maxBottom = math.max(bottomInset, stackH * 0.5);
              final double minBottom = math.min(
                padding.bottom + 84.0,
                maxBottom,
              );
              anchorBottom = (stackH - anchor.bottom).clamp(
                minBottom,
                maxBottom,
              );
              final double rawAvailableAbove = math.max(
                0.0,
                stackH - topInset - anchorBottom,
              );
              maxHeight = math.min(rawAvailableAbove, stackH * 0.63);
            }

            final double minCardHeight = math.min(120.0, maxHeight);
            final double headerEstimate =
                (hasResume ? 172.0 : 128.0) +
                (_chapterMultiSelectMode ? 96.0 : 0.0);
            final double estimatedHeight =
                (chapters.isEmpty
                        ? 216.0
                        : headerEstimate + chapters.length * 68.0 + 20.0)
                    .clamp(minCardHeight, maxHeight);
            final double targetHeight = estimatedHeight;
            final cardContent = buildCardContent(
              compactHeight: maxHeight < 210.0,
            );

            return AnimatedBuilder(
              animation: _chapterSheetController,
              builder: (BuildContext _, Widget? child) {
                final rawT = _chapterSheetController.value;
                final t = reduceMotion ? 1.0 : _chapterSheetCurve.value;
                final settled = rawT >= 0.999 || reduceMotion;

                final barrierAlpha = (isDark ? 0.56 : 0.36) * t;
                final radius = lerpDouble(16.0, 22.0, t)!;
                final double clampedAnchorLeft = anchor.left.clamp(
                  0.0,
                  math.max(0.0, stackW - targetWidth),
                );
                final left = lerpDouble(clampedAnchorLeft, targetLeft, t)!;
                final width = lerpDouble(
                  math.min(anchor.width, targetWidth),
                  targetWidth,
                  t,
                )!;
                final height = lerpDouble(
                  math.min(anchor.height, targetHeight),
                  targetHeight,
                  t,
                )!;
                final contentOpacity = settled
                    ? 1.0
                    : Curves.easeOut.transform(
                        ((t - 0.14) / 0.52).clamp(0.0, 1.0),
                      );
                final buttonIconOpacity = settled
                    ? 0.0
                    : (1.0 - (t / 0.30).clamp(0.0, 1.0));

                final cardDecoration = BoxDecoration(
                  color: Color.lerp(
                    colorScheme.surfaceContainerHigh,
                    cardBg,
                    t,
                  ),
                  borderRadius: BorderRadius.circular(radius),
                  border: Border.all(
                    color: borderColor.withValues(
                      alpha: borderColor.a * (0.6 + 0.4 * t),
                    ),
                    width: 0.9,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(
                        alpha: (isDark ? 0.44 : 0.14) * (0.3 + 0.7 * t),
                      ),
                      blurRadius: lerpDouble(10.0, 32.0, t)!,
                      offset: Offset(0, lerpDouble(4.0, 14.0, t)!),
                    ),
                    BoxShadow(
                      color: Colors.black.withValues(
                        alpha: (isDark ? 0.22 : 0.05) * t,
                      ),
                      blurRadius: 10,
                      offset: const Offset(0, 3),
                    ),
                  ],
                );

                return Stack(
                  fit: StackFit.expand,
                  children: [
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: _closeChaptersPopover,
                      child: ColoredBox(
                        color: Colors.black.withValues(alpha: barrierAlpha),
                      ),
                    ),
                    Positioned(
                      left: left,
                      bottom: anchorBottom,
                      width: width,
                      height: height,
                      child: Container(
                        decoration: cardDecoration,
                        child: Material(
                          key: comicInfoChapterSheetKey,
                          color: Colors.transparent,
                          borderRadius: BorderRadius.circular(radius),
                          clipBehavior: Clip.antiAlias,
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              OverflowBox(
                                alignment: Alignment.bottomLeft,
                                minWidth: targetWidth,
                                maxWidth: targetWidth,
                                minHeight: targetHeight,
                                maxHeight: targetHeight,
                                child: Opacity(
                                  opacity: contentOpacity,
                                  child: IgnorePointer(
                                    ignoring: !settled,
                                    child: cardContent,
                                  ),
                                ),
                              ),
                              if (buttonIconOpacity > 0.01)
                                Positioned(
                                  left: 0,
                                  bottom: 0,
                                  width: math.min(anchor.width, width),
                                  height: math.min(anchor.height, height),
                                  child: IgnorePointer(
                                    child: Opacity(
                                      opacity: buttonIconOpacity,
                                      child: Center(
                                        child: Icon(
                                          Icons.format_list_bulleted,
                                          color: colorScheme.onSurface,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                );
              },
            );
          },
        ),
      ),
    );
  }

  Widget _buildChaptersDialogHeader({
    required BuildContext outerContext,
    required site.ComicDetailResult detail,
    required List<ComicSimple> chapters,
    required int visibleCount,
    required bool compactHeight,
  }) {
    final theme = Theme.of(outerContext);
    final colorScheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final largeText = MediaQuery.textScalerOf(outerContext).scale(1.0) >= 1.35;
    final isFiltered = _chapterFilter != _ChapterSheetFilter.all;
    final countLabel = chapters.isEmpty
        ? '单本'
        : (isFiltered
              ? '$visibleCount/${chapters.length} 话'
              : '${chapters.length} 话');

    Widget buildDownloadAllAction() {
      return ValueListenableBuilder<_ComicDownloadStatus?>(
        valueListenable: _downloadStatusNotifier,
        builder: (BuildContext _, _ComicDownloadStatus? status, _) {
          if (status == null || chapters.isEmpty) {
            return const SizedBox.shrink();
          }
          if (status.isAllCovered) {
            return Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: colorScheme.secondaryContainer.withValues(
                  alpha: isDark ? 0.55 : 0.8,
                ),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    status.isAllCompleted
                        ? Icons.check_circle_outline_rounded
                        : Icons.schedule_rounded,
                    size: 13,
                    color: colorScheme.onSecondaryContainer,
                  ),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      status.isAllCompleted ? '已全本下载' : '已在下载队列',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w500,
                        color: colorScheme.onSecondaryContainer,
                      ),
                    ),
                  ),
                ],
              ),
            );
          }
          return TextButton.icon(
            key: comicInfoChapterSheetDownloadAllKey,
            onPressed: _enqueuingDownload
                ? null
                : () {
                    _closeChaptersPopover(immediate: true);
                    unawaited(_handleDownloadAll(outerContext, detail, status));
                  },
            icon: const Icon(Icons.download_outlined, size: 15),
            label: const Text('下载全部'),
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              foregroundColor: colorScheme.primary,
              backgroundColor: colorScheme.primary.withValues(
                alpha: isDark ? 0.14 : 0.08,
              ),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              shape: const StadiumBorder(),
              textStyle: theme.textTheme.labelLarge?.copyWith(
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          );
        },
      );
    }

    return Padding(
      padding: EdgeInsets.fromLTRB(
        16,
        compactHeight ? 4 : 8,
        4,
        compactHeight ? 4 : 8,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      '章节',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.2,
                        color: colorScheme.onSurface,
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7.5,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: colorScheme.primaryContainer.withValues(
                          alpha: isDark ? 0.44 : 0.62,
                        ),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        countLabel,
                        maxLines: 1,
                        softWrap: false,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: colorScheme.onPrimaryContainer,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (!largeText) ...[
                const SizedBox(width: 4),
                buildDownloadAllAction(),
              ],
              Tooltip(
                message: '关闭',
                child: Semantics(
                  button: true,
                  label: '关闭',
                  child: InkWell(
                    key: comicInfoChapterSheetCloseKey,
                    customBorder: const CircleBorder(),
                    onTap: _closeChaptersPopover,
                    child: SizedBox(
                      width: 48,
                      height: 48,
                      child: Center(
                        child: Container(
                          width: 32,
                          height: 32,
                          decoration: BoxDecoration(
                            color: colorScheme.surfaceContainerHighest
                                .withValues(alpha: isDark ? 0.56 : 0.72),
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            Icons.close_rounded,
                            size: 18,
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          ValueListenableBuilder<_SeriesProgress>(
            valueListenable: _seriesProgressNotifier,
            builder: (BuildContext _, _SeriesProgress progress, _) {
              final latest = progress.latest;
              if (latest == null) return const SizedBox.shrink();
              final resumeText = latest.lastPage > 0
                  ? '上次读到：第 ${latest.index + 1} 章 · 第 ${latest.lastPage + 1} 页'
                  : '上次读到：第 ${latest.index + 1} 章';
              return Padding(
                padding: EdgeInsets.only(top: compactHeight ? 2 : 4, right: 12),
                child: Material(
                  color: colorScheme.primary.withValues(
                    alpha: isDark ? 0.14 : 0.08,
                  ),
                  borderRadius: BorderRadius.circular(10),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    key: comicInfoChapterSheetResumeKey,
                    onTap: () => _jumpToLastReadChapter(chapters),
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: compactHeight ? 5 : 7,
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.my_location_rounded,
                            size: 15,
                            color: colorScheme.primary,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              resumeText,
                              maxLines: largeText ? 2 : 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                color: colorScheme.primary,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          Icon(
                            Icons.chevron_right_rounded,
                            size: 16,
                            color: colorScheme.primary,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
          if (largeText) ...[
            const SizedBox(height: 6),
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: buildDownloadAllAction(),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildChapterSheetToolbar({
    required BuildContext outerContext,
    required bool compactHeight,
  }) {
    final theme = Theme.of(outerContext);
    final colorScheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    Widget buildChip({
      required Key key,
      required String label,
      required bool selected,
      required VoidCallback onTap,
      IconData? icon,
    }) {
      final bgColor = selected
          ? colorScheme.primaryContainer
          : colorScheme.surfaceContainerHighest.withValues(
              alpha: isDark ? 0.45 : 0.65,
            );
      final fgColor = selected
          ? colorScheme.onPrimaryContainer
          : colorScheme.onSurfaceVariant;
      return Material(
        color: bgColor,
        borderRadius: BorderRadius.circular(999),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: key,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (icon != null) ...[
                  Icon(icon, size: 14, color: fgColor),
                  const SizedBox(width: 4),
                ],
                Text(
                  label,
                  maxLines: 1,
                  softWrap: false,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                    color: fgColor,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: EdgeInsets.fromLTRB(16, 0, 16, compactHeight ? 4 : 8),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Wrap(
          spacing: 6,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            buildChip(
              key: comicInfoChapterSheetSortKey,
              label: _chapterSortDescending ? '倒序' : '正序',
              icon: _chapterSortDescending
                  ? Icons.arrow_downward_rounded
                  : Icons.arrow_upward_rounded,
              selected: _chapterSortDescending,
              onTap: () {
                setState(() {
                  _chapterSortDescending = !_chapterSortDescending;
                });
              },
            ),
            buildChip(
              key: comicInfoChapterSheetFilterAllKey,
              label: '全部',
              selected: _chapterFilter == _ChapterSheetFilter.all,
              onTap: () {
                if (_chapterFilter == _ChapterSheetFilter.all) return;
                setState(() {
                  _chapterFilter = _ChapterSheetFilter.all;
                });
              },
            ),
            buildChip(
              key: comicInfoChapterSheetFilterUnreadKey,
              label: '未读',
              selected: _chapterFilter == _ChapterSheetFilter.unread,
              onTap: () {
                if (_chapterFilter == _ChapterSheetFilter.unread) return;
                setState(() {
                  _chapterFilter = _ChapterSheetFilter.unread;
                });
              },
            ),
            buildChip(
              key: comicInfoChapterSheetFilterDownloadedKey,
              label: '已下载',
              selected: _chapterFilter == _ChapterSheetFilter.downloaded,
              onTap: () {
                if (_chapterFilter == _ChapterSheetFilter.downloaded) return;
                setState(() {
                  _chapterFilter = _ChapterSheetFilter.downloaded;
                });
              },
            ),
            buildChip(
              key: comicInfoChapterSheetSelectToggleKey,
              label: _chapterMultiSelectMode ? '完成' : '多选',
              icon: _chapterMultiSelectMode
                  ? Icons.check_rounded
                  : Icons.checklist_rounded,
              selected: _chapterMultiSelectMode,
              onTap: () {
                setState(() {
                  if (_chapterMultiSelectMode) {
                    _clearChapterMultiSelectState();
                  } else {
                    _chapterMultiSelectMode = true;
                  }
                });
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyFilteredChaptersState(ColorScheme colorScheme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 24, 24, 28),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.7),
              shape: BoxShape.circle,
            ),
            child: Icon(
              Icons.filter_list_off_rounded,
              size: 24,
              color: colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 10),
          Text(
            '当前筛选下暂无章节',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 13.5,
              color: colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 10),
          TextButton(
            key: comicInfoChapterSheetResetFiltersKey,
            onPressed: () {
              setState(() {
                _chapterFilter = _ChapterSheetFilter.all;
              });
            },
            child: const Text('重置筛选'),
          ),
        ],
      ),
    );
  }

  Widget _buildChapterSelectionBar({
    required BuildContext outerContext,
    required site.ComicDetailResult detail,
    required List<({int sourceIndex, ComicSimple chapter})> visibleEntries,
    required _SeriesProgress progress,
    required _ComicDownloadStatus? downloadStatus,
  }) {
    final theme = Theme.of(outerContext);
    final colorScheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final chapters = detail.chapters.comics;
    final selectedCount = _selectedChapterIds.length;
    final hasSelectedUnread = _selectedChapterIds.any(
      (id) => !progress.logs.containsKey(id),
    );
    final hasSelectedRead = _selectedChapterIds.any(
      (id) => progress.logs.containsKey(id),
    );
    final minSelectedIndex = _minSelectedSourceIndex(chapters);
    final previousUnreadCount = minSelectedIndex == null
        ? 0
        : _countPreviousUnreadChapters(chapters, minSelectedIndex, progress);
    final deletableIds = _selectedDeletableDownloadIds(
      chapters,
      downloadStatus,
    );
    final canMarkRead =
        selectedCount > 0 && hasSelectedUnread && !_chapterBulkActionBusy;
    final canMarkUnread =
        selectedCount > 0 && hasSelectedRead && !_chapterBulkActionBusy;
    final canMarkPreviousRead =
        previousUnreadCount > 0 && !_chapterBulkActionBusy;
    final canDownload =
        selectedCount > 0 &&
        downloadStatus != null &&
        !_enqueuingDownload &&
        !_downloadBusy &&
        !_chapterBulkActionBusy;
    final canDeleteDownloads =
        deletableIds.isNotEmpty &&
        downloadStatus != null &&
        !_enqueuingDownload &&
        !_downloadBusy &&
        !_chapterBulkActionBusy;

    ButtonStyle pillStyle({
      required bool enabled,
      required Color bg,
      required Color fg,
    }) {
      return TextButton.styleFrom(
        visualDensity: VisualDensity.compact,
        foregroundColor: fg,
        backgroundColor: enabled ? bg : colorScheme.surfaceContainerHighest,
        disabledForegroundColor: colorScheme.onSurfaceVariant,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        shape: const StadiumBorder(),
      );
    }

    return Container(
      key: comicInfoChapterSheetSelectionBarKey,
      width: double.infinity,
      decoration: BoxDecoration(
        color: isDark
            ? colorScheme.surfaceContainerHighest.withValues(alpha: 0.45)
            : colorScheme.surfaceContainerLow,
        border: Border(
          top: BorderSide(
            color: colorScheme.outlineVariant.withValues(
              alpha: isDark ? 0.30 : 0.45,
            ),
            width: 0.6,
          ),
        ),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 6,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            alignment: WrapAlignment.spaceBetween,
            children: [
              Text(
                '已选 $selectedCount 话',
                maxLines: 1,
                softWrap: false,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: colorScheme.onSurface,
                ),
              ),
              Wrap(
                spacing: 4,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  TextButton(
                    key: comicInfoChapterSheetSelectAllVisibleKey,
                    onPressed: visibleEntries.isEmpty || _chapterBulkActionBusy
                        ? null
                        : () {
                            setState(() {
                              for (final entry in visibleEntries) {
                                _selectedChapterIds.add(entry.chapter.id);
                              }
                            });
                          },
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    child: const Text('全选当前'),
                  ),
                  TextButton(
                    key: comicInfoChapterSheetClearSelectionKey,
                    onPressed: selectedCount == 0 || _chapterBulkActionBusy
                        ? null
                        : () {
                            setState(() {
                              _selectedChapterIds.clear();
                            });
                          },
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    child: const Text('清空'),
                  ),
                ],
              ),
            ],
          ),
          if (_chapterBulkActionBusy) ...[
            const SizedBox(height: 6),
            Column(
              key: comicInfoChapterSheetBulkProgressKey,
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: colorScheme.primary,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '正在${_chapterBulkActionLabel ?? '更新'} ($_chapterBulkActionCompleted/$_chapterBulkActionTotal)…',
                        key: comicInfoChapterSheetBulkProgressLabelKey,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                ClipRRect(
                  borderRadius: BorderRadius.circular(999),
                  child: LinearProgressIndicator(
                    key: comicInfoChapterSheetBulkProgressBarKey,
                    minHeight: 4,
                    value: _chapterBulkActionTotal > 0
                        ? (_chapterBulkActionCompleted /
                                  _chapterBulkActionTotal)
                              .clamp(0.0, 1.0)
                        : null,
                    backgroundColor: colorScheme.surfaceContainerHighest,
                    valueColor: AlwaysStoppedAnimation<Color>(
                      colorScheme.primary,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
          ] else
            const SizedBox(height: 4),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              TextButton.icon(
                key: comicInfoChapterSheetMarkReadKey,
                onPressed: canMarkRead
                    ? () => unawaited(
                        _handleMarkSelectedRead(
                          outerContext,
                          chapters,
                          progress,
                        ),
                      )
                    : null,
                icon: const Icon(Icons.done_all_rounded, size: 15),
                label: const Text('标记已读'),
                style: pillStyle(
                  enabled: canMarkRead,
                  bg: colorScheme.secondaryContainer,
                  fg: colorScheme.onSecondaryContainer,
                ),
              ),
              TextButton.icon(
                key: comicInfoChapterSheetMarkUnreadKey,
                onPressed: canMarkUnread
                    ? () => unawaited(
                        _handleMarkSelectedUnread(
                          outerContext,
                          chapters,
                          progress,
                        ),
                      )
                    : null,
                icon: const Icon(Icons.remove_done_rounded, size: 15),
                label: const Text('标记未读'),
                style: pillStyle(
                  enabled: canMarkUnread,
                  bg: colorScheme.secondaryContainer,
                  fg: colorScheme.onSecondaryContainer,
                ),
              ),
              TextButton.icon(
                key: comicInfoChapterSheetMarkPreviousReadKey,
                onPressed: canMarkPreviousRead
                    ? () => unawaited(
                        _handleMarkPreviousRead(
                          outerContext,
                          chapters,
                          progress,
                        ),
                      )
                    : null,
                icon: const Icon(Icons.vertical_align_top_rounded, size: 15),
                label: const Text('标记此前已读'),
                style: pillStyle(
                  enabled: canMarkPreviousRead,
                  bg: colorScheme.secondaryContainer,
                  fg: colorScheme.onSecondaryContainer,
                ),
              ),
              TextButton.icon(
                key: comicInfoChapterSheetDownloadSelectedKey,
                onPressed: canDownload
                    ? () => unawaited(
                        _handleDownloadSelected(
                          outerContext,
                          detail,
                          downloadStatus,
                        ),
                      )
                    : null,
                icon: const Icon(Icons.download_outlined, size: 15),
                label: const Text('下载所选'),
                style: pillStyle(
                  enabled: canDownload,
                  bg: colorScheme.primary,
                  fg: colorScheme.onPrimary,
                ),
              ),
              TextButton.icon(
                key: comicInfoChapterSheetDeleteSelectedKey,
                onPressed: canDeleteDownloads
                    ? () => unawaited(
                        _handleDeleteSelectedDownloads(
                          outerContext,
                          detail,
                          downloadStatus,
                        ),
                      )
                    : null,
                icon: const Icon(Icons.delete_outline_rounded, size: 15),
                label: const Text('删除下载'),
                style: pillStyle(
                  enabled: canDeleteDownloads,
                  bg: colorScheme.errorContainer,
                  fg: colorScheme.onErrorContainer,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyChaptersState(ColorScheme colorScheme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 30, 24, 34),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 56,
            height: 56,
            decoration: BoxDecoration(
              color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.7),
              shape: BoxShape.circle,
            ),
            child: Icon(
              Icons.menu_book_outlined,
              size: 28,
              color: colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 12),
          Text(
            '当前为单本作品，暂无分话目录',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 14, color: colorScheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }

  Widget _buildChapterDownloadBadge(
    BuildContext context, {
    required int chapterId,
    required bool isCompleted,
    required bool isPending,
    required bool isPaused,
    required bool isFailed,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    final IconData icon;
    final String label;
    final Color backgroundColor;
    final Color foregroundColor;
    if (isCompleted) {
      icon = Icons.download_done_rounded;
      label = '已下载';
      backgroundColor = colorScheme.secondaryContainer;
      foregroundColor = colorScheme.onSecondaryContainer;
    } else if (isPending) {
      icon = Icons.schedule_rounded;
      label = '排队中';
      backgroundColor = colorScheme.surfaceContainerHighest;
      foregroundColor = colorScheme.onSurfaceVariant;
    } else if (isPaused) {
      icon = Icons.pause_circle_outline_rounded;
      label = '已暂停';
      backgroundColor = colorScheme.surfaceContainerHighest;
      foregroundColor = colorScheme.onSurfaceVariant;
    } else {
      icon = Icons.error_outline_rounded;
      label = '失败';
      backgroundColor = colorScheme.errorContainer;
      foregroundColor = colorScheme.onErrorContainer;
    }
    return Container(
      key: ValueKey('CHAPTER_DOWNLOAD_BADGE_$chapterId'),
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: foregroundColor),
          const SizedBox(width: 2),
          Text(
            label,
            maxLines: 1,
            softWrap: false,
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w500,
              color: foregroundColor,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildChapterTile({
    required List<ComicSimple> chapters,
    required int sourceIndex,
    required ComicInfo seriesInfo,
  }) {
    final chapter = chapters[sourceIndex];
    return ValueListenableBuilder<_SeriesProgress>(
      valueListenable: _seriesProgressNotifier,
      builder: (BuildContext context, _SeriesProgress progress, _) {
        return ValueListenableBuilder<_ComicDownloadStatus?>(
          valueListenable: _downloadStatusNotifier,
          builder: (BuildContext context, _ComicDownloadStatus? downloadStatus, _) {
            return ValueListenableBuilder<int>(
              valueListenable: _enqueuingChaptersRevision,
              builder: (BuildContext context, int _, _) {
                final theme = Theme.of(context);
                final colorScheme = theme.colorScheme;
                final isDark = theme.brightness == Brightness.dark;
                final latest = progress.latest;
                final log = progress.logs[chapter.id];
                final isLatest = latest?.index == sourceIndex;
                final isSelected = _selectedChapterIds.contains(chapter.id);
                final String? badgeText;
                if (isLatest) {
                  badgeText = log != null && log.lastPage > 0
                      ? '上次 · 第${log.lastPage + 1}页'
                      : '上次读到';
                } else if (log != null) {
                  badgeText = log.lastPage > 0
                      ? '已读 · 第${log.lastPage + 1}页'
                      : '已读';
                } else {
                  badgeText = null;
                }
                final isCompleted =
                    downloadStatus?.completedIds.contains(chapter.id) ?? false;
                final isPending =
                    downloadStatus?.pendingIds.contains(chapter.id) ?? false;
                final isPaused =
                    downloadStatus?.pausedIds.contains(chapter.id) ?? false;
                final isFailed =
                    downloadStatus?.failedIds.contains(chapter.id) ?? false;
                final hasDownloadBadge =
                    isCompleted || isPending || isPaused || isFailed;
                final canDownloadChapter =
                    !_chapterMultiSelectMode &&
                    chapter.id > 0 &&
                    downloadStatus != null &&
                    !isCompleted &&
                    !isPending;
                final isEnqueuingChapter = _enqueuingChapterIds.contains(
                  chapter.id,
                );
                final indexLabel = (sourceIndex + 1).toString().padLeft(2, '0');
                final rowColor =
                    (_chapterMultiSelectMode && isSelected) || isLatest
                    ? colorScheme.primaryContainer.withValues(
                        alpha: isDark ? 0.30 : 0.38,
                      )
                    : Colors.transparent;
                return KeyedSubtree(
                  key: isLatest ? _latestChapterRowKey : null,
                  child: Material(
                    key: ValueKey('CHAPTER_ROW_${chapter.id}'),
                    color: rowColor,
                    borderRadius: BorderRadius.circular(12),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onLongPress: () {
                        setState(() {
                          _chapterMultiSelectMode = true;
                          _selectedChapterIds.add(chapter.id);
                        });
                      },
                      onTap: () async {
                        if (_chapterMultiSelectMode) {
                          setState(() {
                            if (!_selectedChapterIds.add(chapter.id)) {
                              _selectedChapterIds.remove(chapter.id);
                            }
                          });
                          return;
                        }
                        if (!_ensureCurrentDetailOrigin()) return;
                        final hostGeneration = _hostGeneration;
                        final detailGeneration = _detailGeneration;
                        final series = chapters.map(_chapterComic).toList();
                        final comic = series[sourceIndex];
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
                        if (_chapterSheetOpen) {
                          _navigatingFromChapterSheet = true;
                          _closeChaptersPopover(immediate: true);
                        }
                        _openReader(
                          comic,
                          initRank: pos,
                          chapters: series,
                          chapterIndex: sourceIndex,
                          series: widget.comicSimple,
                          seriesInfo: seriesInfo,
                        );
                      },
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(
                          10,
                          canDownloadChapter || _chapterMultiSelectMode
                              ? 4
                              : 9.5,
                          canDownloadChapter || _chapterMultiSelectMode
                              ? 2
                              : 10,
                          canDownloadChapter || _chapterMultiSelectMode
                              ? 4
                              : 9.5,
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            Container(
                              constraints: const BoxConstraints(
                                minWidth: 30,
                                minHeight: 30,
                              ),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 5,
                              ),
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: isLatest
                                    ? colorScheme.primary
                                    : colorScheme.surfaceContainerHighest
                                          .withValues(
                                            alpha: isDark ? 0.65 : 0.78,
                                          ),
                                borderRadius: BorderRadius.circular(9),
                              ),
                              child: Text(
                                indexLabel,
                                maxLines: 1,
                                softWrap: false,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                  color: isLatest
                                      ? colorScheme.onPrimary
                                      : colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                            const SizedBox(width: 11),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  CcText(
                                    chapter.title,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      height: 1.32,
                                      fontWeight: isLatest
                                          ? FontWeight.w600
                                          : FontWeight.w500,
                                      color: isLatest
                                          ? colorScheme.primary
                                          : colorScheme.onSurface,
                                    ),
                                  ),
                                  if (badgeText != null ||
                                      hasDownloadBadge) ...[
                                    const SizedBox(height: 4),
                                    Wrap(
                                      spacing: 6,
                                      runSpacing: 4,
                                      crossAxisAlignment:
                                          WrapCrossAlignment.center,
                                      children: [
                                        if (badgeText != null)
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 7,
                                              vertical: 2,
                                            ),
                                            decoration: BoxDecoration(
                                              color: isLatest
                                                  ? colorScheme.primary
                                                        .withValues(alpha: 0.14)
                                                  : colorScheme
                                                        .surfaceContainerHighest,
                                              borderRadius:
                                                  BorderRadius.circular(10),
                                            ),
                                            child: Text(
                                              badgeText,
                                              maxLines: 1,
                                              softWrap: false,
                                              style: TextStyle(
                                                fontSize: 10.5,
                                                fontWeight: isLatest
                                                    ? FontWeight.w600
                                                    : FontWeight.w500,
                                                color: isLatest
                                                    ? colorScheme.primary
                                                    : colorScheme
                                                          .onSurfaceVariant,
                                              ),
                                            ),
                                          ),
                                        if (hasDownloadBadge)
                                          _buildChapterDownloadBadge(
                                            context,
                                            chapterId: chapter.id,
                                            isCompleted: isCompleted,
                                            isPending: isPending,
                                            isPaused: isPaused,
                                            isFailed: isFailed,
                                          ),
                                      ],
                                    ),
                                  ],
                                ],
                              ),
                            ),
                            if (_chapterMultiSelectMode) ...[
                              const SizedBox(width: 4),
                              SizedBox(
                                width: 48,
                                height: 48,
                                child: Center(
                                  child: Icon(
                                    isSelected
                                        ? Icons.check_box_rounded
                                        : Icons.check_box_outline_blank_rounded,
                                    size: 22,
                                    color: isSelected
                                        ? colorScheme.primary
                                        : colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ] else if (canDownloadChapter) ...[
                              const SizedBox(width: 4),
                              IconButton(
                                key: ValueKey(
                                  'CHAPTER_DOWNLOAD_ACTION_${chapter.id}',
                                ),
                                tooltip: isEnqueuingChapter
                                    ? '正在加入下载队列'
                                    : (isFailed
                                          ? '重试下载本章'
                                          : (isPaused ? '继续下载本章' : '下载本章')),
                                visualDensity: VisualDensity.standard,
                                constraints: const BoxConstraints(
                                  minWidth: 48,
                                  minHeight: 48,
                                ),
                                padding: EdgeInsets.zero,
                                style: IconButton.styleFrom(
                                  backgroundColor: isFailed
                                      ? colorScheme.errorContainer.withValues(
                                          alpha: 0.6,
                                        )
                                      : Colors.transparent,
                                  shape: const CircleBorder(),
                                ),
                                onPressed: isEnqueuingChapter
                                    ? null
                                    : () => unawaited(
                                        _enqueueSingleChapterDownload(
                                          chapter,
                                          isRetry: isFailed,
                                        ),
                                      ),
                                icon: isEnqueuingChapter
                                    ? SizedBox(
                                        width: 16,
                                        height: 16,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                          color: colorScheme.primary,
                                        ),
                                      )
                                    : Icon(
                                        isFailed
                                            ? Icons.refresh_rounded
                                            : (isPaused
                                                  ? Icons.play_arrow_rounded
                                                  : Icons.download_outlined),
                                        size: 20,
                                        color: isFailed
                                            ? colorScheme.error
                                            : (isPaused
                                                  ? colorScheme.primary
                                                  : colorScheme
                                                        .onSurfaceVariant),
                                      ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              },
            );
          },
        );
      },
    );
  }

  Widget _buildTag(String tag) {
    return ListenableBuilder(
      listenable: labTagRecommendController,
      builder: (context, _) {
        final recommendEnabled = labTagRecommendController.isEnabled;
        return CcBuilder(
          (context) => ComicDetailTagChip(
            tag: tag,
            label: ccConvert(tag),
            onSearch: (rawTag) {
              Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (BuildContext context) {
                    return BrowserScreen(tag: rawTag);
                  },
                ),
              );
            },
            onSearchKeyword: (rawTag) {
              Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (BuildContext context) {
                    return SearchScreen(keyword: rawTag);
                  },
                ),
              );
            },
            onExcludeTag: (rawTag) {
              Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (BuildContext context) {
                    return SearchScreen(initialExcludedTags: <String>[rawTag]);
                  },
                ),
              );
            },
            onAddToExclusionTemplate: (rawTag) {
              unawaited(
                showAddTagToExclusionTemplateDialog(
                  context,
                  tag: rawTag,
                  displayLabel: ccConvert(rawTag),
                ),
              );
            },
            onExcludeInPreferences: recommendEnabled
                ? (rawTag) {
                    unawaited(
                      addExcludedTagToRecommendWithUndo(context, tag: rawTag),
                    );
                  }
                : null,
          ),
        );
      },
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
  final ReadingListStore? readingListStore;

  const _ComicInfoSecondaryActions({
    required this.comic,
    this.tags = const <String>[],
    this.laterController,
    this.readingListStore,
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
  ReadingListStore? _listenedReadingListStore;
  int _readingListCount = 0;
  int _readingListLoadSeq = 0;

  ReadingListStore get _readingListStore =>
      widget.readingListStore ?? ReadingListStore.instance;

  bool get _hasEligibleFeedback => widget.comic.id > 0;

  void _attachReadingListStore({required bool forceReload}) {
    final nextStore = _readingListStore;
    final storeChanged = !identical(_listenedReadingListStore, nextStore);
    if (storeChanged) {
      _listenedReadingListStore?.revisionListenable.removeListener(
        _onReadingListChanged,
      );
      _listenedReadingListStore = nextStore;
      nextStore.revisionListenable.addListener(_onReadingListChanged);
    }
    if (storeChanged || forceReload) {
      unawaited(_refreshReadingListMembership());
    }
  }

  void _onReadingListChanged() {
    unawaited(_refreshReadingListMembership());
  }

  Future<void> _refreshReadingListMembership() async {
    final seq = ++_readingListLoadSeq;
    final comicId = widget.comic.id;
    if (comicId <= 0) {
      if (mounted && _readingListCount != 0) {
        setState(() {
          _readingListCount = 0;
        });
      }
      return;
    }
    try {
      final lists = await _readingListStore.load();
      if (!mounted || seq != _readingListLoadSeq) {
        return;
      }
      final count = countReadingListMembership(lists, comicId);
      if (count != _readingListCount) {
        setState(() {
          _readingListCount = count;
        });
      }
    } catch (_) {
      // Keep the detail page resilient if local reading list storage is corrupt.
    }
  }

  void _syncRecommendState() {
    final eligible = _hasEligibleFeedback;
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
    _showRecommendFeedback = eligible;
  }

  void _onRecommendChanged() {
    final next = _hasEligibleFeedback;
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
    _attachReadingListStore(forceReload: true);
  }

  @override
  void didUpdateWidget(covariant _ComicInfoSecondaryActions oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncRecommendState();
    _attachReadingListStore(forceReload: oldWidget.comic.id != widget.comic.id);
  }

  @override
  void dispose() {
    _listenedReadingListStore?.revisionListenable.removeListener(
      _onReadingListChanged,
    );
    _listenedReadingListStore = null;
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
          ValueListenableBuilder<Map<int, ShelfMarker>>(
            valueListenable: controller.markersListenable,
            builder: (BuildContext context, Map<int, ShelfMarker> markers, _) {
              final hasNote = (markers[comic.id]?.note ?? '').isNotEmpty;
              final noteStyle = hasNote
                  ? TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      minimumSize: const Size(48, 48),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      foregroundColor: colorScheme.primary,
                      backgroundColor: colorScheme.primaryContainer.withValues(
                        alpha: 0.45,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(18),
                      ),
                      textStyle: theme.textTheme.bodySmall?.copyWith(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    )
                  : commentsStyle;
              return Tooltip(
                message: hasNote ? '编辑本地备注' : '添加本地备注',
                child: TextButton.icon(
                  key: comicInfoNoteButtonKey,
                  style: noteStyle,
                  onPressed: comic.id > 0
                      ? () => unawaited(
                          _editComicLocalNote(
                            context,
                            comic: comic,
                            controller: controller,
                          ),
                        )
                      : null,
                  icon: Icon(
                    hasNote ? Icons.edit_note : Icons.edit_note_outlined,
                    size: 18,
                  ),
                  label: const Text(
                    '备注',
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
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
          Builder(
            builder: (BuildContext context) {
              final inReadingLists = _readingListCount > 0;
              final readingListStyle = inReadingLists
                  ? TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      minimumSize: const Size(48, 48),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      foregroundColor: colorScheme.primary,
                      backgroundColor: colorScheme.primaryContainer.withValues(
                        alpha: 0.45,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(18),
                      ),
                      textStyle: theme.textTheme.bodySmall?.copyWith(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    )
                  : commentsStyle;
              return Tooltip(
                message: inReadingLists
                    ? '已加入 $_readingListCount 个本地阅读清单'
                    : '加入本地阅读清单',
                child: TextButton.icon(
                  key: comicInfoReadingListButtonKey,
                  style: readingListStyle,
                  onPressed: comic.id > 0
                      ? () => unawaited(
                          showReadingListPickerSheet(
                            context,
                            comic: comic,
                            tags: widget.tags,
                            store: _readingListStore,
                          ),
                        )
                      : null,
                  icon: Icon(
                    inReadingLists
                        ? Icons.playlist_add_check
                        : Icons.playlist_add,
                    size: 18,
                  ),
                  label: Text(
                    inReadingLists ? '已在 $_readingListCount 个清单' : '加入清单',
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              );
            },
          ),
          if (normalizeRecommendTagList(widget.tags).isNotEmpty)
            TextButton.icon(
              key: comicInfoFindSimilarButtonKey,
              style: commentsStyle,
              onPressed: () {
                final seedTags = normalizeRecommendTagList(widget.tags);
                openRecommendDiscoveryScreen(
                  context,
                  initialSeedTags: seedTags,
                );
              },
              icon: const Icon(Icons.explore_outlined, size: 16),
              label: const Text(
                '找相似作品',
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.ellipsis,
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

enum _ComicInfoOverflowAction { openInWebView }

Future<void> _editComicLocalNote(
  BuildContext context, {
  required ComicSimple comic,
  required ShelfLaterController controller,
}) async {
  if (comic.id <= 0) return;
  await controller.ensureLoaded();
  if (!context.mounted) return;
  final currentNote = controller.noteSync(comic.id);
  final edited = await showShelfNoteEditorSheet(
    context,
    initialNote: currentNote,
    comicTitle: comic.title,
  );
  if (edited == null || !context.mounted) return;
  final normalized = normalizeShelfNote(edited);
  if (normalized == currentNote) return;

  final messenger = ScaffoldMessenger.maybeOf(context);
  try {
    final result = await controller.setNote(comic.id, normalized);
    if (!context.mounted) return;
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(
      SnackBar(
        content: Text(normalized.isEmpty ? '已清空本地备注' : '已保存本地备注'),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 3),
        action: SnackBarAction(
          label: '撤销',
          onPressed: () {
            unawaited(controller.undoNoteMutation(result));
          },
        ),
      ),
    );
  } on ShelfMarkerStorageException catch (error) {
    if (!context.mounted) return;
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(
      SnackBar(
        content: Text(error.userMessage),
        behavior: SnackBarBehavior.floating,
      ),
    );
  } catch (_) {
    if (!context.mounted) return;
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(
      const SnackBar(
        content: Text('保存本地备注失败'),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }
}

class _ComicInfoLocalNoteCard extends StatefulWidget {
  final ComicSimple comic;
  final ShelfLaterController? laterController;

  const _ComicInfoLocalNoteCard({required this.comic, this.laterController});

  @override
  State<_ComicInfoLocalNoteCard> createState() =>
      _ComicInfoLocalNoteCardState();
}

class _ComicInfoLocalNoteCardState extends State<_ComicInfoLocalNoteCard> {
  bool _expanded = false;

  ShelfLaterController get _controller =>
      widget.laterController ?? labShelfLaterController;

  @override
  void initState() {
    super.initState();
    unawaited(_controller.ensureLoaded());
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return ValueListenableBuilder<Map<int, ShelfMarker>>(
      valueListenable: controller.markersListenable,
      builder: (BuildContext context, Map<int, ShelfMarker> markers, _) {
        final note = markers[widget.comic.id]?.note ?? '';
        if (note.isEmpty) {
          return const SizedBox.shrink();
        }
        final isLong = note.contains('\n') || note.length > 60;
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
          child: Material(
            key: comicInfoNoteCardKey,
            color: colorScheme.surfaceContainerLow,
            borderRadius: BorderRadius.circular(12),
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: isLong
                  ? () => setState(() => _expanded = !_expanded)
                  : () => unawaited(
                      _editComicLocalNote(
                        context,
                        comic: widget.comic,
                        controller: controller,
                      ),
                    ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 10, 10, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.sticky_note_2_outlined,
                          size: 18,
                          color: colorScheme.primary,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          '本地备注',
                          style: theme.textTheme.labelLarge?.copyWith(
                            fontWeight: FontWeight.w600,
                            color: colorScheme.onSurface,
                          ),
                        ),
                        const Spacer(),
                        if (isLong)
                          TextButton(
                            key: comicInfoNoteExpandButtonKey,
                            onPressed: () =>
                                setState(() => _expanded = !_expanded),
                            style: TextButton.styleFrom(
                              minimumSize: const Size(40, 32),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                              ),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              foregroundColor: colorScheme.onSurfaceVariant,
                            ),
                            child: Text(_expanded ? '收起' : '展开'),
                          ),
                        TextButton(
                          key: comicInfoNoteEditButtonKey,
                          onPressed: () => unawaited(
                            _editComicLocalNote(
                              context,
                              comic: widget.comic,
                              controller: controller,
                            ),
                          ),
                          style: TextButton.styleFrom(
                            minimumSize: const Size(40, 32),
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            foregroundColor: colorScheme.primary,
                          ),
                          child: const Text('编辑'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      note,
                      maxLines: _expanded ? null : 2,
                      overflow: _expanded
                          ? TextOverflow.visible
                          : TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                        height: 1.4,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
