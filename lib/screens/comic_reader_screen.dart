import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:another_xlider/another_xlider.dart';
import 'package:another_xlider/models/slider_step.dart';
import 'package:another_xlider/models/tooltip/tooltip.dart';
import 'package:another_xlider/models/trackbar.dart';
import 'package:flutter/foundation.dart'
    show
        TargetPlatform,
        ValueListenable,
        defaultTargetPlatform,
        visibleForTesting;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter/services.dart';
import 'package:wnacg/basic/commons.dart';
import 'package:wnacg/backend/cache.dart' as image_cache;
import 'package:wnacg/backend/downloads.dart' show downloadStatusSuccess;
import 'package:wnacg/backend/history.dart' as reader_history;
import 'package:wnacg/backend/offline.dart'
    show
        OfflineDownloadComicPageIndex,
        OfflineDownloadImageException,
        isOfflineDownloadImageUri,
        loadOfflineDownloadPageIndex,
        resolveOfflineDownloadImage,
        resolveOfflineDownloadPageFromIndex,
        tryParseOfflineDownloadPageUri;
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/translation_visibility.dart';
import 'package:wnacg/lab/recommend/comic_tag_cache.dart';
import '../../basic/methods.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/feed_network.dart';
import '../../configs/reader_background.dart';
import '../../configs/reader_chapter_transition.dart';
import '../configs/comic_reader_override.dart';
import '../../configs/reader_color_filter.dart';
import '../../configs/reader_controller_type.dart';
import '../../configs/reader_dim_overlay.dart';
import '../../configs/reader_direction.dart';
import '../../configs/reader_display_cutout.dart';
import '../../configs/reader_eink_flash.dart';
import '../../configs/reader_keep_screen_on.dart';
import '../../configs/reader_orientation.dart';
import '../../configs/reader_scroll_by_screen_percentage.dart';
import '../../configs/reader_slider_position.dart';
import '../../configs/reader_tap_zone.dart';
import '../../configs/reader_two_page_direction.dart';
import '../../configs/reader_type.dart';
import '../../configs/reader_trim.dart';
import '../../configs/reader_side_inset.dart';
import '../../configs/reader_wheel.dart';
import '../../configs/reader_wide_page.dart';
import '../../configs/reader_zoom_scale.dart';
import '../../configs/two_page_direction.dart';
import '../../configs/two_page_single_cover.dart';
import '../configs/app_orientation.dart';
import '../configs/appearance.dart' show appearance;
import '../configs/full_screen_page_number.dart';
import '../configs/download_read_auto_clean.dart' show autoDeleteReadDownloads;
import '../configs/drag_region_lock.dart';
import '../configs/gesture_speed.dart';
import '../configs/no_reader_anime.dart';
import '../configs/themes.dart' show appShouldReduceMotion;
import '../configs/volume_controller.dart';
import './components/content_error.dart';
import 'package:photo_view/photo_view.dart';
import 'package:photo_view/photo_view_gallery.dart';
import 'package:zoomable_positioned_list/zoomable_positioned_list.dart'
    as zoomable;

import 'components/ai_reader.dart';
import 'components/images.dart';
import 'components/reader_chapter_transition_card.dart';
import 'components/reader_dark_sheet.dart';
import 'components/reader_press_zoom.dart';
import 'components/reader_position.dart';
import 'components/reader_prefetch.dart';
import 'components/reader_scale_helper.dart';
import 'components/reader_tap_zone_overlay.dart';
import 'components/reader_wheel.dart';
import 'components/reader_wide_page_layout.dart';
import 'file_photo_view_screen.dart';
import '../configs/webtoon_reading_options.dart';
import '../configs/webtoon_scroll_mode.dart';
import '../backend/cloud_sync/cloud_sync_activity.dart';

const double _kReaderBottomBarHeight = 56.0;
const double _kReaderSideSliderWidth = 48.0;
const double _kReaderTouchTargetSize = 48.0;

bool isOfflineComicPages(ComicSimple comic, ComicPagesResult pagesResult) {
  if (isOfflineDownloadUrl(comic.cover)) {
    return true;
  }
  return pagesResult.pages.any((page) => isOfflineDownloadUrl(page.url));
}

class ComicReaderScreen extends StatefulWidget {
  final ComicSimple comic;
  final int initRank;

  /// Explicit entry-page links may opt out even when they target the saved page.
  /// Different incoming page indices always take precedence over a fraction.
  final bool restorePosition;
  final bool fullScreenOnInit;
  final Future<ComicPagesResult> Function() loadResult;
  final List<ComicSimple> chapters;
  final int chapterIndex;
  final ComicSimple? series;
  final ComicInfo? comicInfo;
  final ComicInfo? seriesInfo;
  final ComicTranslationStatus? cachedTranslationStatus;

  /// Only the explicit terminal “结束阅读” action may invoke this capability.
  final VoidCallback? onCompletion;
  final int? completionWorkId;

  /// Keep ambiguous legacy offline resume rows metadata-less without inventing
  /// a parent series. Normal reader opens retain standalone title persistence.
  final bool preserveProgressOnly;

  const ComicReaderScreen({
    super.key,
    required this.comic,
    required this.loadResult,
    this.initRank = 0,
    this.restorePosition = true,
    this.fullScreenOnInit = false,
    this.chapters = const [],
    this.chapterIndex = 0,
    this.series,
    this.comicInfo,
    this.seriesInfo,
    this.cachedTranslationStatus,
    this.onCompletion,
    this.completionWorkId,
    this.preserveProgressOnly = false,
  });

  /// Pure synchronous translation-visibility decision for this reader entry.
  ComicTranslationDecision get translationDecision =>
      resolveComicTranslationDecision(
        comic: comic,
        comicInfo: comicInfo,
        series: series,
        seriesInfo: seriesInfo,
        cachedStatus: cachedTranslationStatus,
      );

  /// Whether AI translation should remain visible and available in the reader.
  ///
  /// Confirmed Chinese-translated comics return `false`; untranslated and
  /// unknown comics preserve AI translation (`true`). Never affects AI color.
  bool get translationAvailable => translationDecision.translationAvailable;

  @override
  State<StatefulWidget> createState() => _ComicReaderScreenState();
}

class _ReaderProgressQueue {
  _ReaderProgressQueue(this._comicId, this._write, {this.initialWrite});

  final int _comicId;
  final Future<dynamic> Function(int, int) _write;
  Future<dynamic> Function(int, int)? initialWrite;
  bool _writing = false;
  int? _pending;
  int? _lastSaved;

  void enqueue(int index) {
    if (_writing) {
      // Even the last saved page can be overwritten by the active write.
      _pending = index;
      return;
    }
    if (index != _lastSaved) {
      unawaited(_drain(index));
    }
  }

  Future<void> _drain(int index) async {
    _writing = true;
    try {
      while (true) {
        try {
          await (initialWrite ?? _write)(_comicId, index);
          initialWrite = null;
          _lastSaved = index;
        } catch (_) {
          // A failed write must not suppress a pending save.
          _lastSaved = null;
        }
        final next = _pending;
        _pending = null;
        if (next == null || next == _lastSaved) {
          break;
        }
        index = next;
      }
    } finally {
      _writing = false;
    }
  }
}

bool _supportsSystemUiMode() =>
    defaultTargetPlatform == TargetPlatform.android ||
    defaultTargetPlatform == TargetPlatform.iOS;

bool _isForegroundLifecycleState(AppLifecycleState? state) =>
    state == null || state == AppLifecycleState.resumed;

int _keepScreenOnCount = 0;

@visibleForTesting
int get debugKeepScreenOnCount => _keepScreenOnCount;

void _acquireKeepScreenOn() {
  _keepScreenOnCount++;
  if (_keepScreenOnCount == 1) {
    unawaited(methods.setKeepScreenOn(true));
  }
}

void _releaseKeepScreenOn() {
  if (_keepScreenOnCount <= 0) {
    return;
  }
  _keepScreenOnCount--;
  if (_keepScreenOnCount == 0) {
    unawaited(methods.setKeepScreenOn(false));
  }
}

class _ComicReaderScreenState extends State<ComicReaderScreen>
    with WidgetsBindingObserver {
  late final _ReaderProgressQueue _progress;
  int _maxPageIndexReached = 0;
  int _currentPageIndex = 0;
  bool _currentFullScreen = false;

  void _handleReaderProgress(int index) {
    _currentPageIndex = index;
    if (index > _maxPageIndexReached) {
      _maxPageIndexReached = index;
    }
    _progress.enqueue(index);
  }

  void _handleFullScreenChanged(bool fullScreen) {
    _currentFullScreen = fullScreen;
  }

  late ReaderType _readerType;
  late ReaderDirection _readerDirection;
  late bool _twoPageSingleCover;
  late bool _splitWidePages;
  late bool _invertWidePageSplit;
  late bool _rotateWidePages;
  late Future<ComicPagesResult> _resultFuture;
  late final Future<ReaderPosition?> _positionFuture;
  late int _startIndex;
  late bool _fullScreenOnInit;
  int _readerRevision = 0;
  bool _ownsSystemUi = true;
  bool _keepScreenOnActive = false;
  bool _brightnessOverrideActive = false;
  bool _appForeground = true;
  FocusNode? _keyboardFocusNode;
  late final String _readerHost = host_config.host;

  void _syncKeepScreenOn() {
    final shouldKeepOn = _appForeground && readerKeepScreenOnNotifier.value;
    if (shouldKeepOn == _keepScreenOnActive) {
      return;
    }
    _keepScreenOnActive = shouldKeepOn;
    if (shouldKeepOn) {
      _acquireKeepScreenOn();
    } else {
      _releaseKeepScreenOn();
    }
  }

  void _syncScreenBrightness() {
    final shouldOverride =
        _appForeground && readerCustomBrightnessEnabledNotifier.value;
    if (shouldOverride) {
      _brightnessOverrideActive = true;
      unawaited(methods.setScreenBrightness(readerCustomBrightness));
    } else if (_brightnessOverrideActive) {
      _brightnessOverrideActive = false;
      unawaited(methods.resetScreenBrightness());
    }
  }

  void _syncReaderOrientation() {
    applyReaderOrientation(currentReaderOrientation);
  }

  void _syncDisplayCutoutMode() {
    unawaited(
      methods.androidSetDisplayCutoutMode(
        showInCutout: readerShowInCutoutNotifier.value,
      ),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _appForeground = _isForegroundLifecycleState(state);
    _syncKeepScreenOn();
    _syncScreenBrightness();
  }

  bool get _completionEligible {
    final workId = widget.completionWorkId;
    if (widget.onCompletion == null || workId == null || workId <= 0) {
      return false;
    }
    if (widget.chapters.isEmpty) {
      return widget.series == null && workId == widget.comic.id;
    }
    return widget.chapterIndex == widget.chapters.length - 1 &&
        widget.chapters[widget.chapterIndex].id == widget.comic.id &&
        widget.chapters.any((chapter) => chapter.id == widget.comic.id);
  }

  Future<bool> _isChapterCompletedDownload(int chapterId) async {
    try {
      if (!await methods.hasDownload(chapterId)) {
        return false;
      }
      final info = await methods.downloadInfo(chapterId);
      return !info.deleting && info.status == downloadStatusSuccess;
    } catch (_) {
      return false;
    }
  }

  Future<ComicPagesResult> _loadChapterPages(
    int chapterId, {
    BuildContext? toastContext,
  }) async {
    if (host_config.host != _readerHost) {
      throw StateError('阅读入口属于原分流。');
    }
    if (await _isChapterCompletedDownload(chapterId)) {
      try {
        return await methods.offlineDownloadPages(chapterId);
      } on OfflineDownloadImageException {
        if (toastContext != null && toastContext.mounted) {
          defaultToast(toastContext, '本地下载不可用，已切换在线加载');
        }
      } on FileSystemException {
        if (toastContext != null && toastContext.mounted) {
          defaultToast(toastContext, '本地下载不可用，已切换在线加载');
        }
      } catch (_) {
        if (toastContext != null && toastContext.mounted) {
          defaultToast(toastContext, '本地下载不可用，已切换在线加载');
        }
      }
      if (host_config.host != _readerHost) {
        throw StateError('阅读入口属于原分流。');
      }
    }
    return methods.comicPages(chapterId);
  }

  Future<ComicPagesResult> _loadNextChapter() {
    if (!_hasNextChapter || host_config.host != _readerHost) {
      return Future.error(StateError('阅读入口属于原分流。'));
    }
    return _loadChapterPages(widget.chapters[widget.chapterIndex + 1].id);
  }

  bool get _hasPreviousChapter =>
      widget.chapterIndex > 0 && widget.chapterIndex < widget.chapters.length;

  bool get _hasNextChapter =>
      widget.chapterIndex >= 0 &&
      widget.chapterIndex + 1 < widget.chapters.length;

  void _openChapter(
    int index,
    bool fullScreen, [
    Future<ComicPagesResult>? preloadedPages,
  ]) {
    if (!mounted || !_ownsSystemUi) return;
    if (index < 0 || index >= widget.chapters.length) return;
    final chapter = widget.chapters[index];
    final sameWork =
        widget.chapters.any((entry) => entry.id == widget.comic.id) &&
        widget.chapters.any((entry) => entry.id == chapter.id);
    _ownsSystemUi = false;
    try {
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(
          builder: (BuildContext routeContext) {
            return ComicReaderScreen(
              comic: chapter,
              chapters: widget.chapters,
              chapterIndex: index,
              series: widget.series,
              seriesInfo: widget.seriesInfo,
              onCompletion: sameWork ? widget.onCompletion : null,
              completionWorkId: sameWork ? widget.completionWorkId : null,
              fullScreenOnInit: fullScreen,
              loadResult: () {
                final reused = preloadedPages;
                preloadedPages = null;
                return reused ??
                    _loadChapterPages(chapter.id, toastContext: routeContext);
              },
            );
          },
        ),
      );
    } catch (_) {
      _ownsSystemUi = true;
      rethrow;
    }
  }

  Future<ReaderPosition?> _loadPosition() async {
    if (!widget.restorePosition ||
        !readerPositionModeEligible(
          readerType: _readerType,
          readerDirection: _readerDirection,
        )) {
      return null;
    }
    try {
      final startPage = widget.initRank < 0 ? 0 : widget.initRank;
      return ReaderPosition.decode(
        await reader_history.loadReaderPosition(
          widget.comic.id,
          startPage,
          _readerType.name,
          _readerDirection.name,
        ),
      );
    } catch (_) {
      return null; // Optional local progress must never block opening a reader.
    }
  }

  Future<ComicPagesResult> _loadPages() async {
    try {
      final result = await widget.loadResult();
      if (result.pages.isEmpty && mounted && _fullScreenOnInit) {
        _restoreSystemUi();
      }
      if (result.pages.isNotEmpty && widget.comic.id > 0) {
        unawaited(
          Zone.root.run(
            () =>
                _backfillPassivePageCount(widget.comic.id, result.pages.length),
          ),
        );
      }
      return result;
    } catch (_) {
      if (mounted && _fullScreenOnInit) {
        _restoreSystemUi();
      }
      rethrow;
    }
  }

  Future<void> _backfillPassivePageCount(int comicId, int pageCount) async {
    try {
      final origin = normalizeComicTagCacheOrigin(host_config.host);
      if (origin.isEmpty || comicId <= 0 || pageCount <= 0) return;
      await sharedComicTagCache.backfillPageCount(origin, comicId, pageCount);
    } catch (_) {
      // Passive local page-count backfill must never affect reader loading.
    }
  }

  void _restoreSystemUi() {
    if (_ownsSystemUi && _supportsSystemUiMode()) {
      SystemChrome.setEnabledSystemUIMode(
        SystemUiMode.manual,
        overlays: SystemUiOverlay.values,
      );
    }
    if (_ownsSystemUi) {
      unawaited(methods.androidSetDisplayCutoutMode(showInCutout: true));
    }
  }

  bool _previewTapZoneOnInit = false;

  void _reloadReader(
    int index,
    bool fullScreen, {
    bool previewTapZone = false,
  }) {
    if (!mounted) return;
    final effective = resolveReaderSettingsForComic(widget.comic.id);
    setState(() {
      _startIndex = index;
      _currentPageIndex = index;
      _fullScreenOnInit = fullScreen;
      _currentFullScreen = fullScreen;
      _previewTapZoneOnInit = previewTapZone;
      _readerType = effective.type;
      _readerDirection = effective.direction;
      _twoPageSingleCover = effective.twoPageSingleCover;
      _splitWidePages = effective.splitWidePages;
      _invertWidePageSplit = effective.invertWidePageSplit;
      _rotateWidePages = effective.rotateWidePages;
      _readerRevision++;
    });
  }

  @override
  void initState() {
    CloudSyncActivity.enterReader();
    WidgetsBinding.instance.addObserver(this);
    _appForeground = _isForegroundLifecycleState(
      WidgetsBinding.instance.lifecycleState,
    );
    readerKeepScreenOnNotifier.addListener(_syncKeepScreenOn);
    _syncKeepScreenOn();
    readerOrientationNotifier.addListener(_syncReaderOrientation);
    _syncReaderOrientation();
    readerBrightnessListenable.addListener(_syncScreenBrightness);
    _syncScreenBrightness();
    readerShowInCutoutNotifier.addListener(_syncDisplayCutoutMode);
    _syncDisplayCutoutMode();
    _startIndex = widget.initRank;
    _currentPageIndex = widget.initRank;
    _maxPageIndexReached = widget.initRank < 0 ? 0 : widget.initRank;
    _fullScreenOnInit = widget.fullScreenOnInit;
    _currentFullScreen = widget.fullScreenOnInit;
    final effective = resolveReaderSettingsForComic(widget.comic.id);
    _readerType = effective.type;
    _readerDirection = effective.direction;
    _twoPageSingleCover = effective.twoPageSingleCover;
    _splitWidePages = effective.splitWidePages;
    _invertWidePageSplit = effective.invertWidePageSplit;
    _rotateWidePages = effective.rotateWidePages;
    // Read before the existing initial progress write; do not delay page loading.
    _positionFuture = _loadPosition();
    unawaited(loadAllReaderTrimSettings());
    unawaited(loadReaderWidePageConfig());
    if (Platform.isWindows || Platform.isMacOS || Platform.isLinux) {
      _keyboardFocusNode = FocusNode();
    }
    _resultFuture = _loadPages();
    final series = widget.series;
    if (series != null) {
      if (!isOfflineDownloadUrl(series.cover)) {
        unawaited(methods.saveViewInfo(series).catchError((_) {}));
      }
    }
    _progress = _ReaderProgressQueue(
      widget.comic.id,
      series != null || widget.preserveProgressOnly
          ? methods.saveChapterProgress
          : methods.updateViewLog,
      // Standalone metadata + initial page form one queued commit. A titled
      // offline read must survive download deletion; saveViewInfo strips its
      // private cover URI and preserves known online metadata. Untitled offline
      // opens, series chapters and ambiguous legacy offline resumes stay
      // progress-only. Never gate page loading or navigation on SQLite; this
      // queue also drains after unmount.
      initialWrite:
          series == null &&
              !widget.preserveProgressOnly &&
              (widget.comic.title.trim().isNotEmpty ||
                  !isOfflineDownloadUrl(widget.comic.cover))
          ? (_, index) => methods.saveViewInfo(widget.comic, initialRank: index)
          : null,
    )..enqueue(widget.initRank);
    super.initState();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    readerKeepScreenOnNotifier.removeListener(_syncKeepScreenOn);
    readerOrientationNotifier.removeListener(_syncReaderOrientation);
    readerBrightnessListenable.removeListener(_syncScreenBrightness);
    readerShowInCutoutNotifier.removeListener(_syncDisplayCutoutMode);
    if (_keepScreenOnActive) {
      _keepScreenOnActive = false;
      _releaseKeepScreenOn();
    }
    if (_brightnessOverrideActive) {
      _brightnessOverrideActive = false;
      if (_ownsSystemUi) {
        unawaited(methods.resetScreenBrightness());
      }
    }
    if (_ownsSystemUi) {
      applyAppOrientation();
    }
    CloudSyncActivity.leaveReader();
    if (autoDeleteReadDownloads) {
      unawaited(
        methods
            .maybeAutoDeleteFinishedDownload(
              comicId: widget.comic.id,
              lastPage: _maxPageIndexReached,
            )
            .catchError((_) => false),
      );
    }
    _keyboardFocusNode?.dispose();
    _keyboardFocusNode = null;
    _restoreSystemUi();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ReaderBackgroundColor>(
      valueListenable: readerBackgroundNotifier,
      builder: (BuildContext context, ReaderBackgroundColor bgMode, _) {
        final readerBgColor = resolveReaderBackgroundColor(context, bgMode);
        final canvasPalette = ReaderCanvasPalette.fromBackground(readerBgColor);
        return ReaderCanvasScope(
          palette: canvasPalette,
          child: FutureBuilder(
            future: _resultFuture,
            builder:
                (
                  BuildContext context,
                  AsyncSnapshot<ComicPagesResult> snapshot,
                ) {
                  if (snapshot.connectionState != ConnectionState.done) {
                    final initialPageNumber = _startIndex >= 0
                        ? _startIndex + 1
                        : null;
                    return Scaffold(
                      backgroundColor: readerBgColor,
                      appBar: _fullScreenOnInit
                          ? null
                          : AppBar(title: CcText(widget.comic.title)),
                      body: buildReaderPageLoading(
                        pageNumber: initialPageNumber,
                      ),
                    );
                  }
                  if (snapshot.hasError) {
                    return Scaffold(
                      appBar: AppBar(title: CcText(widget.comic.title)),
                      body: ContentError(
                        onRefresh: () async {
                          if (!mounted) return;
                          setState(() {
                            _resultFuture = _loadPages();
                          });
                        },
                        error: snapshot.error,
                        stackTrace: snapshot.stackTrace,
                      ),
                    );
                  }
                  final pagesResult = snapshot.requireData;
                  if (pagesResult.pages.isEmpty) {
                    final theme = Theme.of(context);
                    return Scaffold(
                      appBar: AppBar(title: CcText(widget.comic.title)),
                      body: LayoutBuilder(
                        builder:
                            (BuildContext context, BoxConstraints constraints) {
                              return SingleChildScrollView(
                                physics: const AlwaysScrollableScrollPhysics(),
                                child: ConstrainedBox(
                                  constraints: BoxConstraints(
                                    minWidth: constraints.hasBoundedWidth
                                        ? constraints.maxWidth
                                        : 0,
                                    minHeight: constraints.hasBoundedHeight
                                        ? constraints.maxHeight
                                        : 0,
                                  ),
                                  child: Center(
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 24,
                                        vertical: 16,
                                      ),
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(
                                            Icons.collections_outlined,
                                            size: 56,
                                            color: Colors.grey.shade600,
                                          ),
                                          const SizedBox(height: 16),
                                          Text(
                                            '暂无可阅读的图片',
                                            style: theme.textTheme.titleMedium,
                                            textAlign: TextAlign.center,
                                          ),
                                          const SizedBox(height: 8),
                                          Text(
                                            '当前章节未返回有效页面，请稍后重试或返回上一页。',
                                            style: theme.textTheme.bodyMedium
                                                ?.copyWith(
                                                  color: Colors.grey.shade500,
                                                ),
                                            textAlign: TextAlign.center,
                                          ),
                                          const SizedBox(height: 16),
                                          ElevatedButton.icon(
                                            onPressed: () {
                                              if (!mounted) return;
                                              setState(() {
                                                _resultFuture = _loadPages();
                                              });
                                            },
                                            icon: const Icon(Icons.refresh),
                                            label: const Text('重新加载'),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              );
                            },
                      ),
                    );
                  }
                  final offline = isOfflineComicPages(
                    widget.comic,
                    pagesResult,
                  );
                  final resolvedReaderType = resolveConcreteReaderType(
                    _readerType,
                    MediaQuery.sizeOf(context),
                  );
                  Widget screen = Scaffold(
                    backgroundColor: readerBgColor,
                    body: _ComicReader(
                      key: ValueKey<String>(
                        '$_readerRevision:${resolvedReaderType.name}',
                      ),
                      comic: widget.comic,
                      pagesResult: pagesResult,
                      startIndex: _currentPageIndex,
                      positionFuture: _readerRevision == 0
                          ? _positionFuture
                          : null,
                      showAiButton: !offline,
                      reload: _reloadReader,
                      previewTapZoneOnInit: _previewTapZoneOnInit,
                      chapters: widget.chapters,
                      chapterIndex: widget.chapterIndex,
                      onPreviousChapter: _hasPreviousChapter
                          ? (fullScreen) => _openChapter(
                              widget.chapterIndex - 1,
                              fullScreen,
                            )
                          : null,
                      onNextChapter: _hasNextChapter
                          ? (fullScreen, pages) => _openChapter(
                              widget.chapterIndex + 1,
                              fullScreen,
                              pages,
                            )
                          : null,
                      onSelectChapter: widget.chapters.length > 1
                          ? (index, fullScreen) =>
                                _openChapter(index, fullScreen)
                          : null,
                      nextChapterLoader: _hasNextChapter
                          ? _loadNextChapter
                          : null,
                      onCompletion: _completionEligible
                          ? widget.onCompletion
                          : null,
                      completionWorkId: _completionEligible
                          ? widget.completionWorkId
                          : null,
                      onProgress: _handleReaderProgress,
                      onFullScreenChanged: _handleFullScreenChanged,
                      readerType: resolvedReaderType,
                      configuredReaderType: _readerType,
                      readerDirection: _readerDirection,
                      twoPageSingleCover: _twoPageSingleCover,
                      splitWidePages: _splitWidePages,
                      invertWidePageSplit: _invertWidePageSplit,
                      rotateWidePages: _rotateWidePages,
                      fullScreenOnInit: _currentFullScreen,
                    ),
                  );
                  if (!offline) {
                    screen = AiReaderScope(
                      aid: widget.comic.id,
                      translationAvailable: widget.translationAvailable,
                      child: screen,
                    );
                  }
                  return readerKeyboardHolder(
                    screen,
                    focusNode: _keyboardFocusNode,
                  );
                },
          ),
        );
      },
    );
  }
}

////////////////////////////////

// 仅支持安卓
// 监听后会拦截安卓手机音量键
// 仅最后一次监听生效
// event可能为DOWN/UP

var _volumeListenCount = 0;

@visibleForTesting
int get debugVolumeListenCount => _volumeListenCount;

@visibleForTesting
void debugDispatchVolumeEvent(dynamic args) => _onVolumeEvent(args);

void _onVolumeEvent(dynamic args) {
  var key = "$args";
  if (volumeControllerInvertNotifier.value) {
    if (key == "UP") {
      key = "DOWN";
    } else if (key == "DOWN") {
      key = "UP";
    }
  }
  _readerControllerEvent.add(key);
}

EventChannel volumeButtonChannel = const EventChannel("volume_button");
StreamSubscription? volumeS;

void addVolumeListen() {
  _volumeListenCount++;
  if (_volumeListenCount == 1) {
    volumeS = volumeButtonChannel.receiveBroadcastStream().listen(
      _onVolumeEvent,
      onError: (_) {},
    );
  }
}

void delVolumeListen() {
  if (_volumeListenCount <= 0) {
    return;
  }
  _volumeListenCount--;
  if (_volumeListenCount == 0) {
    volumeS?.cancel();
    volumeS = null;
  }
}

Widget readerKeyboardHolder(Widget widget, {FocusNode? focusNode}) {
  if (Platform.isWindows || Platform.isMacOS || Platform.isLinux) {
    widget = KeyboardListener(
      focusNode: focusNode ?? FocusNode(),
      autofocus: true,
      onKeyEvent: (event) {
        if (event is KeyDownEvent || event is KeyRepeatEvent) {
          if (HardwareKeyboard.instance.isLogicalKeyPressed(
            LogicalKeyboardKey.arrowUp,
          )) {
            _readerControllerEvent.add("UP");
          }
          if (HardwareKeyboard.instance.isLogicalKeyPressed(
            LogicalKeyboardKey.arrowDown,
          )) {
            _readerControllerEvent.add("DOWN");
          }
        }
      },
      child: widget,
    );
  }
  return widget;
}

@visibleForTesting
VoidCallback debugListenReaderControllerEvent(ValueChanged<String> onKey) {
  final subscription = _readerControllerEvent.stream.listen(onKey);
  return () => unawaited(subscription.cancel());
}

////////////////////////////////

bool _systemDisableAnimations() {
  try {
    return WidgetsBinding
        .instance
        .platformDispatcher
        .accessibilityFeatures
        .disableAnimations;
  } catch (_) {
    return false;
  }
}

bool noAnimation([BuildContext? context]) {
  if (noReaderAnime ||
      appearance.reduceAnimations ||
      _systemDisableAnimations()) {
    return true;
  }
  return context != null && appShouldReduceMotion(context);
}

final StreamController<String> _readerControllerEvent =
    StreamController<String>.broadcast(sync: true);

class _ComicReader extends StatefulWidget {
  final ComicSimple comic;
  final ComicPagesResult pagesResult;
  final FutureOr Function(int, bool, {bool previewTapZone}) reload;
  final List<ComicSimple> chapters;
  final int chapterIndex;
  final void Function(bool fullScreen)? onPreviousChapter;
  final void Function(
    bool fullScreen,
    Future<ComicPagesResult>? preloadedPages,
  )?
  onNextChapter;
  final void Function(int chapterIndex, bool fullScreen)? onSelectChapter;
  final VoidCallback? onCompletion;
  final int? completionWorkId;
  final ReaderNextChapterPagesLoader? nextChapterLoader;
  final ValueChanged<int> onProgress;
  final ValueChanged<bool>? onFullScreenChanged;
  final bool showAiButton;
  final int startIndex;
  final Future<ReaderPosition?>? positionFuture;
  final ReaderType readerType;
  final ReaderType configuredReaderType;
  final ReaderDirection readerDirection;
  final bool twoPageSingleCover;
  final bool splitWidePages;
  final bool invertWidePageSplit;
  final bool rotateWidePages;
  final bool fullScreenOnInit;
  final bool previewTapZoneOnInit;

  const _ComicReader({
    required this.comic,
    required this.pagesResult,
    required this.reload,
    required this.startIndex,
    this.positionFuture,
    required this.readerType,
    ReaderType? configuredReaderType,
    required this.readerDirection,
    this.twoPageSingleCover = false,
    this.splitWidePages = false,
    this.invertWidePageSplit = false,
    this.rotateWidePages = false,
    required this.fullScreenOnInit,
    this.previewTapZoneOnInit = false,
    required this.onProgress,
    this.onFullScreenChanged,
    this.chapters = const <ComicSimple>[],
    this.chapterIndex = 0,
    this.onPreviousChapter,
    this.onNextChapter,
    this.onSelectChapter,
    this.onCompletion,
    this.completionWorkId,
    this.nextChapterLoader,
    this.showAiButton = false,
    super.key,
  }) : configuredReaderType = configuredReaderType ?? readerType;

  @override
  // ignore: no_logic_in_create_state
  State<StatefulWidget> createState() {
    switch (readerType) {
      case ReaderType.webtoon:
        return _ComicReaderWebToonState(enableZoom: false);
      case ReaderType.gallery:
      case ReaderType.autoTwoPageGallery:
        return _ComicReaderGalleryState();
      case ReaderType.webToonFreeZoom:
        return _ComicReaderWebToonState(enableZoom: true);
      case ReaderType.twoPageGallery:
        return _ComicReaderTwoPageGalleryState();
    }
  }
}

abstract class _ComicReaderState extends State<_ComicReader> with RouteAware {
  late final ReaderPrefetchController _prefetch;
  int get _visibleImagePressure => 1;
  late final List<String> _pageUrls;
  DateTime? _lastPageChangeAt;
  ModalRoute<void>? _prefetchRoute;
  StreamSubscription<String>? _readerControllerSubscription;
  List<reader_history.ReaderBookmark> _bookmarks =
      const <reader_history.ReaderBookmark>[];
  Set<int> _bookmarkedPageIndices = const <int>{};
  StreamSubscription<int>? _bookmarkChangesSubscription;
  int? _bookmarkReturnPageIndex;
  Widget _buildViewer();

  void _needJumpTo(int pageIndex, bool animation);

  bool _noAnimation() => noAnimation(mounted ? context : null);

  bool _wheelNoAnimation() => readerWheelNoAnimation() || _noAnimation();

  void _needScrollForward() {
    final current = _currentNotifier.value;
    if (current < widget.pagesResult.pages.length - 1) {
      _needJumpTo(current + 1, !_noAnimation());
    }
  }

  void _needScrollBackward() {
    final current = _currentNotifier.value;
    if (current > 0) {
      _needJumpTo(current - 1, !_noAnimation());
    }
  }

  bool _volumeListening = false;
  late bool _fullScreen;
  late final ValueNotifier<int> _currentNotifier;
  late final ValueNotifier<int> _sliderNotifier;
  final ReaderPreviewGate _previewGate = ReaderPreviewGate();
  bool _settingsOpen = false;
  zoomable.ItemPositionsListener? _positionItems;
  zoomable.ScrollOffsetController? _positionScroll;
  List<ValueNotifier<Size?>>? _positionSizes;
  Size? _positionViewport;
  ReaderPosition? _pendingPosition;
  bool _positionLoading = false;
  bool _positionCancelled = false;
  bool _positionFrameScheduled = false;
  bool _positionApplying = false;
  int _positionLayoutRetries = 0;
  bool _readerTrimEnabled = false;
  bool _readerPagedTrimEnabled = false;
  bool _showTapZoneOverlay = false;
  Timer? _tapZoneOverlayTimer;
  Timer? _positionSettle;
  bool _nextChapterDownloaded = false;

  int get _positionItemOffset => 0;

  bool get _supportsWebToonAutoScroll => false;

  ValueListenable<bool>? get _autoScrollActiveListenable => null;

  bool get _isAutoScrollTickApplying => false;

  String get _autoScrollLabel => '自动滚动';

  String get _autoScrollPauseLabel => '暂停自动滚动';

  bool _suppressNextTapToolbarOpen = false;
  bool _sliderDragging = false;
  final ValueNotifier<Color?> _einkFlashColorNotifier = ValueNotifier<Color?>(
    null,
  );
  Timer? _einkFlashTimer;
  int _einkFlashTurnCounter = 0;
  DateTime? _lastContinuousEinkFlashAt;

  bool _consumeTapToolbarSuppression() {
    if (!_suppressNextTapToolbarOpen) return false;
    _suppressNextTapToolbarOpen = false;
    return true;
  }

  void _pauseWebToonAutoScroll() {}

  Future<void> _onOpenAutoScrollSheet() async {}

  void _onUserTouchInteraction() {}

  void _cancelEinkFlash({bool resetCounter = false}) {
    _einkFlashTimer?.cancel();
    _einkFlashTimer = null;
    if (resetCounter) {
      _einkFlashTurnCounter = 0;
    }
    if (_einkFlashColorNotifier.value != null) {
      _einkFlashColorNotifier.value = null;
    }
  }

  void _onEinkFlashEnabledChanged() {
    if (!readerEinkFlashEnabled) {
      _cancelEinkFlash(resetCounter: true);
    }
  }

  void _maybeTriggerEinkFlash(DateTime now) {
    if (!readerEinkFlashEnabled ||
        _sliderDragging ||
        _settingsOpen ||
        _positionApplying) {
      return;
    }
    final isContinuous =
        widget.readerType == ReaderType.webtoon ||
        widget.readerType == ReaderType.webToonFreeZoom;
    if (isContinuous) {
      final minGapMs = math.max(250, readerEinkFlashDurationMs);
      final lastFlashAt = _lastContinuousEinkFlashAt;
      if (lastFlashAt != null &&
          now.difference(lastFlashAt).inMilliseconds < minGapMs) {
        return;
      }
    }
    _einkFlashTurnCounter++;
    final interval = clampReaderEinkFlashInterval(readerEinkFlashInterval);
    if (_einkFlashTurnCounter < interval) {
      return;
    }
    _einkFlashTurnCounter = 0;
    if (isContinuous) {
      _lastContinuousEinkFlashAt = now;
    }
    _triggerEinkFlash();
  }

  void _triggerEinkFlash() {
    _cancelEinkFlash();
    if (!mounted || !readerEinkFlashEnabled) return;
    final durationMs = clampReaderEinkFlashDurationMs(
      readerEinkFlashDurationMs,
    );
    switch (readerEinkFlashColor) {
      case ReaderEinkFlashColor.black:
        _einkFlashColorNotifier.value = Colors.black;
        _einkFlashTimer = Timer(Duration(milliseconds: durationMs), () {
          _einkFlashTimer = null;
          if (mounted) {
            _einkFlashColorNotifier.value = null;
          }
        });
        break;
      case ReaderEinkFlashColor.white:
        _einkFlashColorNotifier.value = Colors.white;
        _einkFlashTimer = Timer(Duration(milliseconds: durationMs), () {
          _einkFlashTimer = null;
          if (mounted) {
            _einkFlashColorNotifier.value = null;
          }
        });
        break;
      case ReaderEinkFlashColor.whiteAndBlack:
        final firstHalfMs = math.max(1, durationMs ~/ 2);
        final secondHalfMs = math.max(1, durationMs - firstHalfMs);
        _einkFlashColorNotifier.value = Colors.white;
        _einkFlashTimer = Timer(Duration(milliseconds: firstHalfMs), () {
          if (!mounted || !readerEinkFlashEnabled) {
            _cancelEinkFlash();
            return;
          }
          _einkFlashColorNotifier.value = Colors.black;
          _einkFlashTimer = Timer(Duration(milliseconds: secondHalfMs), () {
            _einkFlashTimer = null;
            if (mounted) {
              _einkFlashColorNotifier.value = null;
            }
          });
        });
        break;
    }
  }

  void _onReaderChapterTransitionChanged() {
    if (mounted) setState(() {});
  }

  String get _currentChapterTitle {
    final direct = widget.comic.title.trim();
    if (direct.isNotEmpty) return direct;
    if (widget.chapterIndex >= 0 &&
        widget.chapterIndex < widget.chapters.length) {
      final title = widget.chapters[widget.chapterIndex].title.trim();
      if (title.isNotEmpty) return title;
    }
    return '第 ${widget.chapterIndex + 1} 章';
  }

  ComicSimple? get _nextChapter {
    final nextIdx = widget.chapterIndex + 1;
    if (nextIdx >= 0 && nextIdx < widget.chapters.length) {
      return widget.chapters[nextIdx];
    }
    return null;
  }

  String? get _nextChapterTitle {
    final next = _nextChapter;
    if (next != null) {
      final title = next.title.trim();
      return title.isNotEmpty ? title : '第 ${widget.chapterIndex + 2} 章';
    }
    return widget.onNextChapter != null ? '下一章' : null;
  }

  ComicSimple? get _previousChapter {
    final prevIdx = widget.chapterIndex - 1;
    if (prevIdx >= 0 && prevIdx < widget.chapters.length) {
      return widget.chapters[prevIdx];
    }
    return null;
  }

  String? get _previousChapterTitle {
    final prev = _previousChapter;
    if (prev != null) {
      final title = prev.title.trim();
      return title.isNotEmpty ? title : '第 ${widget.chapterIndex} 章';
    }
    return widget.onPreviousChapter != null ? '上一章' : null;
  }

  Future<void> _loadNextChapterDownloadStatus() async {
    final next = _nextChapter;
    if (widget.onNextChapter == null || next == null) return;
    try {
      final downloaded = await methods.completedDownloadIds(
        ids: <int>[next.id],
      );
      final isDownloaded = downloaded.contains(next.id);
      if (mounted && isDownloaded != _nextChapterDownloaded) {
        setState(() => _nextChapterDownloaded = isDownloaded);
      }
    } catch (_) {
      // Local download lookup must not block reader startup or navigation.
    }
  }

  bool get _positionEligible => readerPositionModeEligible(
    readerType: widget.readerType,
    readerDirection: widget.readerDirection,
  );

  bool get _readerTrimEligible => true;

  String? get _currentSplitHalfBadge => null;

  bool _stepGalleryPage(int delta) => false;

  void _onReaderTrimChanged() {
    if (!mounted || !_readerTrimEligible) return;
    final webtoonEnabled = readerTrimEnabled.value;
    final pagedEnabled = readerPagedTrimEnabled.value;
    if (webtoonEnabled != _readerTrimEnabled ||
        pagedEnabled != _readerPagedTrimEnabled) {
      setState(() {
        _readerTrimEnabled = webtoonEnabled;
        _readerPagedTrimEnabled = pagedEnabled;
      });
    }
  }

  void _onReaderScaleOrTapZoneChanged() {
    if (mounted) setState(() {});
  }

  void _triggerTapZoneOverlay() {
    if (!mounted ||
        currentReaderControllerType != ReaderControllerType.threeArea) {
      return;
    }
    _tapZoneOverlayTimer?.cancel();
    setState(() => _showTapZoneOverlay = true);
    _tapZoneOverlayTimer = Timer(const Duration(seconds: 2), () {
      if (mounted && _showTapZoneOverlay) {
        setState(() => _showTapZoneOverlay = false);
      }
    });
  }

  void _dismissTapZoneOverlay() {
    if (!_showTapZoneOverlay) return;
    _tapZoneOverlayTimer?.cancel();
    _tapZoneOverlayTimer = null;
    if (mounted) {
      setState(() => _showTapZoneOverlay = false);
    }
  }

  void _attachPosition(
    zoomable.ItemPositionsListener items,
    zoomable.ScrollOffsetController scroll,
    List<ValueNotifier<Size?>> sizes,
  ) {
    if (!_positionEligible) return;
    _positionLayoutRetries = 0;
    _positionItems = items;
    _positionScroll = scroll;
    _positionSizes = sizes;
    final future = widget.positionFuture;
    if (future == null) return;
    _positionLoading = true;
    future.then((saved) {
      if (!mounted) return;
      _positionLoading = false;
      if (shouldRestoreReaderPosition(
        saved: saved,
        chapterId: widget.comic.id,
        startPage: _clampedStartIndex,
        modeEligible: _positionEligible,
        explicitPageJump: _positionCancelled,
      )) {
        _positionLayoutRetries = 0;
        _pendingPosition = saved;
        _schedulePositionRestore();
      }
    });
  }

  // Called only when the viewport or a true image dimension changes.
  void _positionLayout(Size viewport) {
    if (!_positionEligible) return;
    final previous = _positionViewport;
    if (previous == viewport) return;
    if (previous != null &&
        (previous.width > previous.height) !=
            (viewport.width > viewport.height)) {
      _cancelPositionRestore();
    }
    _positionViewport = viewport;
    _schedulePositionRestore();
  }

  void _cancelPositionRestore() {
    _positionCancelled = true;
    _pendingPosition = null;
    _positionLayoutRetries = 0;
  }

  void _retryPositionRestore() {
    if (_positionLayoutRetries >= 3) {
      _cancelPositionRestore(); // Keep the public page when layout never settles.
      return;
    }
    _positionLayoutRetries++;
    _schedulePositionRestore();
  }

  void _schedulePositionRestore() {
    if (_positionFrameScheduled ||
        _positionCancelled ||
        _pendingPosition == null)
      return;
    _positionFrameScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _positionFrameScheduled = false;
      if (!mounted || _positionCancelled) return;
      final saved = _pendingPosition;
      final viewport = _positionViewport;
      final scroll = _positionScroll;
      final items = _positionItems;
      final sizes = _positionSizes;
      if (saved == null ||
          viewport == null ||
          scroll == null ||
          items == null ||
          sizes == null ||
          !scroll.hasClients ||
          saved.page >= sizes.length) {
        return;
      }
      final trueSize = sizes[saved.page].value;
      if (trueSize == null || trueSize.width <= 0 || trueSize.height <= 0)
        return;
      final frame = readerSideFrame(verticalReader: true, viewport: viewport);
      final activeGap = saved.page < sizes.length - 1
          ? webtoonPageGapExtent
          : 0.0;
      final expected =
          frame.fit(viewport.width) * trueSize.height / trueSize.width +
          activeGap;
      final itemOffset = _positionItemOffset;
      for (final item in items.itemPositions.value) {
        if (item.index != saved.page + itemOffset) continue;
        final extent =
            (item.itemTrailingEdge - item.itemLeadingEdge) * viewport.height;
        // Do not apply against the estimated placeholder or a pre-layout size.
        if ((extent - expected).abs() > 1.0) {
          _retryPositionRestore();
          return;
        }
        final pixels = scroll.pixels;
        final min = scroll.minScrollExtent;
        final max = scroll.maxScrollExtent;
        if (pixels == null || min == null) return;
        final target = readerPositionOffset(
          pixels: pixels,
          leadingEdge: item.itemLeadingEdge,
          viewportExtent: viewport.height,
          pageExtent: extent,
          fraction: saved.fraction,
          minExtent: min,
          maxExtent: max,
        );
        if (target == null) return;
        _pendingPosition = null;
        _positionApplying = true;
        scroll.jumpTo(target);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          _positionApplying = false;
          _saveSettledPosition();
        });
        return;
      }
      // The image callback can precede the positioned list's geometry update.
      _retryPositionRestore();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  double _scrollHideDragDistance = 0.0;

  bool _onPositionScroll(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    if (notification is ScrollStartNotification) {
      _scrollHideDragDistance = 0.0;
      if (notification.dragDetails != null) {
        _pauseWebToonAutoScroll();
      }
    } else if (notification is ScrollUpdateNotification) {
      if (notification.dragDetails != null &&
          !_fullScreen &&
          !_settingsOpen &&
          !_positionApplying &&
          !_isAutoScrollTickApplying) {
        final threshold = webtoonScrollHideToolbarThreshold;
        if (threshold != null) {
          _scrollHideDragDistance += (notification.scrollDelta ?? 0.0).abs();
          if (_scrollHideDragDistance >= threshold) {
            _scrollHideDragDistance = 0.0;
            unawaited(_onFullScreenChange(true));
          }
        }
      } else if (notification.dragDetails == null) {
        _scrollHideDragDistance = 0.0;
      }
    } else if (notification is ScrollEndNotification) {
      _scrollHideDragDistance = 0.0;
    }
    if (!_positionEligible) return false;
    if (notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      _cancelPositionRestore();
    }
    if (notification is ScrollEndNotification) {
      _positionSettle?.cancel();
      _positionSettle = Timer(
        const Duration(milliseconds: 180),
        _saveSettledPosition,
      );
    }
    return false;
  }

  void _saveSettledPosition({bool force = false}) {
    if (!_positionEligible ||
        (!force && _positionLoading) ||
        _pendingPosition != null ||
        _positionApplying) {
      return;
    }
    final viewport = _positionViewport;
    final sizes = _positionSizes;
    final positions = _positionItems?.itemPositions.value;
    if (viewport == null || sizes == null || positions == null) return;
    final itemOffset = _positionItemOffset;
    zoomable.ItemPosition? leading;
    int? leadingPageIndex;
    for (final item in positions) {
      final pageIndex = item.index - itemOffset;
      if (pageIndex < 0 ||
          pageIndex >= sizes.length ||
          item.itemTrailingEdge <= 0 ||
          item.itemLeadingEdge >= 1) {
        continue;
      }
      if (leading == null || pageIndex < leadingPageIndex!) {
        leading = item;
        leadingPageIndex = pageIndex;
      }
    }
    if (leading == null ||
        leadingPageIndex == null ||
        sizes[leadingPageIndex].value == null) {
      return;
    }
    final extent =
        (leading.itemTrailingEdge - leading.itemLeadingEdge) * viewport.height;
    final fraction = readerPositionFraction(
      leadingEdge: leading.itemLeadingEdge,
      viewportExtent: viewport.height,
      pageExtent: extent,
    );
    final position = ReaderPosition(
      chapterId: widget.comic.id,
      page: leadingPageIndex,
      fraction: (fraction * 1000000).round() / 1000000,
    );
    unawaited(
      reader_history
          .saveReaderPosition(
            widget.comic.id,
            position.page,
            widget.readerType.name,
            widget.readerDirection.name,
            position.encode(),
          )
          .catchError((_) {}),
    );
  }

  Widget _positionNotifications(Widget child) =>
      NotificationListener<ScrollNotification>(
        onNotification: _onPositionScroll,
        child: Listener(
          onPointerDown: (_) => _onUserTouchInteraction(),
          onPointerSignal: (_) {
            _onUserTouchInteraction();
            _cancelPositionRestore();
          },
          child: child,
        ),
      );
  ModalRoute<dynamic>? _modalRoute;
  final ReaderPressZoomController _pressZoomController =
      ReaderPressZoomController();

  bool get _systemBarsHidden => _fullScreen && readerFullscreenNotifier.value;

  void _syncSystemUiOverlays() {
    if (!_supportsSystemUiMode()) return;
    SystemChrome.setEnabledSystemUIMode(
      SystemUiMode.manual,
      overlays: _systemBarsHidden
          ? const <SystemUiOverlay>[]
          : SystemUiOverlay.values,
    );
  }

  EdgeInsets _pressZoomVisibleInsets({bool reservesBottomBar = false}) {
    final mediaPadding = MediaQuery.paddingOf(context);
    if (_fullScreen) {
      if (!_systemBarsHidden && reservesBottomBar) {
        return EdgeInsets.fromLTRB(mediaPadding.left, 0, mediaPadding.right, 0);
      }
      return mediaPadding;
    }
    final appBarInset = math.max(
      0.0,
      mediaPadding.top + kToolbarHeight - _appBarHeight(),
    );
    final bottomInset = reservesBottomBar
        ? mediaPadding.bottom
        : _bottomBarHeight() + mediaPadding.bottom;
    final leftInset = currentReaderSliderPosition == ReaderSliderPosition.left
        ? mediaPadding.left + _kReaderSideSliderWidth
        : mediaPadding.left;
    final rightInset = currentReaderSliderPosition == ReaderSliderPosition.right
        ? mediaPadding.right + _kReaderSideSliderWidth
        : mediaPadding.right;
    return EdgeInsets.fromLTRB(leftInset, appBarInset, rightInset, bottomInset);
  }

  Widget _wrapPressZoom(Widget child, {bool reservesBottomBar = false}) {
    return ReaderPressZoom(
      controller: _pressZoomController,
      visibleInsets: _pressZoomVisibleInsets(
        reservesBottomBar: reservesBottomBar,
      ),
      child: child,
    );
  }

  List<_ReaderPageOption> _currentPageOptions() {
    final pages = widget.pagesResult.pages;
    if (pages.isEmpty) return const <_ReaderPageOption>[];
    final index = _currentNotifier.value.clamp(0, pages.length - 1);
    return <_ReaderPageOption>[
      _ReaderPageOption(
        pageIndex: index,
        url: pages[index].url,
        label: '第 ${index + 1} 页',
      ),
    ];
  }

  Future<String> _resolvePageLocalPath(String pageUrl) async {
    if (!isOfflineDownloadUrl(pageUrl) && mounted) {
      final aiState = AiReaderScope.of(context);
      final colorUrl = aiState?.colorUrlFor(pageUrl);
      if (colorUrl != null && colorUrl.trim().isNotEmpty) {
        try {
          final colored = await image_cache.cacheImage(
            host: host_config.host,
            url: colorUrl,
            ignoreFormat: true,
            allowAiColorSource: true,
          );
          if (File(colored.localPath).existsSync()) {
            return colored.localPath;
          }
        } catch (_) {
          // Fall back to the original page image below.
        }
      }
    }
    final resolved = await methods.cacheImage(pageUrl, ignoreFormat: true);
    return resolved.localPath;
  }

  Future<bool> _previewCurrentPageImageOnce() async {
    final options = _currentPageOptions();
    if (options.isEmpty || !mounted) return true;
    _ReaderPageOption? selected;
    if (options.length == 1) {
      selected = options.first;
    } else {
      final picked = await chooseEntity<_ReaderPageOption>(
        context,
        '选择要预览的图片',
        options
            .map((option) => Entity<_ReaderPageOption>(option.label, option))
            .toList(growable: false),
      );
      selected = picked?.value;
    }
    if (selected == null || !mounted) return true;
    try {
      final filePath = await _resolvePageLocalPath(selected.url);
      if (!mounted) return true;
      if (!File(filePath).existsSync()) return false;
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (BuildContext context) => FilePhotoViewScreen(filePath),
        ),
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> _previewCurrentPageImage() async {
    if (!mounted || !_previewGate.tryEnter()) return false;
    _cancelPositionRestore();
    try {
      while (mounted) {
        final ok = await _previewCurrentPageImageOnce();
        if (ok || !mounted) return ok;
        final retry = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('预览失败'),
            content: const Text('图片尚未加载完成。'),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: const Text('取消'),
              ),
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: const Text('重试'),
              ),
            ],
          ),
        );
        if (retry != true || !mounted) return false;
      }
      return false;
    } finally {
      _previewGate.leave();
    }
  }

  int get _clampedStartIndex {
    final len = widget.pagesResult.pages.length;
    if (len <= 0) return 0;
    return widget.startIndex.clamp(0, len - 1);
  }

  int? _currentPageNumberOrNull() {
    final len = widget.pagesResult.pages.length;
    final current = _currentNotifier.value;
    if (len <= 0 || current < 0 || current >= len) {
      return null;
    }
    return current + 1;
  }

  int? _leadingPageIndex(Iterable<zoomable.ItemPosition> positions) {
    final pageCount = widget.pagesResult.pages.length;
    final itemOffset = _positionItemOffset;
    int? minIndex;
    for (final pos in positions) {
      final pageIndex = pos.index - itemOffset;
      if (pageIndex >= 0 && pageIndex < pageCount) {
        if (minIndex == null || pageIndex < minIndex) {
          minIndex = pageIndex;
        }
      }
    }
    return minIndex;
  }

  Size _computeWebToonRenderSize({
    required Size? trueSize,
    required BoxConstraints constraints,
    required bool vertical,
    required ReaderSideFrame frame,
    required double horizontalMaxHeight,
  }) {
    if (trueSize != null && trueSize.width > 0 && trueSize.height > 0) {
      if (vertical) {
        final contentWidth = math.max(1.0, frame.fit(constraints.maxWidth));
        return Size(
          contentWidth,
          math.max(1.0, contentWidth * trueSize.height / trueSize.width),
        );
      } else {
        final maxHeight = math.max(1.0, frame.fit(horizontalMaxHeight));
        return Size(
          math.max(1.0, maxHeight * trueSize.width / trueSize.height),
          maxHeight,
        );
      }
    }
    if (vertical) {
      final contentWidth = math.max(1.0, frame.fit(constraints.maxWidth));
      final viewportHeight = constraints.maxHeight > 0
          ? constraints.maxHeight
          : contentWidth;
      final estimatedHeight = math.min(
        contentWidth * coverHeight / coverWidth,
        viewportHeight,
      );
      return Size(contentWidth, math.max(1.0, estimatedHeight));
    } else {
      final maxHeight = math.max(1.0, frame.fit(horizontalMaxHeight));
      final viewportWidth = constraints.maxWidth > 0
          ? constraints.maxWidth
          : maxHeight;
      final estimatedWidth = math.min(
        maxHeight * coverWidth / coverHeight,
        viewportWidth,
      );
      return Size(math.max(1.0, estimatedWidth), maxHeight);
    }
  }

  Future<void> _onFullScreenChange(bool fullScreen) async {
    if (!mounted) return;
    _pressZoomController.cancel(immediate: true);
    widget.onFullScreenChanged?.call(fullScreen);
    setState(() {
      _fullScreen = fullScreen;
    });
    _syncSystemUiOverlays();
  }

  void _onCurrentChange(int index, {int? pendingImageRequests}) {
    if (!mounted) return;
    final len = widget.pagesResult.pages.length;
    if (len <= 0) return;
    final clamped = index.clamp(0, len - 1);
    final previous = _currentNotifier.value;
    if (clamped != previous) {
      final now = DateTime.now();
      final previousAt = _lastPageChangeAt;
      final delta = clamped > previous ? 1.0 : -1.0;
      _lastPageChangeAt = now;
      if (previousAt != null) {
        _prefetch.updateMotion(
          deltaPixels: delta * 1000,
          elapsed: now.difference(previousAt),
        );
      }
      _prefetch.prefetchPages(
        pageUrls: _pageUrls,
        currentIndex: clamped,
        direction: delta > 0
            ? ReaderPrefetchDirection.forward
            : ReaderPrefetchDirection.reverse,
        pendingImageRequests: pendingImageRequests ?? _visibleImagePressure,
        approachingEnd: len - clamped <= 3,
        nextChapterLoader: widget.nextChapterLoader,
      );
      _currentNotifier.value = clamped;
      _sliderNotifier.value = clamped;
      widget.onProgress(clamped);
      _maybeTriggerEinkFlash(now);
    }
  }

  @override
  void initState() {
    _prefetch = ReaderPrefetchController(networkPolicy: feedNetwork);
    _pageUrls = List<String>.unmodifiable(
      widget.pagesResult.pages.map((page) => page.url),
    );
    _fullScreen = widget.fullScreenOnInit;
    if (_systemBarsHidden && _supportsSystemUiMode()) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual, overlays: []);
    }
    final initialIndex = _clampedStartIndex;
    _currentNotifier = ValueNotifier<int>(initialIndex);
    _sliderNotifier = ValueNotifier<int>(initialIndex);
    _readerControllerSubscription = _readerControllerEvent.stream.listen(
      _onPageControl,
    );
    volumeControllerNotifier.addListener(_syncVolumeListen);
    _syncVolumeListen();
    readerBackgroundNotifier.addListener(_onReaderBackgroundChanged);
    readerSideInsetListenable.addListener(_onSideInsetChanged);
    readerScaleTypeNotifier.addListener(_onReaderScaleOrTapZoneChanged);
    readerLandscapeZoomNotifier.addListener(_onReaderScaleOrTapZoneChanged);
    readerZoomStartNotifier.addListener(_onReaderScaleOrTapZoneChanged);
    readerControllerTypeNotifier.addListener(_onReaderScaleOrTapZoneChanged);
    readerTapZonePresetNotifier.addListener(_onReaderScaleOrTapZoneChanged);
    readerTapZoneInvertNotifier.addListener(_onReaderScaleOrTapZoneChanged);
    readerEinkFlashEnabledNotifier.addListener(_onEinkFlashEnabledChanged);
    webtoonPageGapNotifier.addListener(_onWebToonPageGapChanged);
    readerShowChapterTransitionNotifier.addListener(
      _onReaderChapterTransitionChanged,
    );
    readerFullscreenNotifier.addListener(_onReaderFullscreenChanged);
    if (widget.onNextChapter != null && _nextChapter != null) {
      unawaited(_loadNextChapterDownloadStatus());
    }
    if (_readerTrimEligible) {
      _readerTrimEnabled = readerTrimEnabled.value;
      _readerPagedTrimEnabled = readerPagedTrimEnabled.value;
      readerTrimEnabled.addListener(_onReaderTrimChanged);
      readerPagedTrimEnabled.addListener(_onReaderTrimChanged);
    }
    if ((readerTapZoneShowOverlayOnStart || widget.previewTapZoneOnInit) &&
        currentReaderControllerType == ReaderControllerType.threeArea) {
      _showTapZoneOverlay = true;
      _tapZoneOverlayTimer = Timer(const Duration(seconds: 2), () {
        if (mounted && _showTapZoneOverlay) {
          setState(() => _showTapZoneOverlay = false);
        }
      });
    }
    _bookmarkChangesSubscription = methods.readerBookmarkChanges.listen((
      int comicId,
    ) {
      if (comicId == widget.comic.id) {
        unawaited(_refreshBookmarks());
      }
    });
    unawaited(_refreshBookmarks());
    super.initState();
  }

  Future<void> _refreshBookmarks() async {
    try {
      final loaded = await methods.loadReaderBookmarks(widget.comic.id);
      if (!mounted) return;
      setState(() {
        _bookmarks = loaded;
        _bookmarkedPageIndices = loaded.map((b) => b.pageIndex).toSet();
      });
    } catch (_) {
      // Storage may not be initialized in isolated widget tests.
    }
  }

  Future<void> _onToggleCurrentBookmark() async {
    if (!mounted || widget.pagesResult.pages.isEmpty) return;
    final pageIndex = _currentNotifier.value.clamp(
      0,
      widget.pagesResult.pages.length - 1,
    );
    try {
      final added = await methods.toggleReaderBookmark(
        widget.comic.id,
        pageIndex,
      );
      if (!mounted) return;
      await _refreshBookmarks();
      if (!mounted) return;
      final messenger = ScaffoldMessenger.maybeOf(context);
      messenger?.hideCurrentSnackBar();
      messenger?.showSnackBar(
        SnackBar(
          content: Text(
            added ? '已添加第 ${pageIndex + 1} 页书签' : '已取消第 ${pageIndex + 1} 页书签',
          ),
          duration: const Duration(milliseconds: 1400),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } catch (_) {
      // Ignore if local storage is unavailable.
    }
  }

  Future<void> _onOpenBookmarksSheet() async {
    if (_settingsOpen || !mounted) return;
    _pauseWebToonAutoScroll();
    _pressZoomController.cancel(immediate: true);
    _settingsOpen = true;
    await _refreshBookmarks();
    if (!mounted) {
      _settingsOpen = false;
      return;
    }
    try {
      await showReaderDarkBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        builder: (BuildContext sheetContext) {
          return _ReaderBookmarksSheet(
            comicId: widget.comic.id,
            pageCount: widget.pagesResult.pages.length,
            currentPageIndex: _currentNotifier.value,
            returnPageIndex: _bookmarkReturnPageIndex,
            initialBookmarks: _bookmarks,
            onJumpToBookmark: (int targetPage) {
              final current = _currentNotifier.value;
              if (targetPage != current) {
                _bookmarkReturnPageIndex ??= current;
                _needJumpTo(targetPage, !_noAnimation());
              }
              Navigator.of(sheetContext).pop();
            },
            onReturnToProgress: () {
              final returnPage = _bookmarkReturnPageIndex;
              if (returnPage != null) {
                setState(() {
                  _bookmarkReturnPageIndex = null;
                });
                _needJumpTo(returnPage, !_noAnimation());
              }
              Navigator.of(sheetContext).pop();
            },
          );
        },
      );
    } finally {
      _settingsOpen = false;
      if (mounted) {
        unawaited(_refreshBookmarks());
      }
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _modalRoute = ModalRoute.of(context);
    final route = ModalRoute.of<void>(context);
    if (route != null && !identical(route, _prefetchRoute)) {
      if (_prefetchRoute != null) routeObserver.unsubscribe(this);
      _prefetchRoute = route;
      routeObserver.subscribe(this, route);
    }
  }

  @override
  void didPushNext() => _prefetch.setActive(false);

  @override
  void didPopNext() => _prefetch.setActive(true);

  void _onSideInsetChanged() {
    if (mounted) setState(() {});
  }

  void _onReaderBackgroundChanged() {
    if (mounted) setState(() {});
  }

  void _onWebToonPageGapChanged() {
    if (mounted) setState(() {});
  }

  void _onReaderFullscreenChanged() {
    if (!mounted) return;
    _syncSystemUiOverlays();
    setState(() {});
  }

  Color get _readerBackgroundColor => resolveReaderBackgroundColor(context);

  void _syncVolumeListen() {
    final shouldListen = volumeControllerNotifier.value;
    if (shouldListen == _volumeListening) {
      return;
    }
    _volumeListening = shouldListen;
    if (shouldListen) {
      addVolumeListen();
    } else {
      delVolumeListen();
    }
  }

  @override
  void dispose() {
    _positionSettle?.cancel();
    _positionSettle = null;
    _tapZoneOverlayTimer?.cancel();
    _tapZoneOverlayTimer = null;
    _cancelEinkFlash(resetCounter: true);
    _einkFlashColorNotifier.dispose();
    _modalRoute = null;
    if (_prefetchRoute != null) routeObserver.unsubscribe(this);
    _prefetchRoute = null;
    _prefetch.dispose();
    readerBackgroundNotifier.removeListener(_onReaderBackgroundChanged);
    readerSideInsetListenable.removeListener(_onSideInsetChanged);
    readerScaleTypeNotifier.removeListener(_onReaderScaleOrTapZoneChanged);
    readerLandscapeZoomNotifier.removeListener(_onReaderScaleOrTapZoneChanged);
    readerZoomStartNotifier.removeListener(_onReaderScaleOrTapZoneChanged);
    readerControllerTypeNotifier.removeListener(_onReaderScaleOrTapZoneChanged);
    readerTapZonePresetNotifier.removeListener(_onReaderScaleOrTapZoneChanged);
    readerTapZoneInvertNotifier.removeListener(_onReaderScaleOrTapZoneChanged);
    readerEinkFlashEnabledNotifier.removeListener(_onEinkFlashEnabledChanged);
    webtoonPageGapNotifier.removeListener(_onWebToonPageGapChanged);
    readerShowChapterTransitionNotifier.removeListener(
      _onReaderChapterTransitionChanged,
    );
    readerFullscreenNotifier.removeListener(_onReaderFullscreenChanged);
    if (_readerTrimEligible) {
      readerTrimEnabled.removeListener(_onReaderTrimChanged);
      readerPagedTrimEnabled.removeListener(_onReaderTrimChanged);
    }
    _readerControllerSubscription?.cancel();
    _readerControllerSubscription = null;
    _bookmarkChangesSubscription?.cancel();
    _bookmarkChangesSubscription = null;
    volumeControllerNotifier.removeListener(_syncVolumeListen);
    if (_volumeListening) {
      _volumeListening = false;
      delVolumeListen();
    }
    _currentNotifier.dispose();
    _sliderNotifier.dispose();
    super.dispose();
  }

  void _onPageControl(String event) {
    if (!mounted || widget.pagesResult.pages.isEmpty) {
      return;
    }
    if (_modalRoute?.isCurrent == false) {
      return;
    }
    _pressZoomController.cancel(immediate: true);
    _pauseWebToonAutoScroll();
    final isWebToonReader =
        widget.readerType == ReaderType.webtoon ||
        widget.readerType == ReaderType.webToonFreeZoom;
    final current = _currentNotifier.value;
    final pageCount = widget.pagesResult.pages.length;
    switch (event) {
      case "UP":
        if (isWebToonReader &&
            currentWebToonScrollMode == WebToonScrollMode.screen) {
          _needScrollBackward();
          break;
        }
        if (_stepGalleryPage(-1)) {
          break;
        }
        if (widget.readerType == ReaderType.twoPageGallery) {
          final currentSpread = twoPageToSpread(
            current,
            pageCount,
            singleCover: widget.twoPageSingleCover,
          );
          if (currentSpread > 0) {
            final targetPage = twoPageSpreadFirstPage(
              currentSpread - 1,
              pageCount,
              singleCover: widget.twoPageSingleCover,
            );
            _needJumpTo(targetPage, !_noAnimation());
          }
          break;
        }
        if (current > 0) {
          var target = current - 1;
          if (target < 0) target = 0;
          _needJumpTo(target, !_noAnimation());
        }
        break;
      case "DOWN":
        if (isWebToonReader &&
            currentWebToonScrollMode == WebToonScrollMode.screen) {
          _needScrollForward();
          break;
        }
        if (_stepGalleryPage(1)) {
          break;
        }
        if (widget.readerType == ReaderType.twoPageGallery) {
          final spreadCount = twoPageSpreadCount(
            pageCount,
            singleCover: widget.twoPageSingleCover,
          );
          final currentSpread = twoPageToSpread(
            current,
            pageCount,
            singleCover: widget.twoPageSingleCover,
          );
          if (currentSpread + 1 < spreadCount) {
            final targetPage = twoPageSpreadFirstPage(
              currentSpread + 1,
              pageCount,
              singleCover: widget.twoPageSingleCover,
            );
            _needJumpTo(targetPage, !_noAnimation());
          }
          break;
        }
        if (current < pageCount - 1) {
          var target = current + 1;
          final max = pageCount - 1;
          if (target > max) target = max;
          _needJumpTo(target, !_noAnimation());
        }
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final stack = Stack(
      children: [
        _buildControllerBody(),
        ReaderTapZoneOverlay(
          visible: _showTapZoneOverlay,
          preset: currentReaderTapZonePreset,
          invert: currentReaderTapZoneInvert,
          direction: widget.readerDirection,
          reduceMotion: _noAnimation(),
        ),
        IgnorePointer(child: _buildFullScreenPageFloating()),
      ],
    );
    if (!_showTapZoneOverlay) {
      return stack;
    }
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _dismissTapZoneOverlay(),
      child: stack,
    );
  }

  Widget _buildDimOverlay() {
    return Positioned.fill(
      child: IgnorePointer(
        child: AnimatedBuilder(
          animation: readerDimOverlayListenable,
          builder: (BuildContext context, Widget? child) {
            final overlayColor = resolveReaderDimOverlayColor();
            if (overlayColor == null) {
              return const SizedBox.shrink();
            }
            return ColoredBox(
              key: const ValueKey<String>('reader_dim_overlay'),
              color: overlayColor,
            );
          },
        ),
      ),
    );
  }

  Widget _buildEinkFlashOverlay() {
    return Positioned.fill(
      child: IgnorePointer(
        child: ValueListenableBuilder<Color?>(
          valueListenable: _einkFlashColorNotifier,
          builder: (BuildContext context, Color? flashColor, Widget? _) {
            if (flashColor == null) {
              return const SizedBox.shrink();
            }
            return ColoredBox(
              key: const ValueKey<String>('reader_eink_flash_overlay'),
              color: flashColor,
            );
          },
        ),
      ),
    );
  }

  Widget _buildControllerBody() {
    switch (currentReaderControllerType) {
      // 按钮
      case ReaderControllerType.controller:
        return Stack(
          children: [
            _buildViewer(),
            _buildDimOverlay(),
            _buildEinkFlashOverlay(),
            _buildBar(_buildFullScreenControllerStackItem()),
          ],
        );
      case ReaderControllerType.touchOnce:
        return Stack(
          children: [
            _buildTouchOnceControllerAction(_buildViewer()),
            _buildDimOverlay(),
            _buildEinkFlashOverlay(),
            _buildBar(Container()),
          ],
        );
      case ReaderControllerType.touchDouble:
        return Stack(
          children: [
            _buildTouchDoubleControllerAction(_buildViewer()),
            _buildDimOverlay(),
            _buildEinkFlashOverlay(),
            _buildBar(Container()),
          ],
        );
      case ReaderControllerType.touchDoubleOnceNext:
        return Stack(
          children: [
            _buildTouchDoubleOnceNextControllerAction(_buildViewer()),
            _buildDimOverlay(),
            _buildEinkFlashOverlay(),
            _buildBar(Container()),
          ],
        );
      case ReaderControllerType.threeArea:
        return Stack(
          children: [
            _buildThreeAreaControllerAction(_buildViewer()),
            _buildDimOverlay(),
            _buildEinkFlashOverlay(),
            _buildBar(Container()),
          ],
        );
    }
  }

  Widget _buildFullScreenPageFloating() {
    if (!_fullScreen) {
      return const SizedBox.shrink();
    }
    return ValueListenableBuilder<int>(
      valueListenable: fullScreenStatusConfigVersion,
      builder: (BuildContext context, int _, Widget? _) {
        if (!fullScreenHasAnyStatusIndicator) {
          return const SizedBox.shrink();
        }
        final showPage =
            fullScreenShowPageNumber && widget.pagesResult.pages.isNotEmpty;
        final showClock = fullScreenShowClock;
        final showBattery = fullScreenShowBattery;
        if (!showPage && !showClock && !showBattery) {
          return const SizedBox.shrink();
        }

        Alignment alignment;
        EdgeInsets margin;
        switch (fullScreenPageNumberPosition) {
          case FullScreenPageNumberPosition.topLeft:
            alignment = Alignment.topLeft;
            margin = const EdgeInsets.only(top: 14, left: 10);
            break;
          case FullScreenPageNumberPosition.bottomLeft:
            alignment = Alignment.bottomLeft;
            margin = const EdgeInsets.only(bottom: 14, left: 10);
            break;
          case FullScreenPageNumberPosition.topRight:
            alignment = Alignment.topRight;
            margin = const EdgeInsets.only(top: 14, right: 10);
            break;
          case FullScreenPageNumberPosition.bottomRight:
            alignment = Alignment.bottomRight;
            margin = const EdgeInsets.only(bottom: 14, right: 10);
            break;
        }

        return SafeArea(
          child: Align(
            alignment: alignment,
            child: Padding(
              padding: margin,
              child: _FullScreenStatusPill(
                currentNotifier: _currentNotifier,
                pageCount: widget.pagesResult.pages.length,
                halfBadgeProvider: () => _currentSplitHalfBadge,
                showPageNumber: showPage,
                showClock: showClock,
                showBattery: showBattery,
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildFullScreenControllerStackItem() {
    if (!_fullScreen) {
      return Container();
    }
    final isRight = currentReaderSliderPosition == ReaderSliderPosition.right;
    final label = _fullScreen ? '退出全屏' : '进入全屏';
    final borderRadius = isRight
        ? const BorderRadius.only(
            topLeft: Radius.circular(10),
            bottomLeft: Radius.circular(10),
          )
        : const BorderRadius.only(
            topRight: Radius.circular(10),
            bottomRight: Radius.circular(10),
          );
    return SafeArea(
      child: Align(
        alignment: isRight ? Alignment.bottomRight : Alignment.bottomLeft,
        child: Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Tooltip(
            message: label,
            excludeFromSemantics: true,
            child: Semantics(
              container: true,
              button: true,
              label: label,
              child: Material(
                color: const Color(0x88000000),
                borderRadius: borderRadius,
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  key: const ValueKey<String>('reader_fullscreen_exit_pill'),
                  borderRadius: borderRadius,
                  onTap: () {
                    _onFullScreenChange(!_fullScreen);
                  },
                  child: Container(
                    constraints: const BoxConstraints(
                      minWidth: _kReaderTouchTargetSize,
                      minHeight: _kReaderTouchTargetSize,
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 9,
                    ),
                    child: Icon(
                      _fullScreen
                          ? Icons.fullscreen_exit
                          : Icons.fullscreen_outlined,
                      size: 30,
                      color: Colors.white,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTouchOnceControllerAction(Widget child) {
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: () {
        if (_consumeTapToolbarSuppression()) return;
        _onFullScreenChange(!_fullScreen);
      },
      child: child,
    );
  }

  Widget _buildTouchDoubleControllerAction(Widget child) {
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onDoubleTap: () {
        _onFullScreenChange(!_fullScreen);
      },
      child: child,
    );
  }

  Widget _buildTouchDoubleOnceNextControllerAction(Widget child) {
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: () {
        _readerControllerEvent.add("DOWN");
      },
      onDoubleTap: () {
        _onFullScreenChange(!_fullScreen);
      },
      child: child,
    );
  }

  Widget _buildThreeAreaControllerAction(Widget child) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        return GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTapUp: (TapUpDetails details) {
            if (_pressZoomController.isActive ||
                _pressZoomController.isTransforming) {
              return;
            }
            if (_showTapZoneOverlay) {
              _dismissTapZoneOverlay();
              return;
            }
            final width = constraints.maxWidth;
            final height = constraints.maxHeight;
            if (width <= 0 || height <= 0) return;
            final pos = details.localPosition;
            final action = resolveTapZoneAction(
              nx: pos.dx / width,
              ny: pos.dy / height,
              preset: currentReaderTapZonePreset,
              invert: currentReaderTapZoneInvert,
              direction: widget.readerDirection,
            );
            switch (action) {
              case ReaderTapZoneAction.prev:
                _readerControllerEvent.add("UP");
                break;
              case ReaderTapZoneAction.next:
                _readerControllerEvent.add("DOWN");
                break;
              case ReaderTapZoneAction.menu:
                if (_consumeTapToolbarSuppression()) return;
                _onFullScreenChange(!_fullScreen);
                break;
              case ReaderTapZoneAction.none:
                break;
            }
          },
          child: child,
        );
      },
    );
  }

  Widget _buildAiFailureDock() {
    return Builder(
      builder: (BuildContext dockContext) {
        final aiState = AiReaderScope.of(dockContext);
        if (aiState == null || aiState.pageFailures.isEmpty) {
          return const SizedBox.shrink();
        }
        return ValueListenableBuilder<int>(
          valueListenable: _currentNotifier,
          builder: (BuildContext context, int current, Widget? _) {
            final pages = widget.pagesResult.pages;
            if (pages.isEmpty) return const SizedBox.shrink();
            final options = _currentPageOptions();
            String? failingUrl;
            for (final option in options) {
              if (aiState.failuresFor(option.url).isNotEmpty) {
                failingUrl = option.url;
                break;
              }
            }
            if (failingUrl == null) {
              final idx = current.clamp(0, pages.length - 1).toInt();
              final url = pages[idx].url;
              if (aiState.failuresFor(url).isNotEmpty) {
                failingUrl = url;
              }
            }
            if (failingUrl == null) return const SizedBox.shrink();
            return SafeArea(
              top: _fullScreen,
              bottom: false,
              child: Align(
                alignment: Alignment.topCenter,
                child: Padding(
                  key: const ValueKey<String>('reader_ai_failure_dock'),
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 420),
                    child: ReaderPressZoomExclude(
                      controller: _pressZoomController,
                      child: AiPageFailureNotice(url: failingUrl),
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildBar(Widget child) {
    final isBottom = currentReaderSliderPosition == ReaderSliderPosition.bottom;
    final body = Stack(
      children: [
        child,
        if (!isBottom)
          if (currentReaderSliderPosition == ReaderSliderPosition.left)
            _buildSliderLeft()
          else
            _buildSliderRight(),
        _buildAiFailureDock(),
      ],
    );
    return Column(
      children: [
        _buildAppBar(),
        Expanded(child: body),
        ..._buildBottomChrome(includeSlider: isBottom),
      ],
    );
  }

  Widget _buildBottomChapterButton({
    required Key buttonKey,
    required IconData icon,
    required String label,
    required VoidCallback onTap,
  }) {
    return Tooltip(
      message: label,
      excludeFromSemantics: true,
      child: Semantics(
        container: true,
        button: true,
        label: label,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            key: buttonKey,
            borderRadius: BorderRadius.circular(6),
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                minWidth: _kReaderTouchTargetSize,
                maxWidth: 52,
                minHeight: _kReaderTouchTargetSize,
                maxHeight: _kReaderBottomBarHeight,
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                child: ExcludeSemantics(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(icon, color: Colors.white, size: 20),
                        Text(
                          label,
                          maxLines: 1,
                          softWrap: false,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 10,
                            height: 1.1,
                          ),
                        ),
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
  }

  bool _shouldPlaceAutoScrollInAppBar(double availableWidth) {
    if (!_supportsWebToonAutoScroll || _autoScrollActiveListenable == null) {
      return false;
    }
    final hasChapterButtons =
        widget.onNextChapter != null || widget.onPreviousChapter != null;
    return hasChapterButtons && availableWidth < 360;
  }

  Widget _buildAutoScrollControlButton({
    double minWidth = 40,
    bool inAppBar = false,
  }) {
    final autoScrollListenable = _autoScrollActiveListenable;
    if (!_supportsWebToonAutoScroll || autoScrollListenable == null) {
      return const SizedBox.shrink();
    }
    return ValueListenableBuilder<bool>(
      valueListenable: autoScrollListenable,
      builder: (BuildContext context, bool active, Widget? _) {
        final theme = Theme.of(context);
        final foreground = inAppBar
            ? (IconTheme.of(context).color ??
                  theme.appBarTheme.foregroundColor ??
                  theme.colorScheme.onSurface)
            : Colors.white;
        final label = active ? _autoScrollPauseLabel : _autoScrollLabel;
        return Tooltip(
          message: label,
          excludeFromSemantics: true,
          child: Semantics(
            container: true,
            button: true,
            label: label,
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                key: const ValueKey<String>('reader_bottom_autoscroll_button'),
                borderRadius: BorderRadius.circular(20),
                onTap: () {
                  if (active) {
                    _pauseWebToonAutoScroll();
                  } else {
                    unawaited(_onOpenAutoScrollSheet());
                  }
                },
                onLongPress: () {
                  unawaited(_onOpenAutoScrollSheet());
                },
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    minWidth: minWidth,
                    minHeight: 45,
                  ),
                  child: Center(
                    child: Container(
                      key: active
                          ? const ValueKey<String>(
                              'reader_autoscroll_active_pill',
                            )
                          : null,
                      width: 34,
                      height: 34,
                      decoration: active
                          ? BoxDecoration(
                              color: foreground.withValues(alpha: 0.18),
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: foreground.withValues(alpha: 0.48),
                              ),
                            )
                          : null,
                      child: Icon(
                        active
                            ? Icons.pause_circle_filled
                            : Icons.play_circle_outline,
                        size: 21,
                        color: foreground,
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

  List<Widget> _buildBottomChrome({required bool includeSlider}) {
    if (_fullScreen) {
      return const <Widget>[];
    }
    final pageCount = widget.pagesResult.pages.length;
    final isRtl = widget.readerDirection == ReaderDirection.rightToLeft;

    Widget? leftChapterButton;
    Widget? rightChapterButton;
    if (isRtl) {
      if (widget.onNextChapter != null) {
        leftChapterButton = _buildBottomChapterButton(
          buttonKey: const ValueKey<String>('reader_bottom_next_chapter'),
          icon: Icons.skip_previous_outlined,
          label: '下一章',
          onTap: _onNextOrClose,
        );
      }
      if (widget.onPreviousChapter != null) {
        rightChapterButton = _buildBottomChapterButton(
          buttonKey: const ValueKey<String>('reader_bottom_prev_chapter'),
          icon: Icons.skip_next_outlined,
          label: '上一章',
          onTap: _onPreviousChapter,
        );
      }
    } else {
      if (widget.onPreviousChapter != null) {
        leftChapterButton = _buildBottomChapterButton(
          buttonKey: const ValueKey<String>('reader_bottom_prev_chapter'),
          icon: Icons.skip_previous_outlined,
          label: '上一章',
          onTap: _onPreviousChapter,
        );
      }
      if (widget.onNextChapter != null) {
        rightChapterButton = _buildBottomChapterButton(
          buttonKey: const ValueKey<String>('reader_bottom_next_chapter'),
          icon: Icons.skip_next_outlined,
          label: '下一章',
          onTap: _onNextOrClose,
        );
      }
    }

    Widget buildPageIndicator({required bool compact}) {
      final indicatorText = ValueListenableBuilder<int>(
        valueListenable: _currentNotifier,
        builder: (BuildContext context, int current, Widget? _) {
          final currentPage = (current + 1).clamp(1, pageCount);
          return Text(
            '$currentPage/$pageCount',
            key: const ValueKey<String>('reader_bottom_page_indicator'),
            maxLines: 1,
            softWrap: false,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 12,
              fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
            ),
          );
        },
      );
      final indicatorMaxWidth = compact ? 40.0 : 56.0;
      if (pageCount <= 1) {
        return ConstrainedBox(
          constraints: BoxConstraints(maxWidth: indicatorMaxWidth),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerRight,
            child: indicatorText,
          ),
        );
      }
      return Tooltip(
        message: '跳转页码',
        excludeFromSemantics: true,
        child: Semantics(
          container: true,
          button: true,
          label: '跳转页码',
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              key: const ValueKey<String>('reader_bottom_page_jump_button'),
              borderRadius: BorderRadius.circular(10),
              onTap: _onOpenPageJumpDialog,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: indicatorMaxWidth,
                  minHeight: 32,
                ),
                child: Container(
                  padding: EdgeInsets.only(
                    left: compact ? 2 : 5,
                    right: compact ? 2 : 3,
                    top: 4,
                    bottom: 4,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerRight,
                    child: indicatorText,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return <Widget>[
      LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final placeAutoScrollInAppBar = _shouldPlaceAutoScrollInAppBar(
            constraints.maxWidth,
          );
          final showAutoScrollInBottom =
              _supportsWebToonAutoScroll &&
              _autoScrollActiveListenable != null &&
              !placeAutoScrollInAppBar;
          return Container(
            color: const Color(0x88000000),
            child: SafeArea(
              top: false,
              child: Container(
                key: const ValueKey<String>('reader_bottom_bar'),
                height: _kReaderBottomBarHeight,
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    IconButton(
                      icon: const Icon(Icons.fullscreen),
                      tooltip: '全屏',
                      color: Colors.white,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(
                        minWidth: _kReaderTouchTargetSize,
                        minHeight: _kReaderTouchTargetSize,
                      ),
                      onPressed: () {
                        _onFullScreenChange(!_fullScreen);
                      },
                    ),
                    if (defaultTargetPlatform == TargetPlatform.android) ...[
                      if (constraints.maxWidth >= 340) const SizedBox(width: 4),
                      IconButton(
                        key: const ValueKey<String>(
                          'reader_bottom_brightness_button',
                        ),
                        icon: const Icon(Icons.brightness_6_outlined, size: 20),
                        tooltip: '亮度',
                        color: Colors.white,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(
                          minWidth: _kReaderTouchTargetSize,
                          minHeight: _kReaderTouchTargetSize,
                        ),
                        onPressed: _onOpenBrightnessSheet,
                      ),
                    ],
                    if (showAutoScrollInBottom) _buildAutoScrollControlButton(),
                    if (leftChapterButton != null) ...[
                      const SizedBox(width: 2),
                      leftChapterButton,
                    ],
                    if (includeSlider) ...[
                      const SizedBox(width: 4),
                      Expanded(child: _buildSliderBottom()),
                    ] else
                      const Spacer(),
                    if (pageCount > 0) ...[
                      const SizedBox(width: 6),
                      buildPageIndicator(compact: placeAutoScrollInAppBar),
                    ],
                    if (rightChapterButton != null) ...[
                      const SizedBox(width: 2),
                      rightChapterButton,
                    ],
                  ],
                ),
              ),
            ),
          );
        },
      ),
    ];
  }

  Widget _buildAppBar() => _fullScreen
      ? Container()
      : LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            final placeAutoScrollInAppBar = _shouldPlaceAutoScrollInAppBar(
              constraints.maxWidth,
            );
            return AppBar(
              title: CcText(widget.comic.title),
              actions: [
                if (placeAutoScrollInAppBar)
                  _buildAutoScrollControlButton(minWidth: 44, inAppBar: true),
                if (widget.showAiButton) const AiReaderButton(),
                if (widget.pagesResult.pages.isNotEmpty)
                  ValueListenableBuilder<int>(
                    valueListenable: _currentNotifier,
                    builder: (BuildContext context, int current, Widget? _) {
                      final isBookmarked = _bookmarkedPageIndices.contains(
                        current,
                      );
                      final label = isBookmarked ? '取消书签' : '添加书签';
                      return Tooltip(
                        message: '$label（长按查看列表）',
                        excludeFromSemantics: true,
                        child: Semantics(
                          container: true,
                          button: true,
                          label: label,
                          child: InkWell(
                            key: const ValueKey<String>(
                              'reader_appbar_bookmark_toggle',
                            ),
                            borderRadius: BorderRadius.circular(22),
                            onTap: _onToggleCurrentBookmark,
                            onLongPress: _onOpenBookmarksSheet,
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(
                                minWidth: 44,
                                minHeight: 44,
                              ),
                              child: Icon(
                                isBookmarked
                                    ? Icons.bookmark
                                    : Icons.bookmark_border,
                                color: isBookmarked ? Colors.amberAccent : null,
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                if (widget.pagesResult.pages.isNotEmpty)
                  IconButton(
                    key: const ValueKey<String>('reader_appbar_bookmark_list'),
                    tooltip: '书签列表',
                    constraints: const BoxConstraints(
                      minWidth: 44,
                      minHeight: 44,
                    ),
                    padding: EdgeInsets.zero,
                    onPressed: _onOpenBookmarksSheet,
                    icon: const Icon(Icons.bookmarks_outlined),
                  ),
                if (widget.chapters.length > 1 &&
                    widget.onSelectChapter != null)
                  IconButton(
                    key: const ValueKey<String>('reader_appbar_chapter_list'),
                    tooltip: '章节列表',
                    onPressed: _onOpenChapterDrawer,
                    icon: const Icon(Icons.format_list_bulleted),
                  ),
                IconButton(
                  tooltip: '更多',
                  onPressed: _onMoreSetting,
                  icon: const Icon(Icons.more_horiz),
                ),
              ],
            );
          },
        );

  Widget _buildSliderBottom() {
    return Center(
      child: SizedBox(
        key: const ValueKey<String>('reader_bottom_slider_container'),
        height: _kReaderTouchTargetSize,
        child: _buildSliderWidget(Axis.horizontal),
      ),
    );
  }

  Widget _buildSliderLeft() => _fullScreen
      ? Container()
      : SafeArea(
          top: false,
          bottom: false,
          right: false,
          child: Align(
            alignment: Alignment.centerLeft,
            child: Material(
              color: Colors.transparent,
              child: Container(
                key: const ValueKey<String>('reader_side_slider_left'),
                width: _kReaderSideSliderWidth,
                height: 300,
                decoration: const BoxDecoration(
                  color: Color(0x66000000),
                  borderRadius: BorderRadius.only(
                    topRight: Radius.circular(10),
                    bottomRight: Radius.circular(10),
                  ),
                ),
                padding: const EdgeInsets.only(
                  top: 10,
                  bottom: 10,
                  left: 6,
                  right: 5,
                ),
                child: Center(child: _buildSliderWidget(Axis.vertical)),
              ),
            ),
          ),
        );

  Widget _buildSliderRight() => _fullScreen
      ? Container()
      : SafeArea(
          top: false,
          bottom: false,
          left: false,
          child: Align(
            alignment: Alignment.centerRight,
            child: Material(
              color: Colors.transparent,
              child: Container(
                key: const ValueKey<String>('reader_side_slider_right'),
                width: _kReaderSideSliderWidth,
                height: 300,
                decoration: const BoxDecoration(
                  color: Color(0x66000000),
                  borderRadius: BorderRadius.only(
                    topLeft: Radius.circular(10),
                    bottomLeft: Radius.circular(10),
                  ),
                ),
                padding: const EdgeInsets.only(
                  top: 10,
                  bottom: 10,
                  left: 5,
                  right: 6,
                ),
                child: Center(child: _buildSliderWidget(Axis.vertical)),
              ),
            ),
          ),
        );

  Widget _buildSliderWidget(Axis axis) {
    final maxIndex = widget.pagesResult.pages.length - 1;
    if (maxIndex <= 0) {
      return const SizedBox.shrink();
    }
    final isHorizontalRtl =
        axis == Axis.horizontal &&
        widget.readerDirection == ReaderDirection.rightToLeft;
    return ValueListenableBuilder<int>(
      valueListenable: _sliderNotifier,
      builder: (BuildContext context, int slider, Widget? _) {
        final sliderValue = slider.clamp(0, maxIndex).toDouble();
        final sliderWidget = FlutterSlider(
          axis: axis,
          rtl: isHorizontalRtl,
          values: [sliderValue],
          min: 0,
          max: maxIndex.toDouble(),
          onDragging: (handlerIndex, lowerValue, upperValue) {
            _sliderDragging = true;
            _pauseWebToonAutoScroll();
            _sliderNotifier.value = lowerValue.toInt();
          },
          onDragCompleted: (handlerIndex, lowerValue, upperValue) {
            final target = lowerValue.toInt();
            _sliderNotifier.value = target;
            if (target != _currentNotifier.value) {
              _needJumpTo(target, false);
            }
            _sliderDragging = false;
          },
          trackBar: FlutterSliderTrackBar(
            inactiveTrackBar: BoxDecoration(
              borderRadius: BorderRadius.circular(20),
              color: Colors.grey.shade300,
            ),
            activeTrackBar: BoxDecoration(
              borderRadius: BorderRadius.circular(4),
              color: Theme.of(context).colorScheme.secondary,
            ),
          ),
          step: const FlutterSliderStep(step: 1, isPercentRange: false),
          tooltip: FlutterSliderTooltip(
            custom: (value) {
              double a = value + 1;
              return Container(
                padding: const EdgeInsets.all(8),
                decoration: ShapeDecoration(
                  color: Colors.black.withAlpha(0xCC),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadiusDirectional.circular(3),
                  ),
                ),
                child: Text(
                  '${a.toInt()}',
                  style: const TextStyle(color: Colors.white, fontSize: 18),
                ),
              );
            },
          ),
        );
        if (axis != Axis.horizontal || _bookmarkedPageIndices.isEmpty) {
          return sliderWidget;
        }
        return Stack(
          alignment: Alignment.center,
          children: [
            sliderWidget,
            Positioned.fill(
              child: IgnorePointer(
                child: CustomPaint(
                  key: const ValueKey<String>('reader_slider_bookmark_ticks'),
                  painter: _ReaderSliderBookmarkTicksPainter(
                    bookmarkedIndices: _bookmarkedPageIndices,
                    maxIndex: maxIndex,
                    rtl: isHorizontalRtl,
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Future<void> _onOpenBrightnessSheet() async {
    if (_settingsOpen || !mounted) return;
    _pauseWebToonAutoScroll();
    _pressZoomController.cancel(immediate: true);
    _settingsOpen = true;
    try {
      await showReaderDarkBottomSheet<void>(
        context: context,
        builder: (BuildContext sheetContext) {
          return ReaderDarkSheetChrome(
            dragHandleKey: const ValueKey<String>(
              'reader_brightness_drag_handle',
            ),
            child: StatefulBuilder(
              builder: (BuildContext context, StateSetter setSheetState) {
                return Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          const Icon(
                            Icons.brightness_6_outlined,
                            color: Colors.white,
                            size: 20,
                          ),
                          const SizedBox(width: 8),
                          const Text(
                            '阅读器亮度',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const Spacer(),
                          Text(
                            readerCustomBrightnessEnabled
                                ? '${(readerCustomBrightness * 100).round()}%'
                                : '跟随系统',
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 12,
                              fontFeatures: <FontFeature>[
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          Switch.adaptive(
                            key: const ValueKey<String>(
                              'reader_quick_brightness_switch',
                            ),
                            value: readerCustomBrightnessEnabled,
                            onChanged: (v) async {
                              final future = setReaderCustomBrightnessEnabled(
                                v,
                              );
                              setSheetState(() {});
                              await future;
                              if (context.mounted) setSheetState(() {});
                            },
                          ),
                        ],
                      ),
                      Slider(
                        key: const ValueKey<String>(
                          'reader_quick_brightness_slider',
                        ),
                        min: readerCustomBrightnessMin,
                        max: readerCustomBrightnessMax,
                        divisions: 99,
                        value: readerCustomBrightness
                            .clamp(
                              readerCustomBrightnessMin,
                              readerCustomBrightnessMax,
                            )
                            .toDouble(),
                        onChanged: readerCustomBrightnessEnabled
                            ? (value) {
                                previewReaderCustomBrightness(value);
                                setSheetState(() {});
                              }
                            : null,
                        onChangeEnd: readerCustomBrightnessEnabled
                            ? (value) async {
                                await commitReaderCustomBrightness(value);
                                if (context.mounted) setSheetState(() {});
                              }
                            : null,
                      ),
                    ],
                  ),
                );
              },
            ),
          );
        },
      );
    } finally {
      _settingsOpen = false;
      unawaited(commitReaderCustomBrightness().catchError((_) {}));
    }
  }

  Future<void> _onOpenPageJumpDialog() async {
    final pageCount = widget.pagesResult.pages.length;
    if (_settingsOpen || !mounted || pageCount <= 1) return;
    _pauseWebToonAutoScroll();
    _pressZoomController.cancel(immediate: true);
    _settingsOpen = true;
    int? targetPage;
    final initialPageIndex = _currentNotifier.value.clamp(0, pageCount - 1);
    final bookmarkedIndices = Set<int>.unmodifiable(_bookmarkedPageIndices);
    String currentHost;
    try {
      currentHost = host_config.host;
    } catch (_) {
      currentHost = '';
    }
    try {
      targetPage = await showReaderDarkBottomSheet<int>(
        context: context,
        isScrollControlled: true,
        builder: (BuildContext sheetContext) {
          final size = MediaQuery.sizeOf(sheetContext);
          final isLandscape = size.width > size.height;
          return DraggableScrollableSheet(
            expand: false,
            initialChildSize: isLandscape ? 0.88 : 0.78,
            minChildSize: isLandscape ? 0.55 : 0.45,
            maxChildSize: 0.94,
            builder: (BuildContext context, ScrollController scrollController) {
              return _ReaderThumbnailGridSheet(
                pages: widget.pagesResult.pages,
                initialPageIndex: initialPageIndex,
                bookmarkedPageIndices: bookmarkedIndices,
                scrollController: scrollController,
                host: currentHost,
                networkPolicy: feedNetwork,
              );
            },
          );
        },
      );
    } finally {
      _settingsOpen = false;
    }
    if (!mounted || targetPage == null) return;
    final targetIndex = (targetPage - 1).clamp(0, pageCount - 1);
    _sliderNotifier.value = targetIndex;
    _needJumpTo(targetIndex, false);
  }

  //
  Future<void> _onOpenChapterDrawer() async {
    if (_settingsOpen ||
        widget.chapters.length <= 1 ||
        widget.onSelectChapter == null) {
      return;
    }
    _pauseWebToonAutoScroll();
    _settingsOpen = true;
    _pressZoomController.cancel(immediate: true);
    int? selectedIndex;
    try {
      selectedIndex = await showReaderDarkBottomSheet<int>(
        context: context,
        isScrollControlled: true,
        builder: (BuildContext sheetContext) {
          final size = MediaQuery.sizeOf(sheetContext);
          final isLandscape = size.width > size.height;
          return DraggableScrollableSheet(
            expand: false,
            initialChildSize: isLandscape ? 0.85 : 0.65,
            minChildSize: isLandscape ? 0.6 : 0.45,
            maxChildSize: 0.92,
            builder: (BuildContext context, ScrollController scrollController) {
              return _ChapterDrawerSheet(
                chapters: widget.chapters,
                currentChapterIndex: widget.chapterIndex,
                scrollController: scrollController,
              );
            },
          );
        },
      );
    } finally {
      _settingsOpen = false;
    }
    if (!mounted || selectedIndex == null) return;
    if (selectedIndex == widget.chapterIndex) return;
    widget.onSelectChapter?.call(selectedIndex, _fullScreen);
  }

  Future<void> _onMoreSetting() async {
    if (_settingsOpen) return;
    _pauseWebToonAutoScroll();
    _settingsOpen = true;
    try {
      await _openMoreSetting();
    } finally {
      _settingsOpen = false;
    }
  }

  Future<void> _openMoreSetting() async {
    _pressZoomController.cancel(immediate: true);
    final openedDirection = widget.readerDirection;
    final openedType = widget.configuredReaderType;
    final openedSingleCover = widget.twoPageSingleCover;
    final openedSplitWide = widget.splitWidePages;
    final openedInvertSplit = widget.invertWidePageSplit;
    final openedRotateWide = widget.rotateWidePages;
    final pageOptions = _currentPageOptions();
    final pageSummary = pageOptions.isEmpty
        ? null
        : pageOptions.map((option) => option.label).join(' / ');
    var sheetPopped = false;
    var previewTapZoneAfterClose = false;
    final shouldPreview = await showReaderDarkBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        final size = MediaQuery.sizeOf(sheetContext);
        final isLandscape = size.width > size.height;
        return DraggableScrollableSheet(
          key: const ValueKey<String>('reader_setting_sheet'),
          expand: false,
          initialChildSize: isLandscape ? 0.85 : 0.62,
          minChildSize: isLandscape ? 0.6 : 0.45,
          maxChildSize: isLandscape ? 0.95 : 0.92,
          builder: (BuildContext context, ScrollController scrollController) {
            return _SettingPanel(
              comicId: widget.comic.id,
              hasOverride: hasComicReaderOverride(widget.comic.id),
              currentPageSummary: pageSummary,
              scrollController: scrollController,
              onPreviewTapZoneOverlay: () {
                if (currentReaderControllerType !=
                    ReaderControllerType.threeArea) {
                  return;
                }
                if (sheetPopped ||
                    ModalRoute.of(sheetContext)?.isCurrent != true) {
                  return;
                }
                previewTapZoneAfterClose = true;
                sheetPopped = true;
                Navigator.of(sheetContext).pop(false);
              },
              onPreviewCurrentImage: pageOptions.isEmpty
                  ? null
                  : () async {
                      if (sheetPopped ||
                          ModalRoute.of(sheetContext)?.isCurrent != true) {
                        return false;
                      }
                      final previewed = await _previewCurrentPageImage();
                      if (previewed && sheetContext.mounted) {
                        sheetPopped = true;
                        Navigator.of(sheetContext).pop(true);
                      }
                      return previewed;
                    },
            );
          },
        );
      },
    );
    if (!mounted) return;
    final effective = resolveReaderSettingsForComic(widget.comic.id);
    final layoutChanged =
        openedDirection != effective.direction ||
        openedType != effective.type ||
        openedSingleCover != effective.twoPageSingleCover ||
        openedSplitWide != effective.splitWidePages ||
        openedInvertSplit != effective.invertWidePageSplit ||
        openedRotateWide != effective.rotateWidePages;
    if (shouldPreview == true) {
      if (layoutChanged) {
        widget.reload(_currentNotifier.value, _fullScreen);
      }
      return;
    }
    if (layoutChanged) {
      widget.reload(
        _currentNotifier.value,
        _fullScreen,
        previewTapZone: previewTapZoneAfterClose,
      );
      return;
    }
    setState(() {});
    if (previewTapZoneAfterClose) {
      _triggerTapZoneOverlay();
    }
  }

  void _onPreviousChapter() {
    widget.onPreviousChapter?.call(_fullScreen);
  }

  void _onCloseAction() {
    Navigator.of(context).pop();
  }

  void _onNextOrClose() {
    final next = widget.onNextChapter;
    if (next != null) {
      next(_fullScreen, _prefetch.nextChapterPages);
    } else {
      if (widget.completionWorkId != null) widget.onCompletion?.call();
      _onCloseAction();
    }
  }

  String get _nextEpText => widget.onNextChapter != null ? '下一章' : '结束阅读';

  //
  double _appBarHeight() {
    return Scaffold.of(context).appBarMaxHeight ?? 0;
  }

  double _bottomBarHeight() {
    return _kReaderBottomBarHeight;
  }

  Widget _buildNextEpPill() {
    final offsetAboveFullScreenExit =
        currentReaderControllerType == ReaderControllerType.controller &&
        currentReaderSliderPosition == ReaderSliderPosition.right &&
        _fullScreen;
    final bottomMargin = offsetAboveFullScreenExit ? 68.0 : 10.0;
    return SafeArea(
      top: false,
      bottom: _fullScreen,
      child: Align(
        alignment: Alignment.bottomRight,
        child: Padding(
          padding: EdgeInsets.only(bottom: bottomMargin),
          child: Material(
            color: Colors.transparent,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _onNextOrClose,
              child: Container(
                padding: const EdgeInsets.only(
                  left: 10,
                  right: 10,
                  top: 4,
                  bottom: 4,
                ),
                decoration: const BoxDecoration(
                  borderRadius: BorderRadius.only(
                    topLeft: Radius.circular(10),
                    bottomLeft: Radius.circular(10),
                  ),
                  color: Color(0x88000000),
                ),
                child: Text(
                  _nextEpText,
                  style: const TextStyle(color: Colors.white),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  double _wheelViewport() {
    final size = MediaQuery.sizeOf(context);
    if (widget.readerDirection == ReaderDirection.topToBottom) {
      return size.height;
    }
    return size.width;
  }

  ReaderWheel _newListWheel({
    required zoomable.ItemScrollController itemScrollController,
    required zoomable.ScrollOffsetController scrollOffsetController,
    required int lastIndex,
  }) {
    return ReaderWheel(
      turnPage: (direction) {
        if (!itemScrollController.isAttached) return Future.value();
        final current = _currentNotifier.value;
        final index = (current + direction).clamp(0, lastIndex);
        if (index == current) return Future.value();
        if (_wheelNoAnimation()) {
          itemScrollController.jumpTo(index: index);
          return Future.value();
        }
        return itemScrollController.scrollTo(
          index: index,
          duration: const Duration(milliseconds: 400),
        );
      },
      readOffset: () => scrollOffsetController.pixels,
      jumpOffset: scrollOffsetController.jumpTo,
      viewport: _wheelViewport,
      limits: () {
        if (!scrollOffsetController.hasClients) return null;
        final min = scrollOffsetController.minScrollExtent;
        if (min == null) return null;
        return ReaderWheelRange(min, scrollOffsetController.maxScrollExtent);
      },
      pageMode: () => readerWheelMode == ReaderWheelMode.page,
      eventsPerPage: () => readerWheelEventsPerPage,
      stepFraction: () => readerWheelStepFraction,
      noAnimation: _wheelNoAnimation,
    );
  }

  ReaderWheel _newPageWheel(Future<void> Function(int direction) turnPage) {
    return ReaderWheel(
      turnPage: turnPage,
      readOffset: () => null,
      jumpOffset: (_) {},
      viewport: () => 0,
      limits: () => null,
      pageMode: () => true,
      eventsPerPage: () => readerWheelEventsPerPage,
      stepFraction: () => readerWheelStepFraction,
      noAnimation: _wheelNoAnimation,
    );
  }
}

class _ReaderPageOption {
  final int pageIndex;
  final String url;
  final String label;

  const _ReaderPageOption({
    required this.pageIndex,
    required this.url,
    required this.label,
  });
}

class _ChapterDrawerSheet extends StatefulWidget {
  final List<ComicSimple> chapters;
  final int currentChapterIndex;
  final ScrollController scrollController;

  const _ChapterDrawerSheet({
    required this.chapters,
    required this.currentChapterIndex,
    required this.scrollController,
  });

  @override
  State<_ChapterDrawerSheet> createState() => _ChapterDrawerSheetState();
}

class _ChapterDrawerSheetState extends State<_ChapterDrawerSheet> {
  static const double _itemExtent = 60;

  Set<int> _readIds = const <int>{};
  Set<int> _downloadedIds = const <int>{};

  @override
  void initState() {
    super.initState();
    unawaited(_loadLocalBadges());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollCurrentIntoView();
    });
  }

  Future<void> _loadLocalBadges() async {
    final ids = widget.chapters.map((chapter) => chapter.id).toList();
    final readIds = <int>{};
    final downloadedIds = <int>{};
    try {
      final viewLogs = await methods.hasViewLogs(ids);
      for (final chapter in widget.chapters) {
        if (viewLogs['${chapter.id}'] == true) {
          readIds.add(chapter.id);
        }
      }
    } catch (_) {
      // Local badge lookup must not block chapter navigation.
    }
    try {
      downloadedIds.addAll(await methods.completedDownloadIds(ids: ids));
    } catch (_) {
      // Local download lookup must not block chapter navigation.
    }
    if (!mounted) return;
    setState(() {
      _readIds = readIds;
      _downloadedIds = downloadedIds;
    });
  }

  void _scrollCurrentIntoView() {
    if (!mounted || !widget.scrollController.hasClients) return;
    final position = widget.scrollController.position;
    if (!position.hasViewportDimension) return;
    final targetCenter =
        widget.currentChapterIndex * _itemExtent + _itemExtent / 2;
    final offset = (targetCenter - position.viewportDimension / 2).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    widget.scrollController.jumpTo(offset);
  }

  Widget _buildBadge(
    String label, {
    required Color background,
    required Color foreground,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: foreground,
          fontSize: 11,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final total = widget.chapters.length;
    return ReaderDarkSheetChrome(
      dragHandleKey: const ValueKey<String>(
        'reader_chapter_drawer_drag_handle',
      ),
      expandChild: true,
      child: Column(
        key: const ValueKey<String>('reader_chapter_drawer'),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 8, 8),
            child: Row(
              children: [
                const Icon(
                  Icons.format_list_bulleted,
                  color: Colors.white,
                  size: 20,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '章节列表（${widget.currentChapterIndex + 1}/$total）',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: '关闭',
                  icon: const Icon(Icons.close, color: Colors.white70),
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ],
            ),
          ),
          const Divider(height: 1, color: Colors.white12),
          Expanded(
            child: ListView.builder(
              controller: widget.scrollController,
              itemExtent: _itemExtent,
              itemCount: total,
              itemBuilder: (BuildContext context, int index) {
                final chapter = widget.chapters[index];
                final isCurrent = index == widget.currentChapterIndex;
                final isRead = _readIds.contains(chapter.id);
                final isDownloaded = _downloadedIds.contains(chapter.id);
                final title = chapter.title.trim().isEmpty
                    ? '第 ${index + 1} 章'
                    : chapter.title;
                return Material(
                  color: isCurrent
                      ? Colors.white.withValues(alpha: 0.12)
                      : Colors.transparent,
                  child: InkWell(
                    key: ValueKey<String>('reader_chapter_item_$index'),
                    onTap: () => Navigator.of(context).pop(index),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 32,
                            child: Text(
                              '${index + 1}',
                              style: TextStyle(
                                color: isCurrent
                                    ? Colors.white
                                    : Colors.white54,
                                fontSize: 13,
                                fontWeight: isCurrent
                                    ? FontWeight.w700
                                    : FontWeight.w400,
                                fontFeatures: const <FontFeature>[
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ),
                          Expanded(
                            child: CcText(
                              title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: isCurrent
                                    ? Colors.white
                                    : Colors.white.withValues(alpha: 0.88),
                                fontSize: 14,
                                fontWeight: isCurrent
                                    ? FontWeight.w600
                                    : FontWeight.w400,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          if (isCurrent) ...[
                            _buildBadge(
                              '当前',
                              background: Colors.white,
                              foreground: Colors.black,
                            ),
                            const SizedBox(width: 4),
                          ],
                          if (isDownloaded) ...[
                            _buildBadge(
                              '已下载',
                              background: const Color(0xFF1F4E3D),
                              foreground: const Color(0xFFA7F3D0),
                            ),
                            const SizedBox(width: 4),
                          ],
                          if (isRead && !isCurrent)
                            _buildBadge(
                              '已读',
                              background: Colors.white12,
                              foreground: Colors.white70,
                            ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class ReaderSettingCapabilities {
  final bool isMobilePlatform;
  final bool isAndroidPlatform;
  final bool isTwoPageMode;
  final bool isSinglePageGallery;
  final bool isPagedGallery;
  final bool isContinuousScroll;
  final bool isFreeZoom;
  final bool showReaderTrim;
  final bool showWidePageControls;
  final bool showPagedScaleControls;
  final bool showSideInsetSection;
  final bool showContinuousScrollSection;
  final bool showScrollByScreenPercentage;
  final bool showZoomMaxScale;
  final bool showFreeZoomControls;
  final bool showZoomGestureSection;
  final bool showDesktopWheelSection;
  final bool showDesktopWheelModeAndStep;
  final bool showDesktopWheelPageControls;

  const ReaderSettingCapabilities._({
    required this.isMobilePlatform,
    required this.isAndroidPlatform,
    required this.isTwoPageMode,
    required this.isSinglePageGallery,
    required this.isPagedGallery,
    required this.isContinuousScroll,
    required this.isFreeZoom,
    required this.showReaderTrim,
    required this.showWidePageControls,
    required this.showPagedScaleControls,
    required this.showSideInsetSection,
    required this.showContinuousScrollSection,
    required this.showScrollByScreenPercentage,
    required this.showZoomMaxScale,
    required this.showFreeZoomControls,
    required this.showZoomGestureSection,
    required this.showDesktopWheelSection,
    required this.showDesktopWheelModeAndStep,
    required this.showDesktopWheelPageControls,
  });

  factory ReaderSettingCapabilities.resolve({
    required ReaderType readerType,
    required ReaderDirection readerDirection,
    required WebToonScrollMode webToonScrollMode,
    required TargetPlatform platform,
  }) {
    final isMobilePlatform =
        platform == TargetPlatform.android || platform == TargetPlatform.iOS;
    final isAndroidPlatform = platform == TargetPlatform.android;
    final isAutoTwoPageMode = readerType == ReaderType.autoTwoPageGallery;
    final isTwoPageMode =
        readerType == ReaderType.twoPageGallery || isAutoTwoPageMode;
    final isSinglePageGallery =
        readerType == ReaderType.gallery || isAutoTwoPageMode;
    final isPagedGallery = isSinglePageGallery || isTwoPageMode;
    final isContinuousScroll =
        readerType == ReaderType.webtoon ||
        readerType == ReaderType.webToonFreeZoom;
    final isFreeZoom = readerType == ReaderType.webToonFreeZoom;
    const showReaderTrim = true;
    final showWidePageControls = isPagedGallery;
    final showPagedScaleControls = isPagedGallery;
    final showScrollByScreenPercentage =
        isContinuousScroll && webToonScrollMode == WebToonScrollMode.screen;
    final showZoomMaxScale = readerType != ReaderType.webtoon;
    final showFreeZoomControls = isFreeZoom;
    final showZoomGestureSection = showZoomMaxScale || showFreeZoomControls;
    final showDesktopWheelSection = !isMobilePlatform;
    return ReaderSettingCapabilities._(
      isMobilePlatform: isMobilePlatform,
      isAndroidPlatform: isAndroidPlatform,
      isTwoPageMode: isTwoPageMode,
      isSinglePageGallery: isSinglePageGallery,
      isPagedGallery: isPagedGallery,
      isContinuousScroll: isContinuousScroll,
      isFreeZoom: isFreeZoom,
      showReaderTrim: showReaderTrim,
      showWidePageControls: showWidePageControls,
      showPagedScaleControls: showPagedScaleControls,
      showSideInsetSection: true,
      showContinuousScrollSection: isContinuousScroll,
      showScrollByScreenPercentage: showScrollByScreenPercentage,
      showZoomMaxScale: showZoomMaxScale,
      showFreeZoomControls: showFreeZoomControls,
      showZoomGestureSection: showZoomGestureSection,
      showDesktopWheelSection: showDesktopWheelSection,
      showDesktopWheelModeAndStep:
          showDesktopWheelSection && isContinuousScroll,
      showDesktopWheelPageControls: showDesktopWheelSection,
    );
  }
}

enum _ReaderSettingScope { thisComic, globalDefault }

class _SettingPanel extends StatefulWidget {
  final int comicId;
  final bool hasOverride;
  final String? currentPageSummary;
  final ScrollController? scrollController;
  final Future<bool> Function()? onPreviewCurrentImage;
  final VoidCallback? onPreviewTapZoneOverlay;

  const _SettingPanel({
    required this.comicId,
    required this.hasOverride,
    this.currentPageSummary,
    this.scrollController,
    this.onPreviewCurrentImage,
    this.onPreviewTapZoneOverlay,
  });

  @override
  State<StatefulWidget> createState() => _SettingPanelState();
}

class _SettingPanelState extends State<_SettingPanel>
    with SingleTickerProviderStateMixin {
  late _ReaderSettingScope _scope;
  late final TabController _tabController;
  int _activeTabIndex = 0;
  bool _previewingCurrentImage = false;
  int? _draftScrollByScreenPercentage;
  int? _draftWheelEventsPerPage;
  int? _draftWheelStepPercent;
  double? _draftZoomMinScale;
  double? _draftZoomMaxScale;
  double? _draftZoomDoubleTapScale;
  double? _draftGestureSpeed;
  bool _dirtySideInsetPortrait = false;
  bool _dirtySideInsetLandscape = false;
  bool _dirtyDimOpacity = false;
  bool _dirtyCustomBrightness = false;
  bool _dirtyWarmStrength = false;
  bool _dirtyCustomColorFilter = false;
  bool _dirtyEinkFlashDuration = false;
  bool _dirtyEinkFlashInterval = false;

  @override
  void initState() {
    super.initState();
    _scope = widget.hasOverride
        ? _ReaderSettingScope.thisComic
        : _ReaderSettingScope.globalDefault;
    _tabController = TabController(length: 3, vsync: this)
      ..addListener(_onTabChanged);
  }

  void _onTabChanged() {
    if (!mounted || _activeTabIndex == _tabController.index) return;
    setState(() {
      _activeTabIndex = _tabController.index;
    });
  }

  void _flushPendingSliders() {
    final scrollPct = _draftScrollByScreenPercentage;
    _draftScrollByScreenPercentage = null;
    if (scrollPct != null &&
        scrollPct != currentReaderScrollByScreenPercentage) {
      unawaited(
        setReaderScrollByScreenPercentage(scrollPct).catchError((_) {}),
      );
    }
    final wheelEvents = _draftWheelEventsPerPage;
    _draftWheelEventsPerPage = null;
    if (wheelEvents != null && wheelEvents != readerWheelEventsPerPage) {
      unawaited(setReaderWheelEventsPerPage(wheelEvents).catchError((_) {}));
    }
    final wheelStep = _draftWheelStepPercent;
    _draftWheelStepPercent = null;
    if (wheelStep != null && wheelStep != readerWheelStepPercent) {
      unawaited(setReaderWheelStepPercent(wheelStep).catchError((_) {}));
    }
    final zoomMin = _draftZoomMinScale;
    _draftZoomMinScale = null;
    if (zoomMin != null && (zoomMin - readerZoomMinScale).abs() > 1e-6) {
      unawaited(setReaderZoomMinScale(zoomMin).catchError((_) {}));
    }
    final zoomMax = _draftZoomMaxScale;
    _draftZoomMaxScale = null;
    if (zoomMax != null && (zoomMax - readerZoomMaxScale).abs() > 1e-6) {
      unawaited(setReaderZoomMaxScale(zoomMax).catchError((_) {}));
    }
    final zoomDoubleTap = _draftZoomDoubleTapScale;
    _draftZoomDoubleTapScale = null;
    if (zoomDoubleTap != null &&
        (zoomDoubleTap - readerZoomDoubleTapScale).abs() > 1e-6) {
      unawaited(setReaderZoomDoubleTapScale(zoomDoubleTap).catchError((_) {}));
    }
    final gestureSpeed = _draftGestureSpeed;
    _draftGestureSpeed = null;
    if (gestureSpeed != null &&
        (gestureSpeed - currentGestureSpeed).abs() > 1e-6) {
      unawaited(setGestureSpeed(gestureSpeed).catchError((_) {}));
    }
  }

  @override
  void dispose() {
    _tabController
      ..removeListener(_onTabChanged)
      ..dispose();
    _flushPendingSliders();
    if (_dirtySideInsetPortrait) {
      unawaited(commitReaderSideInsetPortrait().catchError((_) {}));
    }
    if (_dirtySideInsetLandscape) {
      unawaited(commitReaderSideInsetLandscape().catchError((_) {}));
    }
    if (_dirtyDimOpacity) {
      unawaited(commitReaderDimOverlayOpacity().catchError((_) {}));
    }
    if (_dirtyCustomBrightness) {
      unawaited(commitReaderCustomBrightness().catchError((_) {}));
    }
    if (_dirtyWarmStrength) {
      unawaited(commitReaderFilterWarmStrength().catchError((_) {}));
    }
    if (_dirtyCustomColorFilter) {
      unawaited(commitReaderFilterCustomRgba().catchError((_) {}));
    }
    if (_dirtyEinkFlashDuration) {
      unawaited(commitReaderEinkFlashDurationMs().catchError((_) {}));
    }
    if (_dirtyEinkFlashInterval) {
      unawaited(commitReaderEinkFlashInterval().catchError((_) {}));
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final effectiveForComic = resolveReaderSettingsForComic(widget.comicId);
    final isComicScope = _scope == _ReaderSettingScope.thisComic;
    final activeDirection = isComicScope
        ? effectiveForComic.direction
        : currentReaderDirection;
    final activeType = isComicScope
        ? effectiveForComic.type
        : currentReaderType;
    final activeSingleCover = isComicScope
        ? effectiveForComic.twoPageSingleCover
        : twoPageSingleCover;
    final activeSplitWide = isComicScope
        ? effectiveForComic.splitWidePages
        : readerSplitWidePages.value;
    final activeInvertSplit = isComicScope
        ? effectiveForComic.invertWidePageSplit
        : readerInvertWidePageSplit.value;
    final activeRotateWide = isComicScope
        ? effectiveForComic.rotateWidePages
        : readerRotateWidePages.value;
    final activeWideMode = resolveReaderWidePageMode(
      splitWidePages: activeSplitWide,
      rotateWidePages: activeRotateWide,
    );
    final isThreeAreaController =
        currentReaderControllerType == ReaderControllerType.threeArea;
    final hasActiveOverride = effectiveForComic.hasOverride;
    final panelTheme = buildReaderDarkSheetTheme(Theme.of(context));
    final segmentedStyle = buildReaderDarkSegmentedButtonStyle(
      panelTheme.colorScheme,
    );
    final capabilities = ReaderSettingCapabilities.resolve(
      readerType: activeType,
      readerDirection: activeDirection,
      webToonScrollMode: currentWebToonScrollMode,
      platform: panelTheme.platform,
    );
    final zoomStartEnabled = readerScaleTypeUsesZoomStart(
      currentReaderScaleType,
      landscapeZoom:
          currentReaderLandscapeZoom && capabilities.isSinglePageGallery,
    );
    final isTwoPageMode = capabilities.isTwoPageMode;
    final isMobilePlatform = capabilities.isMobilePlatform;
    final isAndroidPlatform = capabilities.isAndroidPlatform;
    final insetMax = readerSideInsetMode == ReaderSideInsetMode.percent
        ? 30.0
        : 160.0;
    final insetDivisions = readerSideInsetMode == ReaderSideInsetMode.percent
        ? 30
        : 160;
    final scrollByScreenPercentage =
        _draftScrollByScreenPercentage ?? currentReaderScrollByScreenPercentage;
    final wheelEventsPerPage =
        _draftWheelEventsPerPage ?? readerWheelEventsPerPage;
    final wheelStepPercent = _draftWheelStepPercent ?? readerWheelStepPercent;
    final zoomMinScale = _draftZoomMinScale ?? readerZoomMinScale;
    final zoomMaxScale = _draftZoomMaxScale ?? readerZoomMaxScale;
    final zoomDoubleTapScale =
        _draftZoomDoubleTapScale ?? readerZoomDoubleTapScale;
    final gestureSpeed = _draftGestureSpeed ?? currentGestureSpeed;
    final List<Widget> activeTabChildren;
    switch (_tabController.index) {
      case 0:
        activeTabChildren = _buildLayoutTabChildren(
          context: context,
          isComicScope: isComicScope,
          hasActiveOverride: hasActiveOverride,
          activeDirection: activeDirection,
          activeType: activeType,
          activeSingleCover: activeSingleCover,
          activeWideMode: activeWideMode,
          activeInvertSplit: activeInvertSplit,
          isTwoPageMode: isTwoPageMode,
          capabilities: capabilities,
          segmentedStyle: segmentedStyle,
          insetMax: insetMax,
          insetDivisions: insetDivisions,
        );
        break;
      case 1:
        activeTabChildren = _buildDisplayTabChildren(
          isMobilePlatform: isMobilePlatform,
          isAndroidPlatform: isAndroidPlatform,
          capabilities: capabilities,
        );
        break;
      case 2:
      default:
        activeTabChildren = _buildControlsTabChildren(
          context: context,
          activeDirection: activeDirection,
          isThreeAreaController: isThreeAreaController,
          isMobilePlatform: isMobilePlatform,
          isAndroidPlatform: isAndroidPlatform,
          capabilities: capabilities,
          segmentedStyle: segmentedStyle,
          zoomStartEnabled: zoomStartEnabled,
          scrollByScreenPercentage: scrollByScreenPercentage,
          wheelEventsPerPage: wheelEventsPerPage,
          wheelStepPercent: wheelStepPercent,
          zoomMinScale: zoomMinScale,
          zoomMaxScale: zoomMaxScale,
          zoomDoubleTapScale: zoomDoubleTapScale,
          gestureSpeed: gestureSpeed,
        );
        break;
    }

    return ReaderDarkSheetChrome(
      dragHandleKey: const ValueKey<String>('reader_setting_drag_handle'),
      expandChild: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            key: const ValueKey<String>('reader_setting_pinned_header'),
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text(
                        '阅读设置',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 18,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (widget.currentPageSummary != null)
                        Text(
                          '当前图片（${widget.currentPageSummary}）',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white60,
                            fontSize: 11,
                          ),
                        ),
                    ],
                  ),
                ),
                if (widget.onPreviewCurrentImage != null) ...[
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    key: const ValueKey<String>('reader_more_preview_image'),
                    onPressed: _previewingCurrentImage
                        ? null
                        : () async {
                            setState(() => _previewingCurrentImage = true);
                            try {
                              final previewed =
                                  await widget.onPreviewCurrentImage!();
                              if (!previewed && mounted) {
                                setState(() => _previewingCurrentImage = false);
                              }
                            } catch (_) {
                              if (mounted) {
                                setState(() => _previewingCurrentImage = false);
                              }
                            }
                          },
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white,
                      disabledForegroundColor: Colors.white70,
                      side: const BorderSide(color: Colors.white30),
                      minimumSize: const Size(0, 36),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      shape: const StadiumBorder(),
                    ),
                    icon: Icon(
                      _previewingCurrentImage
                          ? Icons.hourglass_top
                          : Icons.visibility_outlined,
                      size: 16,
                    ),
                    label: Text(_previewingCurrentImage ? '正在准备预览…' : '预览当前图片'),
                  ),
                ],
              ],
            ),
          ),
          DecoratedBox(
            decoration: const BoxDecoration(
              border: Border(bottom: BorderSide(color: Colors.white12)),
            ),
            child: TabBar(
              key: const ValueKey<String>('reader_setting_tab_bar'),
              controller: _tabController,
              labelColor: Colors.white,
              unselectedLabelColor: Colors.white60,
              indicatorColor: panelTheme.colorScheme.primary,
              indicatorWeight: 2.5,
              dividerColor: Colors.transparent,
              labelStyle: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
              ),
              unselectedLabelStyle: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w500,
              ),
              tabs: const [
                Tab(
                  key: ValueKey<String>('reader_setting_tab_layout'),
                  text: '排版',
                ),
                Tab(
                  key: ValueKey<String>('reader_setting_tab_display'),
                  text: '显示',
                ),
                Tab(
                  key: ValueKey<String>('reader_setting_tab_controls'),
                  text: '交互',
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView(
              controller: widget.scrollController,
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
              children: activeTabChildren,
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _buildLayoutTabChildren({
    required BuildContext context,
    required bool isComicScope,
    required bool hasActiveOverride,
    required ReaderDirection activeDirection,
    required ReaderType activeType,
    required bool activeSingleCover,
    required ReaderWidePageMode activeWideMode,
    required bool activeInvertSplit,
    required bool isTwoPageMode,
    required ReaderSettingCapabilities capabilities,
    required ButtonStyle segmentedStyle,
    required double insetMax,
    required int insetDivisions,
  }) {
    return [
      Material(
        key: const ValueKey<String>('reader_setting_scoped_card'),
        color: const Color(0xFF262629),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: Colors.white.withValues(alpha: 0.14)),
        ),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Row(
                children: [
                  Expanded(
                    child: Text(
                      '排版设置',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  Text(
                    '支持单本覆盖',
                    style: TextStyle(color: Colors.white60, fontSize: 11),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                activeType == ReaderType.autoTwoPageGallery
                    ? '以下排版、封面单页与宽图跨页设置可单独为本漫画保存，其余设置均全局生效'
                    : isTwoPageMode
                    ? '仅以下三项可单独为本漫画保存，其余设置均全局生效'
                    : capabilities.isSinglePageGallery
                    ? '以下排版与宽图跨页设置可单独为本漫画保存，其余设置均全局生效'
                    : '仅以下两项可单独为本漫画保存，其余设置均全局生效',
                style: const TextStyle(color: Colors.white60, fontSize: 12),
              ),
              const SizedBox(height: 10),
              SegmentedButton<_ReaderSettingScope>(
                key: const ValueKey<String>('reader_setting_scope_toggle'),
                showSelectedIcon: false,
                style: segmentedStyle,
                segments: const <ButtonSegment<_ReaderSettingScope>>[
                  ButtonSegment<_ReaderSettingScope>(
                    value: _ReaderSettingScope.thisComic,
                    label: Text(
                      '仅本漫画',
                      key: ValueKey<String>('reader_setting_scope_this_comic'),
                    ),
                  ),
                  ButtonSegment<_ReaderSettingScope>(
                    value: _ReaderSettingScope.globalDefault,
                    label: Text(
                      '全局默认',
                      key: ValueKey<String>(
                        'reader_setting_scope_global_default',
                      ),
                    ),
                  ),
                ],
                selected: <_ReaderSettingScope>{_scope},
                onSelectionChanged: (selection) {
                  if (selection.isEmpty) return;
                  setState(() {
                    _scope = selection.first;
                  });
                },
              ),
              if (hasActiveOverride) ...[
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    key: const ValueKey<String>(
                      'reader_setting_reset_override',
                    ),
                    onPressed: () async {
                      await clearComicReaderOverride(widget.comicId);
                      if (!context.mounted) return;
                      Navigator.of(context).pop();
                    },
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white,
                      side: const BorderSide(color: Colors.white30),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 8,
                      ),
                      shape: const StadiumBorder(),
                    ),
                    icon: const Icon(Icons.restore, size: 16),
                    label: const Text('恢复为全局默认'),
                  ),
                ),
              ],
              const SizedBox(height: 12),
              const Divider(color: Colors.white12, height: 1),
              const SizedBox(height: 12),
              _inlineLabel('阅读方向'),
              SegmentedButton<ReaderDirection>(
                key: const ValueKey<String>('reader_setting_direction'),
                showSelectedIcon: false,
                style: segmentedStyle,
                segments: [
                  for (final direction in ReaderDirection.values)
                    ButtonSegment<ReaderDirection>(
                      value: direction,
                      label: Text(
                        readerDirectionName(direction, context),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                ],
                selected: <ReaderDirection>{activeDirection},
                onSelectionChanged: (selection) async {
                  if (selection.isEmpty) return;
                  final picked = selection.first;
                  if (isComicScope) {
                    await setComicReaderDirectionOverride(
                      widget.comicId,
                      picked,
                    );
                  } else {
                    await setReaderDirection(picked);
                  }
                  if (mounted) setState(() {});
                },
              ),
              const SizedBox(height: 14),
              _inlineLabel('阅读模式'),
              Wrap(
                key: const ValueKey<String>('reader_setting_mode'),
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final type in ReaderType.values)
                    ChoiceChip(
                      key: ValueKey<String>('reader_setting_mode_${type.name}'),
                      label: Text(readerTypeName(type, context)),
                      selected: activeType == type,
                      onSelected: (selected) async {
                        if (!selected) return;
                        if (isComicScope) {
                          await setComicReaderTypeOverride(
                            widget.comicId,
                            type,
                            fallbackDirection: activeDirection,
                          );
                        } else {
                          await setReaderTypeForDirection(
                            activeDirection,
                            type,
                          );
                        }
                        if (mounted) setState(() {});
                      },
                    ),
                ],
              ),
              const SizedBox(height: 6),
              Builder(
                builder: (BuildContext descContext) {
                  final baseDesc = readerTypeDescription(
                    activeType,
                    descContext,
                  );
                  final String resolvedDesc;
                  if (activeType == ReaderType.autoTwoPageGallery) {
                    final viewport = MediaQuery.sizeOf(descContext);
                    final concrete = resolveConcreteReaderType(
                      activeType,
                      viewport,
                    );
                    final modeHint = concrete == ReaderType.twoPageGallery
                        ? '当前宽屏：双页翻页'
                        : '当前竖屏：逐页翻页';
                    resolvedDesc = '$baseDesc（$modeHint）';
                  } else {
                    resolvedDesc = baseDesc;
                  }
                  return Text(
                    resolvedDesc,
                    key: const ValueKey<String>('reader_setting_mode_desc'),
                    style: const TextStyle(color: Colors.white60, fontSize: 12),
                  );
                },
              ),
              if (isTwoPageMode) ...[
                const SizedBox(height: 8),
                const Divider(color: Colors.white12, height: 1),
                _switchTile(
                  key: const ValueKey<String>(
                    'reader_setting_two_page_single_cover',
                  ),
                  icon: Icons.book_outlined,
                  title: "封面单页",
                  value: activeSingleCover,
                  onChanged: (v) async {
                    if (isComicScope) {
                      await setComicReaderTwoPageSingleCoverOverride(
                        widget.comicId,
                        v,
                      );
                    } else {
                      await setTwoPageSingleCover(v);
                    }
                    if (mounted) setState(() {});
                  },
                ),
              ],
              if (capabilities.isSinglePageGallery) ...[
                const SizedBox(height: 8),
                const Divider(color: Colors.white12, height: 1),
                Padding(
                  padding: const EdgeInsets.only(top: 10, bottom: 6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _inlineLabel('宽图处理方式'),
                      SegmentedButton<ReaderWidePageMode>(
                        key: const ValueKey<String>(
                          'reader_setting_wide_page_mode',
                        ),
                        showSelectedIcon: false,
                        style: segmentedStyle,
                        segments: [
                          for (final mode in ReaderWidePageMode.values)
                            ButtonSegment<ReaderWidePageMode>(
                              value: mode,
                              label: Text(
                                readerWidePageModeName(mode),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 12),
                              ),
                            ),
                        ],
                        selected: <ReaderWidePageMode>{activeWideMode},
                        onSelectionChanged: (selection) async {
                          if (selection.isEmpty) return;
                          final mode = selection.first;
                          final nextSplit = mode == ReaderWidePageMode.split;
                          final nextRotate = mode == ReaderWidePageMode.rotate;
                          if (isComicScope) {
                            await setComicReaderSplitWidePagesOverride(
                              widget.comicId,
                              nextSplit,
                            );
                            await setComicReaderRotateWidePagesOverride(
                              widget.comicId,
                              nextRotate,
                            );
                          } else {
                            await setReaderSplitWidePages(nextSplit);
                            await setReaderRotateWidePages(nextRotate);
                          }
                          if (mounted) setState(() {});
                        },
                      ),
                      const SizedBox(height: 6),
                      Text(
                        readerWidePageModeDescription(activeWideMode),
                        key: const ValueKey<String>(
                          'reader_setting_wide_page_mode_desc',
                        ),
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
                const Divider(color: Colors.white12, height: 1),
                _switchTile(
                  key: const ValueKey<String>(
                    'reader_setting_invert_wide_split',
                  ),
                  icon: Icons.swap_horiz_outlined,
                  title: "反转跨页切分顺序",
                  subtitle: activeWideMode == ReaderWidePageMode.split
                      ? null
                      : '开启“切分跨页”后可用',
                  enabled: activeWideMode == ReaderWidePageMode.split,
                  value: activeInvertSplit,
                  onChanged: (v) async {
                    if (isComicScope) {
                      await setComicReaderInvertWidePageSplitOverride(
                        widget.comicId,
                        v,
                      );
                    } else {
                      await setReaderInvertWidePageSplit(v);
                    }
                    if (mounted) setState(() {});
                  },
                ),
              ],
            ],
          ),
        ),
      ),
      if (isTwoPageMode) ...[
        const SizedBox(height: 12),
        _sectionSubHeader('双页设置'),
        _inlineLabel('双页方向'),
        SegmentedButton<TwoPageDirection>(
          key: const ValueKey<String>('reader_setting_two_page_direction'),
          showSelectedIcon: false,
          style: segmentedStyle,
          segments: [
            for (final dir in TwoPageDirection.values)
              ButtonSegment<TwoPageDirection>(
                value: dir,
                label: Text(
                  twoPageDirectionName(dir),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12),
                ),
              ),
          ],
          selected: <TwoPageDirection>{currentTwoPageDirection},
          onSelectionChanged: (selection) async {
            if (selection.isEmpty) return;
            await setTwoPageDirection(selection.first);
            if (mounted) setState(() {});
          },
        ),
        const SizedBox(height: 12),
        _inlineLabel('双页排列'),
        SegmentedButton<ReaderTwoPageDirection>(
          key: const ValueKey<String>('reader_setting_two_page_arrangement'),
          showSelectedIcon: false,
          style: segmentedStyle,
          segments: [
            for (final dir in ReaderTwoPageDirection.values)
              ButtonSegment<ReaderTwoPageDirection>(
                value: dir,
                label: Text(
                  readerTwoPageDirectionName(dir),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12),
                ),
              ),
          ],
          selected: <ReaderTwoPageDirection>{currentReaderTwoPageDirection},
          onSelectionChanged: (selection) async {
            if (selection.isEmpty) return;
            await setReaderTwoPageDirection(selection.first);
            if (mounted) setState(() {});
          },
        ),
      ],
      if (capabilities.showContinuousScrollSection) ...[
        const SizedBox(height: 12),
        _inlineLabel('页间留白'),
        SegmentedButton<WebToonPageGap>(
          key: const ValueKey<String>('reader_setting_webtoon_page_gap'),
          showSelectedIcon: false,
          style: segmentedStyle,
          segments: [
            for (final gap in WebToonPageGap.values)
              ButtonSegment<WebToonPageGap>(
                value: gap,
                label: Text(
                  webtoonPageGapShortName(gap),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12),
                ),
              ),
          ],
          selected: <WebToonPageGap>{currentWebToonPageGap},
          onSelectionChanged: (selection) async {
            if (selection.isEmpty) return;
            await setWebToonPageGap(selection.first);
            if (mounted) setState(() {});
          },
        ),
      ],
      if (capabilities.showSideInsetSection) ...[
        const SizedBox(height: 12),
        _sectionSubHeader('画面留白'),
        _inlineLabel('两侧留白方式'),
        SegmentedButton<ReaderSideInsetMode>(
          key: const ValueKey<String>('reader_setting_side_inset_mode'),
          showSelectedIcon: false,
          style: segmentedStyle,
          segments: [
            for (final mode in ReaderSideInsetMode.values)
              ButtonSegment<ReaderSideInsetMode>(
                value: mode,
                label: Text(
                  readerSideInsetModeName(mode),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12),
                ),
              ),
          ],
          selected: <ReaderSideInsetMode>{readerSideInsetMode},
          onSelectionChanged: (selection) async {
            if (selection.isEmpty) return;
            await setReaderSideInsetMode(selection.first);
            if (mounted) setState(() {});
          },
        ),
        const SizedBox(height: 4),
        ValueListenableBuilder<int>(
          valueListenable: readerSideInsetListenable,
          builder: (BuildContext context, int _, Widget? _) {
            return _sliderTile(
              icon: Icons.stay_current_portrait,
              title: "竖屏留白",
              valueLabel: readerSideInsetValueLabel(readerSideInsetPortrait),
              min: 0,
              max: insetMax,
              divisions: insetDivisions,
              value: readerSideInsetPortrait.clamp(0, insetMax).toDouble(),
              onChanged: (value) {
                _dirtySideInsetPortrait = true;
                previewReaderSideInsetPortrait(value.roundToDouble());
              },
              onChangeEnd: (value) async {
                _dirtySideInsetPortrait = false;
                await commitReaderSideInsetPortrait(value.roundToDouble());
              },
            );
          },
        ),
        ValueListenableBuilder<int>(
          valueListenable: readerSideInsetListenable,
          builder: (BuildContext context, int _, Widget? _) {
            return _sliderTile(
              icon: Icons.stay_current_landscape,
              title: "横屏留白",
              valueLabel: readerSideInsetValueLabel(readerSideInsetLandscape),
              min: 0,
              max: insetMax,
              divisions: insetDivisions,
              value: readerSideInsetLandscape.clamp(0, insetMax).toDouble(),
              onChanged: (value) {
                _dirtySideInsetLandscape = true;
                previewReaderSideInsetLandscape(value.roundToDouble());
              },
              onChangeEnd: (value) async {
                _dirtySideInsetLandscape = false;
                await commitReaderSideInsetLandscape(value.roundToDouble());
              },
            );
          },
        ),
      ],
    ];
  }

  List<Widget> _buildDisplayTabChildren({
    required bool isMobilePlatform,
    required bool isAndroidPlatform,
    required ReaderSettingCapabilities capabilities,
  }) {
    Color backgroundSwatchFor(ReaderBackgroundColor mode) {
      switch (mode) {
        case ReaderBackgroundColor.black:
          return Colors.black;
        case ReaderBackgroundColor.gray:
          return readerBackgroundGrayColor;
        case ReaderBackgroundColor.white:
          return Colors.white;
        case ReaderBackgroundColor.automatic:
          return Colors.blueGrey.shade400;
      }
    }

    return [
      _sectionSubHeader('显示与护眼'),
      if (isMobilePlatform)
        _switchTile(
          key: const ValueKey<String>('reader_setting_fullscreen'),
          icon: Icons.fullscreen_outlined,
          title: "全屏阅读",
          value: readerFullscreen,
          onChanged: (v) async {
            final future = setReaderFullscreen(v);
            if (mounted) setState(() {});
            await future;
            if (mounted) setState(() {});
          },
        ),
      if (supportsReaderDisplayCutoutSetting)
        _switchTile(
          key: const ValueKey<String>('reader_setting_display_cutout'),
          icon: Icons.smartphone_outlined,
          title: "在挖孔区域显示内容",
          value: readerShowInCutout,
          onChanged: (v) async {
            final future = setReaderShowInCutout(v);
            if (mounted) setState(() {});
            await future;
            if (mounted) setState(() {});
          },
        ),
      if (isAndroidPlatform) ...[
        _switchTile(
          key: const ValueKey<String>(
            'reader_setting_custom_brightness_enabled',
          ),
          icon: Icons.brightness_6_outlined,
          title: "自定义亮度",
          value: readerCustomBrightnessEnabled,
          onChanged: (v) async {
            final future = setReaderCustomBrightnessEnabled(v);
            if (mounted) setState(() {});
            await future;
            if (mounted) setState(() {});
          },
        ),
        if (readerCustomBrightnessEnabled)
          ValueListenableBuilder<double>(
            valueListenable: readerCustomBrightnessNotifier,
            builder: (BuildContext context, double brightness, Widget? _) {
              return _sliderTile(
                key: const ValueKey<String>(
                  'reader_setting_custom_brightness_slider',
                ),
                icon: Icons.brightness_medium_outlined,
                title: "屏幕亮度",
                valueLabel: "${(brightness * 100).round()}%",
                min: readerCustomBrightnessMin,
                max: readerCustomBrightnessMax,
                divisions: 99,
                value: brightness
                    .clamp(readerCustomBrightnessMin, readerCustomBrightnessMax)
                    .toDouble(),
                onChanged: (value) {
                  _dirtyCustomBrightness = true;
                  previewReaderCustomBrightness(value);
                },
                onChangeEnd: (value) async {
                  _dirtyCustomBrightness = false;
                  await commitReaderCustomBrightness(value);
                },
              );
            },
          ),
      ],
      Padding(
        key: const ValueKey<String>('reader_setting_color_filter_section'),
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _inlineLabel('页面滤镜（仅作用于漫画页面）'),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                AnimatedBuilder(
                  animation: readerColorFilterListenable,
                  builder: (BuildContext context, Widget? _) {
                    return FilterChip(
                      key: const ValueKey<String>('reader_color_filter_none'),
                      label: const Text('原色'),
                      selected: !hasActiveReaderColorFilter,
                      onSelected: (selected) async {
                        if (!selected) return;
                        await resetReaderColorFilters();
                        if (mounted) setState(() {});
                      },
                    );
                  },
                ),
                FilterChip(
                  key: const ValueKey<String>('reader_color_filter_grayscale'),
                  label: const Text('灰度'),
                  selected: readerFilterGrayscale,
                  onSelected: (selected) async {
                    await setReaderFilterGrayscale(selected);
                    if (mounted) setState(() {});
                  },
                ),
                FilterChip(
                  key: const ValueKey<String>('reader_color_filter_invert'),
                  label: const Text('反色'),
                  selected: readerFilterInvert,
                  onSelected: (selected) async {
                    await setReaderFilterInvert(selected);
                    if (mounted) setState(() {});
                  },
                ),
                FilterChip(
                  key: const ValueKey<String>('reader_color_filter_warm'),
                  label: const Text('暖色'),
                  selected: readerFilterWarm,
                  onSelected: (selected) async {
                    await setReaderFilterWarm(selected);
                    if (mounted) setState(() {});
                  },
                ),
              ],
            ),
          ],
        ),
      ),
      if (readerFilterWarm)
        ValueListenableBuilder<double>(
          valueListenable: readerFilterWarmStrengthNotifier,
          builder: (BuildContext context, double warmStrength, Widget? _) {
            return _sliderTile(
              key: const ValueKey<String>(
                'reader_setting_warm_strength_slider',
              ),
              icon: Icons.wb_sunny_outlined,
              title: "暖色强度",
              valueLabel: "${(warmStrength * 100).round()}%",
              min: readerFilterWarmMinStrength,
              max: readerFilterWarmMaxStrength,
              divisions: 20,
              value: warmStrength
                  .clamp(
                    readerFilterWarmMinStrength,
                    readerFilterWarmMaxStrength,
                  )
                  .toDouble(),
              onChanged: (value) {
                _dirtyWarmStrength = true;
                previewReaderFilterWarmStrength(value);
              },
              onChangeEnd: (value) async {
                _dirtyWarmStrength = false;
                await commitReaderFilterWarmStrength(value);
              },
            );
          },
        ),
      _switchTile(
        key: const ValueKey<String>(
          'reader_setting_custom_color_filter_enabled',
        ),
        icon: Icons.palette_outlined,
        title: "自定义滤镜",
        subtitle: "自定义 RGBA 颜色叠加与混合模式（仅作用于漫画页面）",
        value: readerFilterCustomEnabled,
        onChanged: (v) async {
          final future = setReaderFilterCustomEnabled(v);
          if (mounted) setState(() {});
          await future;
          if (mounted) setState(() {});
        },
      ),
      if (readerFilterCustomEnabled) _buildCustomColorFilterCard(),
      const Divider(color: Colors.white24),
      _sectionSubHeader('墨水屏防残影'),
      _switchTile(
        key: const ValueKey<String>('reader_setting_eink_flash_enabled'),
        icon: Icons.flash_on_outlined,
        title: "翻页闪烁刷新",
        subtitle: "翻页时短暂闪烁全屏，减少墨水屏残影",
        value: readerEinkFlashEnabled,
        onChanged: (v) async {
          final future = setReaderEinkFlashEnabled(v);
          if (mounted) setState(() {});
          await future;
          if (mounted) setState(() {});
        },
      ),
      if (readerEinkFlashEnabled) ...[
        Padding(
          key: const ValueKey<String>('reader_setting_eink_flash_color'),
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _inlineLabel('闪烁颜色'),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final color in ReaderEinkFlashColor.values)
                    ChoiceChip(
                      key: ValueKey<String>(
                        'reader_eink_flash_color_${color.name}',
                      ),
                      label: Text(readerEinkFlashColorName(color)),
                      selected: readerEinkFlashColor == color,
                      onSelected: (selected) async {
                        if (!selected) return;
                        await setReaderEinkFlashColor(color);
                        if (mounted) setState(() {});
                      },
                    ),
                ],
              ),
            ],
          ),
        ),
        _sliderTile(
          key: const ValueKey<String>('reader_setting_eink_flash_duration'),
          icon: Icons.timer_outlined,
          title: "闪烁时长",
          valueLabel: "${readerEinkFlashDurationMs}ms",
          min: readerEinkFlashDurationMinMs.toDouble(),
          max: readerEinkFlashDurationMaxMs.toDouble(),
          divisions:
              (readerEinkFlashDurationMaxMs - readerEinkFlashDurationMinMs) ~/
              readerEinkFlashDurationStepMs,
          value: clampReaderEinkFlashDurationMs(
            readerEinkFlashDurationMs,
          ).toDouble(),
          onChanged: (value) {
            _dirtyEinkFlashDuration = true;
            previewReaderEinkFlashDurationMs(value.round());
            if (mounted) setState(() {});
          },
          onChangeEnd: (value) async {
            _dirtyEinkFlashDuration = false;
            await commitReaderEinkFlashDurationMs(value.round());
            if (mounted) setState(() {});
          },
        ),
        _sliderTile(
          key: const ValueKey<String>('reader_setting_eink_flash_interval'),
          icon: Icons.repeat_outlined,
          title: "闪烁间隔",
          valueLabel: "每 $readerEinkFlashInterval 页",
          min: readerEinkFlashIntervalMin.toDouble(),
          max: readerEinkFlashIntervalMax.toDouble(),
          divisions: readerEinkFlashIntervalMax - readerEinkFlashIntervalMin,
          value: clampReaderEinkFlashInterval(
            readerEinkFlashInterval,
          ).toDouble(),
          onChanged: (value) {
            _dirtyEinkFlashInterval = true;
            previewReaderEinkFlashInterval(value.round());
            if (mounted) setState(() {});
          },
          onChangeEnd: (value) async {
            _dirtyEinkFlashInterval = false;
            await commitReaderEinkFlashInterval(value.round());
            if (mounted) setState(() {});
          },
        ),
      ],
      if (capabilities.showReaderTrim) ...[
        if (capabilities.showContinuousScrollSection)
          const ReaderTrimSetting()
        else
          const ReaderPagedTrimSetting(),
      ],
      _switchTile(
        key: const ValueKey<String>('reader_setting_dim_enabled'),
        icon: Icons.brightness_4_outlined,
        title: "夜间调暗遮罩",
        value: readerDimOverlayEnabled,
        onChanged: (v) async {
          final future = setReaderDimOverlayEnabled(v);
          if (mounted) setState(() {});
          await future;
          if (mounted) setState(() {});
        },
      ),
      if (readerDimOverlayEnabled)
        ValueListenableBuilder<double>(
          valueListenable: readerDimOverlayOpacityNotifier,
          builder: (BuildContext context, double dimOpacity, Widget? _) {
            return _sliderTile(
              key: const ValueKey<String>('reader_setting_dim_opacity'),
              icon: Icons.tune,
              title: "调暗强度",
              valueLabel: "${(dimOpacity * 100).round()}%",
              min: readerDimOverlayMinOpacity,
              max: readerDimOverlayMaxOpacity,
              divisions: 15,
              value: dimOpacity
                  .clamp(readerDimOverlayMinOpacity, readerDimOverlayMaxOpacity)
                  .toDouble(),
              onChanged: (value) {
                _dirtyDimOpacity = true;
                previewReaderDimOverlayOpacity(value);
              },
              onChangeEnd: (value) async {
                _dirtyDimOpacity = false;
                await commitReaderDimOverlayOpacity(value);
              },
            );
          },
        ),
      Padding(
        key: const ValueKey<String>('reader_setting_background'),
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _inlineLabel('阅读背景'),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final bg in ReaderBackgroundColor.values)
                  ChoiceChip(
                    key: ValueKey<String>('reader_setting_bg_${bg.name}'),
                    avatar: Container(
                      width: 14,
                      height: 14,
                      decoration: BoxDecoration(
                        color: backgroundSwatchFor(bg),
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white54),
                      ),
                    ),
                    label: Text(readerBackgroundName(bg)),
                    selected: currentReaderBackground == bg,
                    onSelected: (selected) async {
                      if (!selected) return;
                      await setReaderBackground(bg);
                      if (mounted) setState(() {});
                    },
                  ),
              ],
            ),
          ],
        ),
      ),
    ];
  }

  List<Widget> _buildControlsTabChildren({
    required BuildContext context,
    required ReaderDirection activeDirection,
    required bool isThreeAreaController,
    required bool isMobilePlatform,
    required bool isAndroidPlatform,
    required ReaderSettingCapabilities capabilities,
    required ButtonStyle segmentedStyle,
    required bool zoomStartEnabled,
    required int scrollByScreenPercentage,
    required int wheelEventsPerPage,
    required int wheelStepPercent,
    required double zoomMinScale,
    required double zoomMaxScale,
    required double zoomDoubleTapScale,
    required double gestureSpeed,
  }) {
    return [
      _sectionSubHeader('交互与控制'),
      Padding(
        key: const ValueKey<String>('reader_setting_controller_type'),
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _inlineLabel('控制器'),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final type in ReaderControllerType.values)
                  ChoiceChip(
                    key: ValueKey<String>(
                      'reader_setting_controller_${type.name}',
                    ),
                    label: Text(readerControllerTypeName(type)),
                    selected: currentReaderControllerType == type,
                    onSelected: (selected) async {
                      if (!selected) return;
                      await setReaderControllerType(type);
                      if (mounted) setState(() {});
                    },
                  ),
              ],
            ),
          ],
        ),
      ),
      if (!isThreeAreaController)
        Padding(
          key: const ValueKey<String>('reader_setting_tap_zone_mode_banner'),
          padding: const EdgeInsets.only(bottom: 8),
          child: Material(
            color: Colors.white.withValues(alpha: 0.08),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: const BorderSide(color: Colors.white24),
            ),
            clipBehavior: Clip.antiAlias,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
              child: Row(
                children: [
                  const Icon(
                    Icons.info_outline,
                    size: 18,
                    color: Colors.white70,
                  ),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      '触控分区仅在“三区域”控制器模式下生效',
                      style: TextStyle(color: Colors.white70, fontSize: 12),
                    ),
                  ),
                  const SizedBox(width: 8),
                  TextButton(
                    key: const ValueKey<String>(
                      'reader_setting_enable_three_area',
                    ),
                    onPressed: () async {
                      await setReaderControllerType(
                        ReaderControllerType.threeArea,
                      );
                      if (mounted) setState(() {});
                    },
                    child: const Text('一键开启'),
                  ),
                ],
              ),
            ),
          ),
        ),
      Padding(
        key: const ValueKey<String>('reader_setting_tap_zone_section'),
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                '触控分区方案',
                style: TextStyle(
                  color: isThreeAreaController ? Colors.white : Colors.white54,
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            Material(
              color: const Color(0xFF262629),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: const BorderSide(color: Colors.white12),
              ),
              clipBehavior: Clip.antiAlias,
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    ReaderTapZoneMiniPreview(
                      key: const ValueKey<String>(
                        'reader_setting_tap_zone_mini_preview',
                      ),
                      preset: currentReaderTapZonePreset,
                      invert: currentReaderTapZoneInvert,
                      direction: activeDirection,
                      enabled: isThreeAreaController,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            readerTapZonePresetName(currentReaderTapZonePreset),
                            style: TextStyle(
                              color: isThreeAreaController
                                  ? Colors.white
                                  : Colors.white54,
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            readerTapZonePresetDescription(
                              currentReaderTapZonePreset,
                            ),
                            key: const ValueKey<String>(
                              'reader_setting_tap_zone_description',
                            ),
                            style: TextStyle(
                              color: isThreeAreaController
                                  ? Colors.white70
                                  : Colors.white38,
                              fontSize: 12,
                            ),
                          ),
                          const SizedBox(height: 8),
                          OutlinedButton.icon(
                            key: const ValueKey<String>(
                              'reader_setting_tap_zone_fullscreen_preview',
                            ),
                            onPressed:
                                isThreeAreaController &&
                                    widget.onPreviewTapZoneOverlay != null
                                ? () => widget.onPreviewTapZoneOverlay!()
                                : null,
                            style: OutlinedButton.styleFrom(
                              foregroundColor: Colors.white,
                              disabledForegroundColor: Colors.white38,
                              side: BorderSide(
                                color: isThreeAreaController
                                    ? Colors.white30
                                    : Colors.white12,
                              ),
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 6,
                              ),
                            ),
                            icon: const Icon(Icons.fullscreen, size: 16),
                            label: const Text(
                              '全屏预览分区',
                              style: TextStyle(fontSize: 12),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final preset in ReaderTapZonePreset.values)
                  ChoiceChip(
                    key: ValueKey<String>(
                      'reader_tap_zone_preset_${preset.name}',
                    ),
                    label: Text(readerTapZonePresetName(preset)),
                    selected: currentReaderTapZonePreset == preset,
                    onSelected: isThreeAreaController
                        ? (selected) async {
                            if (!selected) return;
                            await setReaderTapZonePreset(preset);
                            if (mounted) setState(() {});
                          }
                        : null,
                  ),
              ],
            ),
            const SizedBox(height: 10),
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(
                '反转触控分区',
                style: TextStyle(
                  color: isThreeAreaController ? Colors.white : Colors.white54,
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            SegmentedButton<ReaderTapZoneInvert>(
              key: const ValueKey<String>('reader_setting_tap_zone_invert'),
              showSelectedIcon: false,
              style: segmentedStyle,
              segments: [
                for (final invert in ReaderTapZoneInvert.values)
                  ButtonSegment<ReaderTapZoneInvert>(
                    value: invert,
                    label: Text(
                      readerTapZoneInvertName(invert),
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
              ],
              selected: <ReaderTapZoneInvert>{currentReaderTapZoneInvert},
              onSelectionChanged: isThreeAreaController
                  ? (selection) async {
                      if (selection.isEmpty) return;
                      await setReaderTapZoneInvert(selection.first);
                      if (mounted) setState(() {});
                    }
                  : null,
            ),
          ],
        ),
      ),
      _switchTile(
        key: const ValueKey<String>('reader_setting_tap_zone_overlay'),
        icon: Icons.grid_view_outlined,
        title: "打开章节时显示触控分区提示",
        subtitle: isThreeAreaController ? null : '切换为“三区域”控制器后可用',
        enabled: isThreeAreaController,
        value: readerTapZoneShowOverlayOnStart,
        onChanged: (v) async {
          await setReaderTapZoneShowOverlayOnStart(v);
          if (mounted) setState(() {});
        },
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _inlineLabel('进度条位置'),
            SegmentedButton<ReaderSliderPosition>(
              key: const ValueKey<String>('reader_setting_slider_position'),
              showSelectedIcon: false,
              style: segmentedStyle,
              segments: [
                for (final pos in ReaderSliderPosition.values)
                  ButtonSegment<ReaderSliderPosition>(
                    value: pos,
                    label: Text(
                      readerSliderPositionName(pos),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
              ],
              selected: <ReaderSliderPosition>{currentReaderSliderPosition},
              onSelectionChanged: (selection) async {
                if (selection.isEmpty) return;
                await setReaderSliderPosition(selection.first);
                if (mounted) setState(() {});
              },
            ),
          ],
        ),
      ),
      _switchTile(
        icon: Icons.access_time_filled_outlined,
        title: "阅读器无翻页动画",
        value: noReaderAnime,
        onChanged: (v) async {
          await setNoReaderAnime(v);
          if (mounted) setState(() {});
        },
      ),
      _switchTile(
        key: const ValueKey<String>('reader_setting_show_chapter_transition'),
        icon: Icons.auto_stories_outlined,
        title: "显示章节过渡页",
        value: currentReaderShowChapterTransition,
        onChanged: (v) async {
          await setReaderShowChapterTransition(v);
          if (mounted) setState(() {});
        },
      ),
      if (isMobilePlatform) ...[
        _switchTile(
          key: const ValueKey<String>('reader_setting_keep_screen_on'),
          icon: Icons.screen_lock_portrait_outlined,
          title: "屏幕常亮",
          value: readerKeepScreenOn,
          onChanged: (v) async {
            final future = setReaderKeepScreenOn(v);
            if (mounted) setState(() {});
            await future;
            if (mounted) setState(() {});
          },
        ),
        Padding(
          key: const ValueKey<String>('reader_setting_orientation'),
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _inlineLabel('阅读器方向'),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final orientation in ReaderOrientation.values)
                    ChoiceChip(
                      key: ValueKey<String>(
                        'reader_setting_orientation_${orientation.name}',
                      ),
                      label: Text(readerOrientationName(orientation)),
                      selected: currentReaderOrientation == orientation,
                      onSelected: (selected) async {
                        if (!selected) return;
                        await setReaderOrientation(orientation);
                        if (mounted) setState(() {});
                      },
                    ),
                ],
              ),
            ],
          ),
        ),
      ],
      if (isAndroidPlatform) ...[
        _switchTile(
          key: const ValueKey<String>('reader_setting_volume_controller'),
          icon: Icons.volume_up_outlined,
          title: "音量键翻页",
          value: volumeController,
          onChanged: (v) async {
            final future = setVolumeController(v);
            if (mounted) setState(() {});
            await future;
            if (mounted) setState(() {});
          },
        ),
        if (volumeController)
          _switchTile(
            key: const ValueKey<String>('reader_setting_volume_invert'),
            icon: Icons.swap_vert_outlined,
            title: "反转音量键方向",
            value: volumeControllerInvert,
            onChanged: (v) async {
              final future = setVolumeControllerInvert(v);
              if (mounted) setState(() {});
              await future;
              if (mounted) setState(() {});
            },
          ),
      ],
      if (capabilities.showContinuousScrollSection) ...[
        const Divider(color: Colors.white24),
        _sectionSubHeader('连续滚动'),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _inlineLabel('滚动自动隐藏工具栏'),
              SegmentedButton<WebToonScrollHideToolbar>(
                key: const ValueKey<String>(
                  'reader_setting_webtoon_scroll_hide_toolbar',
                ),
                showSelectedIcon: false,
                style: segmentedStyle,
                segments: [
                  for (final mode in WebToonScrollHideToolbar.values)
                    ButtonSegment<WebToonScrollHideToolbar>(
                      value: mode,
                      label: Text(
                        webtoonScrollHideToolbarShortName(mode),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                ],
                selected: <WebToonScrollHideToolbar>{
                  currentWebToonScrollHideToolbar,
                },
                onSelectionChanged: (selection) async {
                  if (selection.isEmpty) return;
                  await setWebToonScrollHideToolbar(selection.first);
                  if (mounted) setState(() {});
                },
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _inlineLabel('连续滚动方式'),
              SegmentedButton<WebToonScrollMode>(
                key: const ValueKey<String>(
                  'reader_setting_webtoon_scroll_mode',
                ),
                showSelectedIcon: false,
                style: segmentedStyle,
                segments: [
                  for (final mode in WebToonScrollMode.values)
                    ButtonSegment<WebToonScrollMode>(
                      value: mode,
                      label: Text(
                        webToonScrollModeName(mode),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                ],
                selected: <WebToonScrollMode>{currentWebToonScrollMode},
                onSelectionChanged: (selection) async {
                  if (selection.isEmpty) return;
                  await setWebToonScrollMode(selection.first);
                  if (mounted) setState(() {});
                },
              ),
            ],
          ),
        ),
        _sliderTile(
          key: const ValueKey<String>(
            'reader_setting_webtoon_auto_scroll_speed',
          ),
          icon: Icons.play_circle_outline,
          title: "自动滚动速度",
          valueLabel: formatWebToonAutoScrollSpeed(
            currentWebToonAutoScrollSpeed,
          ),
          min: webtoonAutoScrollSpeedMin,
          max: webtoonAutoScrollSpeedMax,
          divisions: 44,
          value: currentWebToonAutoScrollSpeed
              .clamp(webtoonAutoScrollSpeedMin, webtoonAutoScrollSpeedMax)
              .toDouble(),
          onChanged: (value) {
            previewWebToonAutoScrollSpeed(value);
            if (mounted) setState(() {});
          },
          onChangeEnd: (value) async {
            await commitWebToonAutoScrollSpeed(value);
            if (mounted) setState(() {});
          },
        ),
        if (capabilities.showScrollByScreenPercentage)
          _sliderTile(
            icon: Icons.straighten,
            title: "按距离翻页长度",
            valueLabel: "$scrollByScreenPercentage%屏幕",
            min: 5,
            max: 110,
            divisions: 105,
            value: scrollByScreenPercentage.clamp(5, 110).toDouble(),
            onChanged: (value) {
              final next = value.toInt();
              if (next != scrollByScreenPercentage && mounted) {
                setState(() {
                  _draftScrollByScreenPercentage = next;
                });
              }
            },
            onChangeEnd: (value) async {
              final next = value.toInt();
              _draftScrollByScreenPercentage = null;
              if (next != currentReaderScrollByScreenPercentage) {
                await setReaderScrollByScreenPercentage(next);
              }
              if (mounted) setState(() {});
            },
          ),
      ],
      if (capabilities.isPagedGallery) ...[
        const Divider(color: Colors.white24),
        _sectionSubHeader('自动翻页'),
        _sliderTile(
          key: const ValueKey<String>(
            'reader_setting_paged_auto_turn_interval',
          ),
          icon: Icons.play_circle_outline,
          title: "自动翻页间隔",
          valueLabel: formatPagedAutoTurnInterval(currentPagedAutoTurnInterval),
          min: pagedAutoTurnIntervalMin.toDouble(),
          max: pagedAutoTurnIntervalMax.toDouble(),
          divisions: pagedAutoTurnIntervalMax - pagedAutoTurnIntervalMin,
          value: clampPagedAutoTurnInterval(
            currentPagedAutoTurnInterval,
          ).toDouble(),
          onChanged: (value) {
            previewPagedAutoTurnInterval(value.round());
            if (mounted) setState(() {});
          },
          onChangeEnd: (value) async {
            await commitPagedAutoTurnInterval(value.round());
            if (mounted) setState(() {});
          },
        ),
      ],
      if (capabilities.showZoomGestureSection) ...[
        const Divider(color: Colors.white24),
        _sectionSubHeader('缩放与手势'),
        if (capabilities.showPagedScaleControls)
          Padding(
            key: const ValueKey<String>('reader_setting_paged_scale_section'),
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _inlineLabel('翻页缩放方式'),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final scaleType in ReaderScaleType.values)
                      ChoiceChip(
                        key: ValueKey<String>(
                          'reader_scale_type_${scaleType.name}',
                        ),
                        label: Text(
                          readerScaleTypeName(scaleType),
                          overflow: TextOverflow.ellipsis,
                        ),
                        selected: currentReaderScaleType == scaleType,
                        onSelected: (selected) async {
                          if (!selected) return;
                          await setReaderScaleType(scaleType);
                          if (mounted) setState(() {});
                        },
                      ),
                  ],
                ),
                if (capabilities.isSinglePageGallery) ...[
                  const SizedBox(height: 8),
                  SwitchListTile.adaptive(
                    key: const ValueKey<String>(
                      'reader_setting_landscape_zoom',
                    ),
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    title: const Text(
                      '宽图自动缩放',
                      style: TextStyle(color: Colors.white, fontSize: 14),
                    ),
                    subtitle: const Text(
                      '适应屏幕模式下，自动将宽图放大至视口高度并按起始位置对齐',
                      style: TextStyle(color: Colors.white60, fontSize: 12),
                    ),
                    value: currentReaderLandscapeZoom,
                    onChanged: (value) async {
                      await setReaderLandscapeZoom(value);
                      if (mounted) setState(() {});
                    },
                  ),
                ],
                const SizedBox(height: 12),
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(
                    '缩放起始位置',
                    style: TextStyle(
                      color: zoomStartEnabled ? Colors.white : Colors.white54,
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                SegmentedButton<ReaderZoomStart>(
                  key: const ValueKey<String>('reader_setting_zoom_start'),
                  showSelectedIcon: false,
                  style: segmentedStyle,
                  segments: [
                    for (final start in ReaderZoomStart.values)
                      ButtonSegment<ReaderZoomStart>(
                        value: start,
                        label: Text(
                          readerZoomStartName(start),
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                  ],
                  selected: <ReaderZoomStart>{currentReaderZoomStart},
                  onSelectionChanged: zoomStartEnabled
                      ? (selection) async {
                          if (selection.isEmpty) return;
                          await setReaderZoomStart(selection.first);
                          if (mounted) setState(() {});
                        }
                      : null,
                ),
                if (!zoomStartEnabled)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      readerZoomStartInactiveReason(currentReaderScaleType),
                      key: const ValueKey<String>(
                        'reader_setting_zoom_start_hint',
                      ),
                      style: const TextStyle(
                        color: Colors.white54,
                        fontSize: 12,
                      ),
                    ),
                  )
                else if (currentReaderZoomStart == ReaderZoomStart.automatic)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      '当前阅读方向（${readerDirectionName(activeDirection, context)}）将自动从${readerZoomStartName(resolveEffectiveZoomStart(ReaderZoomStart.automatic, activeDirection))}开始',
                      key: const ValueKey<String>(
                        'reader_setting_zoom_start_hint',
                      ),
                      style: const TextStyle(
                        color: Colors.white60,
                        fontSize: 12,
                      ),
                    ),
                  ),
                const SizedBox(height: 8),
                SwitchListTile.adaptive(
                  key: const ValueKey<String>('reader_setting_navigate_pan'),
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: const Text(
                    '缩放时先平移再翻页',
                    style: TextStyle(color: Colors.white, fontSize: 14),
                  ),
                  subtitle: const Text(
                    '点击翻页区或按音量键时，先平移当前缩放页，到达边缘后再翻页',
                    style: TextStyle(color: Colors.white60, fontSize: 12),
                  ),
                  value: currentReaderNavigatePan,
                  onChanged: (value) async {
                    await setReaderNavigatePan(value);
                    if (mounted) setState(() {});
                  },
                ),
              ],
            ),
          ),
        if (capabilities.showFreeZoomControls)
          _sliderTile(
            icon: Icons.zoom_out_map,
            title: "缩小倍数",
            valueLabel: "${zoomMinScale.toStringAsFixed(1)}x",
            min: 0.1,
            max: 1.0,
            divisions: 9,
            value: zoomMinScale.clamp(0.1, 1.0).toDouble(),
            onChanged: (value) {
              final next = (value * 10).roundToDouble() / 10;
              if ((next - zoomMinScale).abs() > 1e-6 && mounted) {
                setState(() {
                  _draftZoomMinScale = next;
                });
              }
            },
            onChangeEnd: (value) async {
              final next = (value * 10).roundToDouble() / 10;
              _draftZoomMinScale = null;
              if ((next - readerZoomMinScale).abs() > 1e-6) {
                await setReaderZoomMinScale(next);
              }
              if (mounted) setState(() {});
            },
          ),
        if (capabilities.showZoomMaxScale)
          _sliderTile(
            icon: Icons.zoom_in,
            title: "放大倍数",
            valueLabel: "${zoomMaxScale.toStringAsFixed(1)}x",
            min: 1.0,
            max: 30.0,
            divisions: 29,
            value: zoomMaxScale.clamp(1.0, 30.0).toDouble(),
            onChanged: (value) {
              final next = value.roundToDouble();
              if ((next - zoomMaxScale).abs() > 1e-6 && mounted) {
                setState(() {
                  _draftZoomMaxScale = next;
                });
              }
            },
            onChangeEnd: (value) async {
              final next = value.roundToDouble();
              _draftZoomMaxScale = null;
              if ((next - readerZoomMaxScale).abs() > 1e-6) {
                await setReaderZoomMaxScale(next);
              }
              if (mounted) setState(() {});
            },
          ),
        if (capabilities.showFreeZoomControls) ...[
          _sliderTile(
            icon: Icons.touch_app,
            title: "双击缩放倍数",
            valueLabel: "${zoomDoubleTapScale.toStringAsFixed(1)}x",
            min: 1.5,
            max: 5.0,
            divisions: 7,
            value: zoomDoubleTapScale.clamp(1.5, 5.0).toDouble(),
            onChanged: (value) {
              final next = (value * 2).roundToDouble() / 2;
              if ((next - zoomDoubleTapScale).abs() > 1e-6 && mounted) {
                setState(() {
                  _draftZoomDoubleTapScale = next;
                });
              }
            },
            onChangeEnd: (value) async {
              final next = (value * 2).roundToDouble() / 2;
              _draftZoomDoubleTapScale = null;
              if ((next - readerZoomDoubleTapScale).abs() > 1e-6) {
                await setReaderZoomDoubleTapScale(next);
              }
              if (mounted) setState(() {});
            },
          ),
          _switchTile(
            icon: Icons.border_inner,
            title: "锁定拖动边界",
            value: dragRegionLock,
            onChanged: (target) async {
              await setDragRegionLock(target);
              if (mounted) setState(() {});
            },
          ),
          _sliderTile(
            icon: Icons.speed,
            title: "手势速度倍率",
            valueLabel: "${gestureSpeed.toStringAsFixed(1)}x",
            min: 0.1,
            max: 5.0,
            divisions: 49,
            value: gestureSpeed.clamp(0.1, 5.0).toDouble(),
            onChanged: (value) {
              final next = (value * 10).roundToDouble() / 10;
              if ((next - gestureSpeed).abs() > 1e-6 && mounted) {
                setState(() {
                  _draftGestureSpeed = next;
                });
              }
            },
            onChangeEnd: (value) async {
              final next = (value * 10).roundToDouble() / 10;
              _draftGestureSpeed = null;
              if ((next - currentGestureSpeed).abs() > 1e-6) {
                await setGestureSpeed(next);
              }
              if (mounted) setState(() {});
            },
          ),
        ],
      ],
      if (capabilities.showDesktopWheelSection) ...[
        const Divider(color: Colors.white24),
        _sectionSubHeader('桌面滚轮'),
        if (capabilities.showDesktopWheelModeAndStep)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _inlineLabel('滚轮翻页方式'),
                SegmentedButton<ReaderWheelMode>(
                  key: const ValueKey<String>('reader_setting_wheel_mode'),
                  showSelectedIcon: false,
                  style: segmentedStyle,
                  segments: [
                    for (final mode in ReaderWheelMode.values)
                      ButtonSegment<ReaderWheelMode>(
                        value: mode,
                        label: Text(
                          readerWheelModeLabel(mode),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                  ],
                  selected: <ReaderWheelMode>{readerWheelMode},
                  onSelectionChanged: (selection) async {
                    if (selection.isEmpty) return;
                    await setReaderWheelMode(selection.first);
                    if (mounted) setState(() {});
                  },
                ),
              ],
            ),
          ),
        if (capabilities.showDesktopWheelPageControls)
          _sliderTile(
            icon: Icons.unfold_more,
            title: "滚轮翻一页所需次数",
            valueLabel: "$wheelEventsPerPage",
            min: 1,
            max: 4,
            divisions: 3,
            value: wheelEventsPerPage.clamp(1, 4).toDouble(),
            onChanged: (value) {
              final next = value.round();
              if (next != wheelEventsPerPage && mounted) {
                setState(() {
                  _draftWheelEventsPerPage = next;
                });
              }
            },
            onChangeEnd: (value) async {
              final next = value.round();
              _draftWheelEventsPerPage = null;
              if (next != readerWheelEventsPerPage) {
                await setReaderWheelEventsPerPage(next);
              }
              if (mounted) setState(() {});
            },
          ),
        if (capabilities.showDesktopWheelModeAndStep)
          _sliderTile(
            icon: Icons.swap_vert,
            title: "滚轮每次滚动距离",
            valueLabel: "$wheelStepPercent%",
            min: 10,
            max: 100,
            divisions: 90,
            value: wheelStepPercent.clamp(10, 100).toDouble(),
            onChanged: (value) {
              final next = value.round();
              if (next != wheelStepPercent && mounted) {
                setState(() {
                  _draftWheelStepPercent = next;
                });
              }
            },
            onChangeEnd: (value) async {
              final next = value.round();
              _draftWheelStepPercent = null;
              if (next != readerWheelStepPercent) {
                await setReaderWheelStepPercent(next);
              }
              if (mounted) setState(() {});
            },
          ),
        if (capabilities.showDesktopWheelPageControls)
          _switchTile(
            icon: Icons.animation,
            title: "取消滚轮翻页动画",
            value: readerWheelNoAnimation(),
            onChanged: (value) async {
              await setReaderWheelNoAnimation(value);
              if (mounted) setState(() {});
            },
          ),
      ],
    ];
  }

  Widget _buildCustomColorFilterCard() {
    Widget channelSlider({
      required Key key,
      required String label,
      required ValueListenable<int> valueListenable,
      required Color accent,
      required ValueChanged<int> onPreview,
      required Future<void> Function(int) onCommit,
    }) {
      return ValueListenableBuilder<int>(
        valueListenable: valueListenable,
        builder: (BuildContext context, int value, Widget? _) {
          return Row(
            children: [
              SizedBox(
                width: 56,
                child: Text(
                  label,
                  style: const TextStyle(color: Colors.white70, fontSize: 13),
                ),
              ),
              Expanded(
                child: SliderTheme(
                  data: Theme.of(context).sliderTheme.copyWith(
                    activeTrackColor: accent,
                    thumbColor: accent,
                    overlayColor: accent.withValues(alpha: 0.22),
                  ),
                  child: Slider(
                    key: key,
                    min: readerFilterCustomChannelMin.toDouble(),
                    max: readerFilterCustomChannelMax.toDouble(),
                    divisions:
                        readerFilterCustomChannelMax -
                        readerFilterCustomChannelMin,
                    value: value
                        .clamp(
                          readerFilterCustomChannelMin,
                          readerFilterCustomChannelMax,
                        )
                        .toDouble(),
                    onChanged: (next) {
                      _dirtyCustomColorFilter = true;
                      onPreview(next.round());
                    },
                    onChangeEnd: (next) async {
                      _dirtyCustomColorFilter = false;
                      await onCommit(next.round());
                    },
                  ),
                ),
              ),
              SizedBox(
                width: 34,
                child: Text(
                  '$value',
                  textAlign: TextAlign.end,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 13,
                    fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
          );
        },
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 2, 4, 8),
      child: Material(
        key: const ValueKey<String>('reader_setting_custom_color_filter_card'),
        color: const Color(0xFF242428),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: const BorderSide(color: Colors.white12),
        ),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AnimatedBuilder(
                animation: readerColorFilterListenable,
                builder: (BuildContext context, Widget? _) {
                  final r = readerFilterCustomRed;
                  final g = readerFilterCustomGreen;
                  final b = readerFilterCustomBlue;
                  final a = readerFilterCustomAlpha;
                  final blendMode = readerFilterCustomBlendMode;
                  final swatchColor = Color.fromARGB(a, r, g, b);
                  return Row(
                    children: [
                      Container(
                        key: const ValueKey<String>(
                          'reader_custom_color_filter_swatch',
                        ),
                        width: 28,
                        height: 28,
                        decoration: BoxDecoration(
                          color: const Color(0xFF3A3A40),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: Colors.white24),
                        ),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: swatchColor,
                            borderRadius: BorderRadius.circular(7),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'RGBA($r, $g, $b, $a)',
                              key: const ValueKey<String>(
                                'reader_custom_color_filter_summary',
                              ),
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 13,
                                fontWeight: FontWeight.w500,
                                fontFeatures: <FontFeature>[
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                            Text(
                              '混合模式：${blendMode.label}',
                              style: const TextStyle(
                                color: Colors.white60,
                                fontSize: 11,
                              ),
                            ),
                          ],
                        ),
                      ),
                      TextButton(
                        key: const ValueKey<String>(
                          'reader_custom_color_filter_reset',
                        ),
                        onPressed: () async {
                          _dirtyCustomColorFilter = false;
                          await resetReaderFilterCustomRgba();
                        },
                        child: const Text('重置'),
                      ),
                    ],
                  );
                },
              ),
              const SizedBox(height: 6),
              channelSlider(
                key: const ValueKey<String>('reader_custom_color_filter_r'),
                label: '红 R',
                valueListenable: readerFilterCustomRedNotifier,
                accent: const Color(0xFFFF6B6B),
                onPreview: (v) => previewReaderFilterCustomRgba(r: v),
                onCommit: (v) => commitReaderFilterCustomRgba(r: v),
              ),
              channelSlider(
                key: const ValueKey<String>('reader_custom_color_filter_g'),
                label: '绿 G',
                valueListenable: readerFilterCustomGreenNotifier,
                accent: const Color(0xFF51CF66),
                onPreview: (v) => previewReaderFilterCustomRgba(g: v),
                onCommit: (v) => commitReaderFilterCustomRgba(g: v),
              ),
              channelSlider(
                key: const ValueKey<String>('reader_custom_color_filter_b'),
                label: '蓝 B',
                valueListenable: readerFilterCustomBlueNotifier,
                accent: const Color(0xFF5C9EFF),
                onPreview: (v) => previewReaderFilterCustomRgba(b: v),
                onCommit: (v) => commitReaderFilterCustomRgba(b: v),
              ),
              channelSlider(
                key: const ValueKey<String>('reader_custom_color_filter_a'),
                label: '透明 A',
                valueListenable: readerFilterCustomAlphaNotifier,
                accent: Colors.white,
                onPreview: (v) => previewReaderFilterCustomRgba(a: v),
                onCommit: (v) => commitReaderFilterCustomRgba(a: v),
              ),
              const SizedBox(height: 8),
              const Text(
                '混合模式',
                style: TextStyle(color: Colors.white70, fontSize: 12),
              ),
              const SizedBox(height: 6),
              ValueListenableBuilder<ReaderCustomColorBlendMode>(
                valueListenable: readerFilterCustomBlendModeNotifier,
                builder:
                    (
                      BuildContext context,
                      ReaderCustomColorBlendMode blendMode,
                      Widget? _,
                    ) {
                      return Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final mode in ReaderCustomColorBlendMode.values)
                            ChoiceChip(
                              key: ValueKey<String>(
                                'reader_custom_color_blend_${mode.name}',
                              ),
                              label: Text(mode.label),
                              selected: blendMode == mode,
                              onSelected: (selected) async {
                                if (!selected) return;
                                await setReaderFilterCustomBlendMode(mode);
                              },
                            ),
                        ],
                      );
                    },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _inlineLabel(String title) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(
        title,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 14,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }

  Widget _sectionSubHeader(String title) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 12, 4, 4),
      child: Text(
        title,
        style: const TextStyle(
          color: Colors.white60,
          fontSize: 12,
          fontWeight: FontWeight.w500,
          letterSpacing: 0.4,
        ),
      ),
    );
  }

  Widget _switchTile({
    Key? key,
    required IconData icon,
    required String title,
    String? subtitle,
    required bool value,
    bool enabled = true,
    required FutureOr<void> Function(bool) onChanged,
  }) {
    final fg = enabled ? Colors.white : Colors.white38;
    final subFg = enabled ? Colors.white70 : Colors.white38;
    return ListTile(
      key: key,
      enabled: enabled,
      leading: Icon(icon, color: fg),
      title: Text(title, style: TextStyle(color: fg)),
      subtitle: subtitle == null
          ? null
          : Text(subtitle, style: TextStyle(color: subFg, fontSize: 12)),
      trailing: Switch(
        value: value,
        onChanged: enabled ? (v) async => await onChanged(v) : null,
      ),
      onTap: enabled ? () async => await onChanged(!value) : null,
    );
  }

  Widget _sliderTile({
    Key? key,
    required IconData icon,
    required String title,
    required String valueLabel,
    required double min,
    required double max,
    required int divisions,
    required double value,
    required FutureOr<void> Function(double) onChanged,
    FutureOr<void> Function(double)? onChangeEnd,
  }) {
    return ListTile(
      key: key,
      leading: Icon(icon, color: Colors.white),
      title: Text(title, style: const TextStyle(color: Colors.white)),
      subtitle: Row(
        children: [
          Expanded(
            child: Slider(
              min: min,
              max: max,
              divisions: divisions,
              value: value,
              onChanged: (v) {
                final result = onChanged(v);
                if (result is Future) {
                  unawaited(result.catchError((_) {}));
                }
              },
              onChangeEnd: onChangeEnd == null
                  ? null
                  : (v) {
                      final result = onChangeEnd(v);
                      if (result is Future) {
                        unawaited(result.catchError((_) {}));
                      }
                    },
            ),
          ),
          SizedBox(
            width: 72,
            child: Text(
              valueLabel,
              style: const TextStyle(color: Colors.white70, fontSize: 13),
              textAlign: TextAlign.end,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}

class _ComicReaderWebToonState extends _ComicReaderState
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  static const Duration _reduceMotionStepInterval = Duration(milliseconds: 500);

  final bool enableZoom;

  _ComicReaderWebToonState({required this.enableZoom});

  var _controllerTime = DateTime.now().millisecondsSinceEpoch + 400;
  late final List<ValueNotifier<Size?>> _trueSizeNotifiers;
  late final zoomable.ItemScrollController _itemScrollController;
  late final zoomable.ItemPositionsListener _itemPositionsListener;
  late final zoomable.ScrollOffsetController _scrollOffsetController;
  late final zoomable.ScrollOffsetListener _scrollOffsetListener;
  StreamSubscription<double>? _scrollOffsetSubscription;
  late final ReaderWheel _wheel;
  final ValueNotifier<bool> _autoScrollActiveNotifier = ValueNotifier<bool>(
    false,
  );
  Ticker? _autoScrollTicker;
  Duration? _lastAutoScrollElapsed;
  Duration _reduceMotionStepAccumulator = Duration.zero;
  bool _autoScrollTickApplying = false;
  bool _autoScrollSheetOpen = false;

  int get _webToonHeaderCount =>
      (currentReaderShowChapterTransition &&
          widget.onPreviousChapter != null &&
          widget.pagesResult.pages.isNotEmpty)
      ? 1
      : 0;

  int get _webToonFooterIndex =>
      _webToonHeaderCount + widget.pagesResult.pages.length;

  @override
  int get _positionItemOffset => _webToonHeaderCount;

  @override
  bool get _supportsWebToonAutoScroll => true;

  @override
  ValueListenable<bool>? get _autoScrollActiveListenable =>
      _autoScrollActiveNotifier;

  @override
  bool get _isAutoScrollTickApplying => _autoScrollTickApplying;

  @override
  void initState() {
    WidgetsBinding.instance.addObserver(this);
    _autoScrollTicker = createTicker(_onAutoScrollTick);
    _trueSizeNotifiers = List<ValueNotifier<Size?>>.generate(
      widget.pagesResult.pages.length,
      (_) => ValueNotifier<Size?>(null),
      growable: false,
    );
    _itemScrollController = zoomable.ItemScrollController();
    _itemPositionsListener = zoomable.ItemPositionsListener.create();
    _itemPositionsListener.itemPositions.addListener(_onListCurrentChange);
    _scrollOffsetController = zoomable.ScrollOffsetController();
    _attachPosition(
      _itemPositionsListener,
      _scrollOffsetController,
      _trueSizeNotifiers,
    );
    _scrollOffsetListener = zoomable.ScrollOffsetListener.create();
    _scrollOffsetSubscription = _scrollOffsetListener.changes.listen((_) {});
    _wheel = _newListWheel(
      itemScrollController: _itemScrollController,
      scrollOffsetController: _scrollOffsetController,
      lastIndex:
          _webToonHeaderCount +
          math.max(0, widget.pagesResult.pages.length - 1),
    );
    super.initState();
  }

  @override
  void dispose() {
    _pauseWebToonAutoScroll();
    WidgetsBinding.instance.removeObserver(this);
    _autoScrollTicker?.dispose();
    _autoScrollTicker = null;
    _autoScrollActiveNotifier.dispose();
    _positionSettle?.cancel();
    _saveSettledPosition(force: true);
    _wheel.dispose();
    _itemPositionsListener.itemPositions.removeListener(_onListCurrentChange);
    _scrollOffsetSubscription?.cancel();
    _scrollOffsetSubscription = null;
    for (final notifier in _trueSizeNotifiers) {
      notifier.dispose();
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      _pauseWebToonAutoScroll();
    }
  }

  @override
  void _onUserTouchInteraction() {
    _pauseWebToonAutoScroll();
  }

  bool _isAtChapterEnd() {
    if (!_scrollOffsetController.hasClients) return false;
    final pixels = _scrollOffsetController.pixels;
    final maxExtent = _scrollOffsetController.maxScrollExtent;
    if (pixels != null && pixels >= maxExtent - 0.5) {
      return true;
    }
    final footerIndex = _webToonFooterIndex;
    for (final item in _itemPositionsListener.itemPositions.value) {
      if (item.index == footerIndex && item.itemTrailingEdge <= 1.01) {
        return true;
      }
    }
    return false;
  }

  void _startWebToonAutoScroll() {
    if (!mounted || _autoScrollActiveNotifier.value) return;
    if (_isAtChapterEnd()) return;
    _pressZoomController.cancel(immediate: true);
    _cancelPositionRestore();
    _lastAutoScrollElapsed = null;
    _reduceMotionStepAccumulator = Duration.zero;
    _autoScrollActiveNotifier.value = true;
    _autoScrollTicker?.start();
  }

  @override
  void _pauseWebToonAutoScroll() {
    if (_autoScrollTicker?.isActive == true) {
      _autoScrollTicker?.stop();
    }
    _lastAutoScrollElapsed = null;
    _reduceMotionStepAccumulator = Duration.zero;
    if (_autoScrollActiveNotifier.value) {
      _autoScrollActiveNotifier.value = false;
    }
  }

  void _onAutoScrollTick(Duration elapsed) {
    if (!mounted || !_autoScrollActiveNotifier.value) {
      _pauseWebToonAutoScroll();
      return;
    }
    if ((_settingsOpen && !_autoScrollSheetOpen) ||
        _pressZoomController.isActive ||
        _pressZoomController.isTransforming) {
      _pauseWebToonAutoScroll();
      return;
    }
    final last = _lastAutoScrollElapsed;
    if (last == null) {
      _lastAutoScrollElapsed = elapsed;
      return;
    }
    final frameDelta = elapsed - last;
    _lastAutoScrollElapsed = elapsed;
    if (!_scrollOffsetController.hasClients) return;
    final pixels = _scrollOffsetController.pixels;
    final minExtent = _scrollOffsetController.minScrollExtent;
    final maxExtent = _scrollOffsetController.maxScrollExtent;
    if (pixels == null || minExtent == null) return;
    if (_isAtChapterEnd()) {
      _pauseWebToonAutoScroll();
      return;
    }
    if (_noAnimation()) {
      final clampedMicros = frameDelta.inMicroseconds.clamp(0, 100000);
      _reduceMotionStepAccumulator += Duration(microseconds: clampedMicros);
      if (_reduceMotionStepAccumulator < _reduceMotionStepInterval) {
        return;
      }
      final stepDelta = computeWebToonAutoScrollDelta(
        elapsed: _reduceMotionStepAccumulator,
        speedDpPerSecond: webtoonAutoScrollSpeedNotifier.value,
        maxFrameDelta: const Duration(seconds: 1),
      );
      _reduceMotionStepAccumulator = Duration.zero;
      if (stepDelta <= 0) return;
      final target = (pixels + stepDelta)
          .clamp(minExtent, maxExtent)
          .toDouble();
      _autoScrollTickApplying = true;
      try {
        _scrollOffsetController.jumpTo(target);
      } finally {
        _autoScrollTickApplying = false;
      }
      if (target >= maxExtent - 0.5 || _isAtChapterEnd()) {
        _pauseWebToonAutoScroll();
      }
      return;
    }
    final delta = computeWebToonAutoScrollDelta(
      elapsed: frameDelta,
      speedDpPerSecond: webtoonAutoScrollSpeedNotifier.value,
    );
    if (delta <= 0) return;
    final target = (pixels + delta).clamp(minExtent, maxExtent).toDouble();
    _autoScrollTickApplying = true;
    try {
      _scrollOffsetController.jumpTo(target);
    } finally {
      _autoScrollTickApplying = false;
    }
    if (target >= maxExtent - 0.5 || _isAtChapterEnd()) {
      _pauseWebToonAutoScroll();
    }
  }

  @override
  Future<void> _onOpenAutoScrollSheet() async {
    if (_settingsOpen || !mounted) return;
    _pressZoomController.cancel(immediate: true);
    _settingsOpen = true;
    _autoScrollSheetOpen = true;
    try {
      await showModalBottomSheet<void>(
        context: context,
        backgroundColor: Colors.transparent,
        builder: (BuildContext sheetContext) {
          final sheetTheme = buildReaderDarkSheetTheme(Theme.of(sheetContext));
          return Theme(
            data: sheetTheme,
            child: StatefulBuilder(
              builder: (BuildContext context, StateSetter setSheetState) {
                return ValueListenableBuilder<bool>(
                  valueListenable: _autoScrollActiveNotifier,
                  builder: (BuildContext context, bool active, Widget? _) {
                    final speed = currentWebToonAutoScrollSpeed;
                    return Container(
                      key: const ValueKey<String>(
                        'reader_quick_autoscroll_sheet',
                      ),
                      decoration: const BoxDecoration(
                        color: Color(0xFF1E1E22),
                        borderRadius: BorderRadius.vertical(
                          top: Radius.circular(24),
                        ),
                      ),
                      padding: const EdgeInsets.fromLTRB(20, 10, 20, 18),
                      child: SafeArea(
                        top: false,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Center(
                              child: Container(
                                width: 36,
                                height: 4,
                                margin: const EdgeInsets.only(bottom: 12),
                                decoration: BoxDecoration(
                                  color: Colors.white38,
                                  borderRadius: BorderRadius.circular(999),
                                ),
                              ),
                            ),
                            Row(
                              children: [
                                Icon(
                                  active
                                      ? Icons.pause_circle_filled
                                      : Icons.play_circle_outline,
                                  color: active
                                      ? sheetTheme.colorScheme.primary
                                      : Colors.white,
                                  size: 22,
                                ),
                                const SizedBox(width: 8),
                                const Text(
                                  '自动滚动',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 16,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const Spacer(),
                                Text(
                                  formatWebToonAutoScrollSpeed(speed),
                                  key: const ValueKey<String>(
                                    'reader_quick_autoscroll_speed_label',
                                  ),
                                  style: const TextStyle(
                                    color: Colors.white70,
                                    fontSize: 12,
                                    fontFeatures: <FontFeature>[
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Switch.adaptive(
                                  key: const ValueKey<String>(
                                    'reader_quick_autoscroll_switch',
                                  ),
                                  value: active,
                                  onChanged: (enabled) {
                                    if (enabled) {
                                      _startWebToonAutoScroll();
                                    } else {
                                      _pauseWebToonAutoScroll();
                                    }
                                    setSheetState(() {});
                                  },
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            Row(
                              children: [
                                const Text(
                                  '慢',
                                  style: TextStyle(
                                    color: Colors.white70,
                                    fontSize: 12,
                                  ),
                                ),
                                Expanded(
                                  child: Slider(
                                    key: const ValueKey<String>(
                                      'reader_quick_autoscroll_slider',
                                    ),
                                    min: webtoonAutoScrollSpeedMin,
                                    max: webtoonAutoScrollSpeedMax,
                                    divisions: 44,
                                    value: speed
                                        .clamp(
                                          webtoonAutoScrollSpeedMin,
                                          webtoonAutoScrollSpeedMax,
                                        )
                                        .toDouble(),
                                    onChanged: (value) {
                                      previewWebToonAutoScrollSpeed(value);
                                      setSheetState(() {});
                                    },
                                    onChangeEnd: (value) async {
                                      await commitWebToonAutoScrollSpeed(value);
                                      if (context.mounted) {
                                        setSheetState(() {});
                                      }
                                    },
                                  ),
                                ),
                                const Text(
                                  '快',
                                  style: TextStyle(
                                    color: Colors.white70,
                                    fontSize: 12,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            const Text(
                              '轻触画面或切到后台时立即暂停',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: Colors.white60,
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                );
              },
            ),
          );
        },
      );
    } finally {
      _autoScrollSheetOpen = false;
      _settingsOpen = false;
    }
  }

  void _onListCurrentChange() {
    if (!mounted) return;
    final positions = _itemPositionsListener.itemPositions.value;
    final to = _leadingPageIndex(positions);
    if (to != null) {
      super._onCurrentChange(to);
    }
  }

  double _screenStepSize() {
    if (widget.readerDirection == ReaderDirection.topToBottom) {
      return MediaQuery.sizeOf(context).height * readerScrollByScreenPercentage;
    }
    return MediaQuery.sizeOf(context).width * readerScrollByScreenPercentage;
  }

  @override
  void _needJumpTo(int index, bool animation) {
    _pauseWebToonAutoScroll();
    _cancelPositionRestore();
    if (!_itemScrollController.isAttached || widget.pagesResult.pages.isEmpty) {
      return;
    }
    final target =
        index.clamp(0, widget.pagesResult.pages.length - 1) +
        _webToonHeaderCount;
    if (_noAnimation() || animation == false) {
      _itemScrollController.jumpTo(index: target);
    } else {
      if (DateTime.now().millisecondsSinceEpoch < _controllerTime) {
        return;
      }
      _controllerTime = DateTime.now().millisecondsSinceEpoch + 400;
      _itemScrollController.scrollTo(
        index: target,
        duration: const Duration(milliseconds: 400),
      );
    }
  }

  @override
  void _needScrollForward() {
    _pauseWebToonAutoScroll();
    _cancelPositionRestore();
    if (!_scrollOffsetController.hasClients) return;
    _scrollOffsetController.animateScroll(
      offset: _screenStepSize(),
      duration: _noAnimation()
          ? Duration.zero
          : const Duration(milliseconds: 200),
      curve: Curves.easeOut,
    );
  }

  @override
  void _needScrollBackward() {
    _pauseWebToonAutoScroll();
    _cancelPositionRestore();
    if (!_scrollOffsetController.hasClients) return;
    _scrollOffsetController.animateScroll(
      offset: -_screenStepSize(),
      duration: _noAnimation()
          ? Duration.zero
          : const Duration(milliseconds: 200),
      curve: Curves.easeOut,
    );
  }

  @override
  Widget _buildViewer() {
    return Container(
      decoration: BoxDecoration(color: _readerBackgroundColor),
      child: _wrapPressZoom(_buildList()),
    );
  }

  Widget _buildList() {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final vertical = widget.readerDirection == ReaderDirection.topToBottom;
        final viewport = Size(constraints.maxWidth, constraints.maxHeight);
        _positionLayout(viewport);
        final frame = readerSideFrame(
          verticalReader: vertical,
          viewport: viewport,
        );
        final mediaPadding = MediaQuery.paddingOf(context);
        final topInset = math.max(
          super._appBarHeight(),
          _systemBarsHidden ? 0.0 : mediaPadding.top,
        );
        final horizontalBottomInset = super._fullScreen
            ? math.max(
                super._appBarHeight(),
                _systemBarsHidden ? 0.0 : mediaPadding.bottom,
              )
            : super._bottomBarHeight();
        final horizontalMaxHeight =
            constraints.maxHeight - topInset - horizontalBottomInset;
        final reverse = widget.readerDirection == ReaderDirection.rightToLeft;
        final pageGap = webtoonPageGapExtent;
        return _positionNotifications(
          zoomable.ZoomablePositionedList.builder(
            enableZoom: enableZoom,
            onPointerScroll: _wheel.onScroll,
            gestureSpeed: currentGestureSpeed,
            dragRegionLock: dragRegionLock,
            minScale: enableZoom ? readerZoomMinScale : 1.0,
            maxScale: enableZoom ? readerZoomMaxScale : 5.0,
            doubleTapScale: enableZoom ? readerZoomDoubleTapScale : 2.0,
            doubleTapAnimationDuration: enableZoom && _noAnimation()
                ? Duration.zero
                : const Duration(milliseconds: 200),
            enableDoubleTapZoom: enableZoom
                ? currentReaderControllerType !=
                          ReaderControllerType.touchDouble &&
                      currentReaderControllerType !=
                          ReaderControllerType.touchDoubleOnceNext
                : true,
            scrollOffsetController: _scrollOffsetController,
            scrollOffsetListener: _scrollOffsetListener,
            initialScrollIndex: _webToonHeaderCount + _clampedStartIndex,
            scrollDirection: vertical ? Axis.vertical : Axis.horizontal,
            reverse: reverse,
            padding: EdgeInsets.only(
              // 不管全屏与否, 滚动方向如何, 顶部永远保持间距
              top: topInset,
              bottom: vertical
                  ? 130 // 纵向滚动 底部永远都是130的空白
                  : horizontalBottomInset,
              // 非全屏时, 顶部去掉顶部BAR的高度, 底部去掉底部BAR的高度, 形成看似填充的效果
            ),
            itemScrollController: _itemScrollController,
            itemPositionsListener: _itemPositionsListener,
            itemCount:
                _webToonHeaderCount + widget.pagesResult.pages.length + 1,
            itemBuilder: (BuildContext context, int listIndex) {
              if (_webToonHeaderCount == 1 && listIndex == 0) {
                return ReaderPreviousChapterHeader(
                  previousChapterTitle: _previousChapterTitle,
                  onPreviousChapter: super._onPreviousChapter,
                  pressZoomController: _pressZoomController,
                );
              }
              if (listIndex == _webToonFooterIndex) {
                return _buildNextEp();
              }
              final index = listIndex - _webToonHeaderCount;
              final sizeNotifier = _trueSizeNotifiers[index];
              final pageUrl = widget.pagesResult.pages[index].url;
              Widget pageItem = frame.place(
                ValueListenableBuilder<Size?>(
                  valueListenable: sizeNotifier,
                  builder: (BuildContext context, Size? trueSize, Widget? _) {
                    final renderSize = _computeWebToonRenderSize(
                      trueSize: trueSize,
                      constraints: constraints,
                      vertical: vertical,
                      frame: frame,
                      horizontalMaxHeight: horizontalMaxHeight,
                    );
                    return ComicImage(
                      url: pageUrl,
                      useReaderColorFilter: true,
                      trimReaderMargins:
                          _readerTrimEnabled &&
                          !shouldUseAiPageImageProvider(
                            AiReaderScope.of(context),
                            pageUrl,
                          ),
                      width: renderSize.width,
                      height: renderSize.height,
                      onTrueSize: (Size size) {
                        if (!mounted || sizeNotifier.value == size) return;
                        sizeNotifier.value = size;
                        _schedulePositionRestore();
                      },
                      upscale: true,
                      enableLongPressMenu: false,
                      allowErrorRetry: true,
                      readerPageNumber: index + 1,
                    );
                  },
                ),
              );
              if (pageGap > 0 && index < widget.pagesResult.pages.length - 1) {
                pageItem = Padding(
                  key: ValueKey<String>('webtoon_page_gap_$index'),
                  padding: vertical
                      ? EdgeInsets.only(bottom: pageGap)
                      : (reverse
                            ? EdgeInsets.only(left: pageGap)
                            : EdgeInsets.only(right: pageGap)),
                  child: pageItem,
                );
              }
              return pageItem;
            },
          ),
        );
      },
    );
  }

  Widget _buildNextEp() {
    if (currentReaderShowChapterTransition && widget.onNextChapter != null) {
      return ReaderChapterTransitionCard(
        currentChapterTitle: _currentChapterTitle,
        nextChapterTitle: _nextChapterTitle,
        hasNextChapter: true,
        nextChapterDownloaded: _nextChapterDownloaded,
        onNextChapter: super._onNextOrClose,
        onFinishReading: super._onNextOrClose,
        onReturn: super._onCloseAction,
        pressZoomController: _pressZoomController,
      );
    }
    final palette =
        ReaderCanvasScope.maybeOf(context) ??
        ReaderCanvasPalette.fromBackground(_readerBackgroundColor);
    final isVertical = widget.readerDirection == ReaderDirection.topToBottom;
    return ReaderPressZoomExclude(
      controller: _pressZoomController,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: const ValueKey<String>('reader_webtoon_next_ep_button'),
          onTap: super._onNextOrClose,
          child: Container(
            width: isVertical ? double.infinity : null,
            alignment: Alignment.center,
            constraints: BoxConstraints(
              minWidth: isVertical ? 0 : 160,
              minHeight: 140,
            ),
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 56),
            child: Text(
              super._nextEpText,
              style: TextStyle(
                color: palette.foreground,
                fontSize: 15,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

abstract class _BaseComicReaderGalleryState extends _ComicReaderState
    with WidgetsBindingObserver {
  late PageController _pageController;
  late PhotoViewGallery _gallery;
  late final ReaderWheel _wheel;
  PhotoViewScaleState _wheelScale = PhotoViewScaleState.initial;
  int? _galleryStamp;
  Size _lastGalleryViewport = Size.zero;
  final Map<int, PhotoViewController> _photoControllers =
      <int, PhotoViewController>{};
  Ticker? _panTicker;
  bool _onTransitionSlot = false;
  bool _transitionAdvanceTriggered = false;
  double _transitionOverscrollAccum = 0.0;
  final ValueNotifier<bool> _autoTurnActiveNotifier = ValueNotifier<bool>(
    false,
  );
  Timer? _autoTurnTimer;
  bool _autoTurnSheetOpen = false;

  @override
  bool get _supportsWebToonAutoScroll => true;

  @override
  ValueListenable<bool>? get _autoScrollActiveListenable =>
      _autoTurnActiveNotifier;

  @override
  String get _autoScrollLabel => '自动翻页';

  @override
  String get _autoScrollPauseLabel => '暂停自动翻页';

  bool get _supportsLandscapeZoom => false;

  bool get _wheelPageEnabled =>
      _wheelScale == PhotoViewScaleState.initial ||
      _wheelScale == PhotoViewScaleState.zoomedOut;

  bool get _disableGalleryGestures =>
      currentReaderControllerType == ReaderControllerType.touchDouble ||
      currentReaderControllerType == ReaderControllerType.touchDoubleOnceNext;

  int get _contentItemCount;
  bool get _hasTransitionSlot =>
      currentReaderShowChapterTransition && _contentItemCount > 0;
  int get _galleryItemCount => _contentItemCount + (_hasTransitionSlot ? 1 : 0);
  bool _isTransitionSlotIndex(int galleryIndex) =>
      _hasTransitionSlot && galleryIndex == _contentItemCount;
  int get _initialGalleryIndex;
  int _pageToGalleryIndex(int pageIndex);
  int _galleryIndexToCanonicalPage(int galleryIndex);
  Size? _naturalSizeForGalleryIndex(int galleryIndex) => null;
  Object? get _extraGalleryStamp => null;
  Key get _canvasBackgroundKey;
  int? _loadingPlaceholderPageNumber();
  FilterQuality? get _galleryFilterQuality => null;
  Widget _buildGalleryItemContent(BuildContext context, int index);

  @override
  void _onReaderChapterTransitionChanged() {
    if (!currentReaderShowChapterTransition && _onTransitionSlot) {
      _onTransitionSlot = false;
      final fallback = math.max(0, _contentItemCount - 1);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _pageController.hasClients) {
          _pageController.jumpToPage(fallback);
        }
      });
    }
    super._onReaderChapterTransitionChanged();
  }

  @override
  void initState() {
    WidgetsBinding.instance.addObserver(this);
    pagedAutoTurnIntervalNotifier.addListener(_onPagedAutoTurnIntervalChanged);
    _pageController = PageController(initialPage: _initialGalleryIndex);
    _wheel = _newPageWheel(_wheelTurn);
    super.initState();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      _pauseWebToonAutoScroll();
    }
  }

  void _onPagedAutoTurnIntervalChanged() {
    if (_autoTurnActiveNotifier.value) {
      _scheduleNextAutoTurn();
    }
  }

  int _currentGalleryIndex() {
    if (_pageController.hasClients) {
      return _pageController.page?.round() ??
          (_onTransitionSlot
              ? _contentItemCount
              : _pageToGalleryIndex(_currentNotifier.value));
    }
    return _onTransitionSlot
        ? _contentItemCount
        : _pageToGalleryIndex(_currentNotifier.value);
  }

  bool _hasRemainingForwardPan(int galleryIndex) {
    if (!currentReaderNavigatePan || _isTransitionSlotIndex(galleryIndex)) {
      return false;
    }
    final controller = _photoControllers[galleryIndex];
    if (controller == null) return false;
    return computeReaderNextPanOffset(
          scale: controller.scale,
          currentPosition: controller.position,
          viewport: _lastGalleryViewport,
          imageSize: _naturalSizeForGalleryIndex(galleryIndex),
          direction: widget.readerDirection,
          delta: 1,
        ) !=
        null;
  }

  bool _isAtPagedAutoTurnEnd() {
    if (_contentItemCount <= 0) return true;
    final current = _currentGalleryIndex();
    if (_onTransitionSlot || _isTransitionSlotIndex(current)) {
      return true;
    }
    if (current >= _contentItemCount - 1 && !_hasRemainingForwardPan(current)) {
      return true;
    }
    return false;
  }

  void _scheduleNextAutoTurn() {
    _autoTurnTimer?.cancel();
    if (!mounted || !_autoTurnActiveNotifier.value) {
      _autoTurnTimer = null;
      return;
    }
    final seconds = clampPagedAutoTurnInterval(currentPagedAutoTurnInterval);
    _autoTurnTimer = Timer(Duration(seconds: seconds), _onPagedAutoTurnTick);
  }

  void _startPagedAutoTurn() {
    if (!mounted || _autoTurnActiveNotifier.value) return;
    if (_isAtPagedAutoTurnEnd()) return;
    _pressZoomController.cancel(immediate: true);
    _suppressNextTapToolbarOpen = false;
    _autoTurnActiveNotifier.value = true;
    _scheduleNextAutoTurn();
  }

  @override
  void _pauseWebToonAutoScroll() {
    _autoTurnTimer?.cancel();
    _autoTurnTimer = null;
    if (_autoTurnActiveNotifier.value) {
      _autoTurnActiveNotifier.value = false;
    }
  }

  @override
  void _onUserTouchInteraction() {
    if (_autoTurnActiveNotifier.value) {
      if (_fullScreen) {
        _suppressNextTapToolbarOpen = true;
      }
      _pauseWebToonAutoScroll();
    }
  }

  @override
  Future<void> _onFullScreenChange(bool fullScreen) async {
    if (!fullScreen) {
      _pauseWebToonAutoScroll();
    }
    await super._onFullScreenChange(fullScreen);
  }

  void _onPagedAutoTurnTick() {
    _autoTurnTimer = null;
    if (!mounted || !_autoTurnActiveNotifier.value) {
      _pauseWebToonAutoScroll();
      return;
    }
    if (!_fullScreen ||
        (_settingsOpen && !_autoTurnSheetOpen) ||
        _pressZoomController.isActive ||
        _pressZoomController.isTransforming) {
      _pauseWebToonAutoScroll();
      return;
    }
    if (_isAtPagedAutoTurnEnd()) {
      _pauseWebToonAutoScroll();
      return;
    }
    final current = _currentGalleryIndex();
    final canPanCurrent = _hasRemainingForwardPan(current);
    if (!canPanCurrent && current >= _contentItemCount - 1) {
      _pauseWebToonAutoScroll();
      return;
    }
    final stepped = _stepGalleryPage(1);
    if (!stepped) {
      _pauseWebToonAutoScroll();
      return;
    }
    if (!canPanCurrent && current + 1 >= _contentItemCount - 1) {
      // Reached the last content page; check if there is remaining pan on it.
      if (!_hasRemainingForwardPan(current + 1)) {
        _pauseWebToonAutoScroll();
        return;
      }
    }
    _scheduleNextAutoTurn();
  }

  @override
  Future<void> _onOpenAutoScrollSheet() async {
    if (_settingsOpen || !mounted) return;
    _pressZoomController.cancel(immediate: true);
    _settingsOpen = true;
    _autoTurnSheetOpen = true;
    try {
      await showReaderDarkBottomSheet<void>(
        context: context,
        builder: (BuildContext sheetContext) {
          final sheetTheme = buildReaderDarkSheetTheme(Theme.of(sheetContext));
          return ReaderDarkSheetChrome(
            child: StatefulBuilder(
              builder: (BuildContext context, StateSetter setSheetState) {
                return ValueListenableBuilder<bool>(
                  valueListenable: _autoTurnActiveNotifier,
                  builder: (BuildContext context, bool active, Widget? _) {
                    final interval = clampPagedAutoTurnInterval(
                      currentPagedAutoTurnInterval,
                    );
                    return Padding(
                      key: const ValueKey<String>(
                        'reader_quick_autoscroll_sheet',
                      ),
                      padding: const EdgeInsets.fromLTRB(20, 4, 20, 18),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              Icon(
                                active
                                    ? Icons.pause_circle_filled
                                    : Icons.play_circle_outline,
                                color: active
                                    ? sheetTheme.colorScheme.primary
                                    : Colors.white,
                                size: 22,
                              ),
                              const SizedBox(width: 8),
                              const Text(
                                '自动翻页',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 16,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const Spacer(),
                              Text(
                                formatPagedAutoTurnInterval(interval),
                                key: const ValueKey<String>(
                                  'reader_quick_autoturn_interval_label',
                                ),
                                style: const TextStyle(
                                  color: Colors.white70,
                                  fontSize: 12,
                                  fontFeatures: <FontFeature>[
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              Switch.adaptive(
                                key: const ValueKey<String>(
                                  'reader_quick_autoscroll_switch',
                                ),
                                value: active,
                                onChanged: (enabled) {
                                  if (enabled) {
                                    if (!_isAtPagedAutoTurnEnd()) {
                                      unawaited(_onFullScreenChange(true));
                                      _startPagedAutoTurn();
                                      if (sheetContext.mounted) {
                                        Navigator.of(sheetContext).pop();
                                      }
                                      return;
                                    }
                                  } else {
                                    _pauseWebToonAutoScroll();
                                  }
                                  setSheetState(() {});
                                },
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Row(
                            children: [
                              const Text(
                                '$pagedAutoTurnIntervalMin 秒',
                                style: TextStyle(
                                  color: Colors.white70,
                                  fontSize: 12,
                                  fontFeatures: <FontFeature>[
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                              Expanded(
                                child: Slider(
                                  key: const ValueKey<String>(
                                    'reader_quick_autoscroll_slider',
                                  ),
                                  min: pagedAutoTurnIntervalMin.toDouble(),
                                  max: pagedAutoTurnIntervalMax.toDouble(),
                                  divisions:
                                      pagedAutoTurnIntervalMax -
                                      pagedAutoTurnIntervalMin,
                                  value: interval.toDouble(),
                                  onChanged: (value) {
                                    previewPagedAutoTurnInterval(value.round());
                                    setSheetState(() {});
                                  },
                                  onChangeEnd: (value) async {
                                    await commitPagedAutoTurnInterval(
                                      value.round(),
                                    );
                                    if (context.mounted) {
                                      setSheetState(() {});
                                    }
                                  },
                                ),
                              ),
                              const Text(
                                '$pagedAutoTurnIntervalMax 秒',
                                style: TextStyle(
                                  color: Colors.white70,
                                  fontSize: 12,
                                  fontFeatures: <FontFeature>[
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            key: const ValueKey<String>(
                              'reader_quick_autoturn_presets',
                            ),
                            alignment: WrapAlignment.spaceBetween,
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              for (final seconds
                                  in pagedAutoTurnIntervalPresets)
                                ChoiceChip(
                                  key: ValueKey<String>(
                                    'reader_quick_autoturn_preset_$seconds',
                                  ),
                                  label: Text('$seconds秒'),
                                  selected: interval == seconds,
                                  onSelected: (selected) async {
                                    if (!selected) return;
                                    await commitPagedAutoTurnInterval(seconds);
                                    if (context.mounted) {
                                      setSheetState(() {});
                                    }
                                  },
                                ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          const Text(
                            '轻触画面、按键、打开工具栏或切到后台时立即暂停',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: Colors.white60,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                );
              },
            ),
          );
        },
      );
    } finally {
      _autoTurnSheetOpen = false;
      _settingsOpen = false;
    }
  }

  void _disposePhotoControllers({bool defer = false}) {
    if (_photoControllers.isEmpty) return;
    final stale = _photoControllers.values.toList(growable: false);
    _photoControllers.clear();
    if (!defer) {
      for (final ctrl in stale) {
        ctrl.dispose();
      }
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final ctrl in stale) {
        ctrl.dispose();
      }
    });
  }

  PhotoViewController _controllerForGalleryIndex(int index) {
    return _photoControllers.putIfAbsent(index, () {
      final controller = PhotoViewController();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _photoControllers[index] == controller) {
          _applyScaleTransformForGalleryIndex(index);
        }
      });
      return controller;
    });
  }

  void _applyScaleTransformForGalleryIndex(int galleryIndex) {
    final controller = _photoControllers[galleryIndex];
    if (controller == null) return;
    final viewport = _lastGalleryViewport;
    if (viewport.width <= 0 || viewport.height <= 0) return;
    final maxZoom = math.max(4.0, readerZoomMaxScale);
    final imageSize = _naturalSizeForGalleryIndex(galleryIndex);
    final dpr = mounted
        ? (MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0)
        : 1.0;
    final transform = computeReaderInitialTransform(
      scaleType: currentReaderScaleType,
      zoomStart: currentReaderZoomStart,
      direction: widget.readerDirection,
      viewport: viewport,
      imageSize: imageSize,
      maxScaleMultiplier: maxZoom,
      devicePixelRatio: dpr,
      landscapeZoom: _supportsLandscapeZoom && currentReaderLandscapeZoom,
    );
    controller.updateMultiple(
      scale: transform.scaleMultiplier,
      position: transform.position,
    );
  }

  Widget _syncedGallery() {
    final effectiveLandscapeZoom =
        _supportsLandscapeZoom && currentReaderLandscapeZoom;
    final effectiveZoomStart =
        readerScaleTypeUsesZoomStart(
          currentReaderScaleType,
          landscapeZoom: effectiveLandscapeZoom,
        )
        ? currentReaderZoomStart
        : null;
    final stamp = Object.hash(
      readerSideInsetListenable.value,
      currentReaderControllerType,
      readerZoomMaxScale,
      currentReaderScaleType,
      effectiveLandscapeZoom,
      effectiveZoomStart,
      _readerPagedTrimEnabled,
      _galleryItemCount,
      currentReaderShowChapterTransition,
      _nextChapterDownloaded,
      _extraGalleryStamp,
    );
    if (_galleryStamp != stamp) {
      _galleryStamp = stamp;
      _disposePhotoControllers(defer: true);
      _gallery = _createGallery();
    }
    return _gallery;
  }

  Widget _buildGalleryTransitionPage() {
    return ReaderChapterTransitionCard(
      currentChapterTitle: _currentChapterTitle,
      nextChapterTitle: _nextChapterTitle,
      hasNextChapter: widget.onNextChapter != null,
      nextChapterDownloaded: _nextChapterDownloaded,
      onNextChapter: super._onNextOrClose,
      onFinishReading: super._onNextOrClose,
      onReturn: super._onCloseAction,
      continueHint: widget.onNextChapter != null ? '继续滑动或按音量键进入下一章' : null,
      pressZoomController: _pressZoomController,
      fullViewport: true,
    );
  }

  bool _onGalleryScrollNotification(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    if (notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      _pauseWebToonAutoScroll();
    }
    if (!_onTransitionSlot ||
        widget.onNextChapter == null ||
        _transitionAdvanceTriggered) {
      _transitionOverscrollAccum = 0.0;
      return false;
    }
    if (notification is ScrollStartNotification) {
      _transitionOverscrollAccum = 0.0;
    } else if (notification is OverscrollNotification &&
        notification.overscroll > 0 &&
        notification.dragDetails != null) {
      _transitionOverscrollAccum += notification.overscroll;
      if (_transitionOverscrollAccum >= 48.0) {
        _transitionAdvanceTriggered = true;
        _transitionOverscrollAccum = 0.0;
        super._onNextOrClose();
      }
    } else if (notification is ScrollEndNotification) {
      _transitionOverscrollAccum = 0.0;
    }
    return false;
  }

  PhotoViewGallery _createGallery() {
    final maxZoom = math.max(4.0, readerZoomMaxScale);
    return PhotoViewGallery.builder(
      scrollDirection: widget.readerDirection == ReaderDirection.topToBottom
          ? Axis.vertical
          : Axis.horizontal,
      reverse: widget.readerDirection == ReaderDirection.rightToLeft,
      backgroundDecoration: const BoxDecoration(color: Colors.transparent),
      loadingBuilder: (context, event) => LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          return buildReaderPageLoading(
            width: constraints.maxWidth,
            height: constraints.maxHeight,
            pageNumber: _loadingPlaceholderPageNumber(),
          );
        },
      ),
      pageController: _pageController,
      onPageChanged: _onGalleryPageChange,
      scaleStateChangedCallback: (state) => _wheelScale = state,
      itemCount: _galleryItemCount,
      allowImplicitScrolling: true,
      builder: (BuildContext context, int index) {
        if (_isTransitionSlotIndex(index)) {
          return PhotoViewGalleryPageOptions.customChild(
            initialScale: PhotoViewComputedScale.contained,
            minScale: PhotoViewComputedScale.contained,
            maxScale: PhotoViewComputedScale.contained,
            disableGestures: true,
            child: readerMouseWheel(
              enabled: () => true,
              onScroll: _wheel.onScroll,
              child: _buildGalleryTransitionPage(),
            ),
          );
        }
        final controller = _controllerForGalleryIndex(index);
        return PhotoViewGalleryPageOptions.customChild(
          controller: controller,
          initialScale: PhotoViewComputedScale.contained,
          minScale: PhotoViewComputedScale.contained,
          maxScale: PhotoViewComputedScale.contained * maxZoom,
          disableGestures: _disableGalleryGestures,
          filterQuality: _galleryFilterQuality,
          child: readerMouseWheel(
            enabled: () => _wheelPageEnabled,
            onScroll: _wheel.onScroll,
            child: _buildGalleryItemContent(context, index),
          ),
        );
      },
    );
  }

  void _cancelPanAnimation() {
    _panTicker?.stop();
    _panTicker?.dispose();
    _panTicker = null;
  }

  void _panControllerTo(
    PhotoViewController controller,
    Offset target, {
    required bool animate,
  }) {
    _cancelPanAnimation();
    if (!animate) {
      controller.position = target;
      return;
    }
    final start = controller.position;
    const duration = Duration(milliseconds: 220);
    late final Ticker ticker;
    ticker = Ticker((Duration elapsed) {
      if (!mounted) {
        _cancelPanAnimation();
        return;
      }
      final t = (elapsed.inMicroseconds / duration.inMicroseconds).clamp(
        0.0,
        1.0,
      );
      final curved = Curves.easeOutCubic.transform(t);
      controller.position = Offset.lerp(start, target, curved) ?? target;
      if (t >= 1.0) {
        _cancelPanAnimation();
      }
    });
    _panTicker = ticker;
    ticker.start();
  }

  @override
  bool _stepGalleryPage(int delta) {
    if (!_pageController.hasClients) return false;
    final last = _galleryItemCount - 1;
    if (last < 0) return false;
    final current =
        _pageController.page?.round() ??
        (_onTransitionSlot
            ? _contentItemCount
            : _pageToGalleryIndex(_currentNotifier.value));
    if (delta > 0 && _isTransitionSlotIndex(current)) {
      if (widget.onNextChapter != null) {
        super._onNextOrClose();
      }
      return true;
    }
    if (currentReaderNavigatePan && !_isTransitionSlotIndex(current)) {
      final controller = _photoControllers[current];
      final nextOffset = computeReaderNextPanOffset(
        scale: controller?.scale,
        currentPosition: controller?.position ?? Offset.zero,
        viewport: _lastGalleryViewport,
        imageSize: _naturalSizeForGalleryIndex(current),
        direction: widget.readerDirection,
        delta: delta,
      );
      if (controller != null && nextOffset != null) {
        _panControllerTo(controller, nextOffset, animate: !_noAnimation());
        return true;
      }
    }
    final target = (current + delta).clamp(0, last);
    if (target != current) {
      _goToGalleryIndex(target, animate: !_noAnimation());
    }
    return true;
  }

  Future<void> _goToGalleryIndex(int target, {required bool animate}) {
    _cancelPanAnimation();
    if (animate) {
      return _pageController.animateToPage(
        target,
        duration: const Duration(milliseconds: 400),
        curve: Curves.ease,
      );
    }
    _pageController.jumpToPage(target);
    return Future.value();
  }

  Future<void> _wheelTurn(int direction) {
    _pauseWebToonAutoScroll();
    if (!_pageController.hasClients) return Future.value();
    final last = _galleryItemCount - 1;
    if (last < 0) return Future.value();
    final current =
        _pageController.page?.round() ??
        _pageToGalleryIndex(_currentNotifier.value);
    final index = (current + direction).clamp(0, last);
    if (index == current) return Future.value();
    return _goToGalleryIndex(index, animate: !_wheelNoAnimation());
  }

  @override
  void dispose() {
    _pauseWebToonAutoScroll();
    WidgetsBinding.instance.removeObserver(this);
    pagedAutoTurnIntervalNotifier.removeListener(
      _onPagedAutoTurnIntervalChanged,
    );
    _autoTurnActiveNotifier.dispose();
    _cancelPanAnimation();
    _disposePhotoControllers();
    _wheel.dispose();
    _pageController.dispose();
    super.dispose();
  }

  @override
  Widget _buildViewer() {
    final mediaPadding = MediaQuery.paddingOf(context);
    final topHeight = _fullScreen
        ? (_systemBarsHidden ? 0.0 : mediaPadding.top)
        : super._appBarHeight();
    final bottomHeight = _fullScreen
        ? (_systemBarsHidden ? 0.0 : mediaPadding.bottom)
        : super._bottomBarHeight();
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _onUserTouchInteraction(),
      onPointerSignal: (_) => _onUserTouchInteraction(),
      child: Column(
        children: [
          Container(height: topHeight),
          Expanded(
            child: LayoutBuilder(
              builder: (BuildContext context, BoxConstraints constraints) {
                final nextViewport = Size(
                  constraints.maxWidth,
                  constraints.maxHeight,
                );
                if (_lastGalleryViewport != nextViewport &&
                    nextViewport.width > 0 &&
                    nextViewport.height > 0) {
                  _lastGalleryViewport = nextViewport;
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (!mounted) return;
                    final activeIndex = _pageController.hasClients
                        ? (_pageController.page?.round() ??
                              _pageToGalleryIndex(_currentNotifier.value))
                        : _pageToGalleryIndex(_currentNotifier.value);
                    _applyScaleTransformForGalleryIndex(activeIndex);
                  });
                }
                return Stack(
                  children: [
                    _wrapPressZoom(
                      ColoredBox(
                        key: _canvasBackgroundKey,
                        color: _readerBackgroundColor,
                        child: NotificationListener<ScrollNotification>(
                          onNotification: _onGalleryScrollNotification,
                          child: _syncedGallery(),
                        ),
                      ),
                      reservesBottomBar: true,
                    ),
                    _buildNextEpController(),
                  ],
                );
              },
            ),
          ),
          Container(height: bottomHeight),
        ],
      ),
    );
  }

  @override
  void _needJumpTo(int pageIndex, bool animation) {
    if (!_pageController.hasClients || _galleryItemCount <= 0) {
      return;
    }
    if (_autoTurnActiveNotifier.value) {
      _scheduleNextAutoTurn();
    }
    final target = _pageToGalleryIndex(pageIndex);
    _goToGalleryIndex(target, animate: !_noAnimation() && animation);
  }

  void _onGalleryPageChange(int galleryIndex) {
    _wheelScale = PhotoViewScaleState.initial;
    if (_isTransitionSlotIndex(galleryIndex)) {
      _onTransitionSlot = true;
      _transitionOverscrollAccum = 0.0;
      return;
    }
    _onTransitionSlot = false;
    _transitionOverscrollAccum = 0.0;
    _transitionAdvanceTriggered = false;
    _applyScaleTransformForGalleryIndex(galleryIndex);
    super._onCurrentChange(_galleryIndexToCanonicalPage(galleryIndex));
  }

  Widget _buildNextEpController() {
    if (_hasTransitionSlot) {
      return const SizedBox.shrink();
    }
    return ValueListenableBuilder<int>(
      valueListenable: _currentNotifier,
      builder: (BuildContext context, int current, Widget? child) {
        final itemCount = _contentItemCount;
        if (itemCount <= 0) return Container();
        if (_pageToGalleryIndex(current) < itemCount - 1) return Container();
        return child!;
      },
      child: super._buildNextEpPill(),
    );
  }
}

class _ComicReaderGalleryState extends _BaseComicReaderGalleryState {
  final Set<int> _widePageIndices = <int>{};
  final Map<int, Size> _pageNaturalSizes = <int, Size>{};
  List<GalleryVirtualSlot> _virtualSlots = const <GalleryVirtualSlot>[];
  WidePageHalf _currentHalf = WidePageHalf.full;

  @override
  bool get _supportsLandscapeZoom => true;

  EffectiveReaderSettings get _effectiveWideSettings =>
      resolveReaderSettingsForComic(widget.comic.id);

  bool get _splitWideEnabled => _effectiveWideSettings.splitWidePages;
  bool get _invertWideSplit => _effectiveWideSettings.invertWidePageSplit;
  bool get _rotateWideEnabled => _effectiveWideSettings.rotateWidePages;

  @override
  void initState() {
    final pages = widget.pagesResult.pages;
    for (var i = 0; i < pages.length; i++) {
      final cached = _lookupCachedGalleryNaturalSize(pages[i].url);
      if (cached != null) {
        _pageNaturalSizes[i] = cached;
        if (isWidePageSize(cached)) {
          _widePageIndices.add(i);
        }
      }
    }
    _virtualSlots = _computeVirtualSlots();
    final initialIdx = _initialGalleryIndex;
    if (initialIdx >= 0 && initialIdx < _virtualSlots.length) {
      _currentHalf = _virtualSlots[initialIdx].half;
    }
    readerSplitWidePages.addListener(_onWidePageConfigChanged);
    readerInvertWidePageSplit.addListener(_onWidePageConfigChanged);
    readerRotateWidePages.addListener(_onWidePageConfigChanged);
    super.initState();
  }

  @override
  void dispose() {
    readerSplitWidePages.removeListener(_onWidePageConfigChanged);
    readerInvertWidePageSplit.removeListener(_onWidePageConfigChanged);
    readerRotateWidePages.removeListener(_onWidePageConfigChanged);
    super.dispose();
  }

  List<GalleryVirtualSlot> _computeVirtualSlots() {
    return buildSinglePageGallerySlots(
      pageCount: widget.pagesResult.pages.length,
      widePages: _widePageIndices,
      splitWidePages: _splitWideEnabled,
      direction: widget.readerDirection,
      invertSplit: _invertWideSplit,
    );
  }

  void _rebuildVirtualSlotsAndAnchor() {
    if (!mounted) return;
    final canonicalPage = _currentNotifier.value;
    final preferredHalf = _currentHalf;
    final nextSlots = _computeVirtualSlots();
    final targetSlot = gallerySlotIndexForCanonicalPage(
      nextSlots,
      canonicalPage,
      preferredHalf: preferredHalf,
    );
    setState(() {
      _virtualSlots = nextSlots;
      _currentHalf = targetSlot >= 0 && targetSlot < nextSlots.length
          ? nextSlots[targetSlot].half
          : WidePageHalf.full;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_pageController.hasClients) return;
      final currentSlot = _pageController.page?.round();
      if (currentSlot != targetSlot &&
          targetSlot >= 0 &&
          targetSlot < _virtualSlots.length) {
        _pageController.jumpToPage(targetSlot);
      }
    });
  }

  void _onWidePageConfigChanged() {
    _rebuildVirtualSlotsAndAnchor();
  }

  void _onPageNaturalSizeResolved(int pageIndex, Size size) {
    final prevSize = _pageNaturalSizes[pageIndex];
    _pageNaturalSizes[pageIndex] = size;
    final wasWide = _widePageIndices.contains(pageIndex);
    final nowWide = isWidePageSize(size);
    if (nowWide && !wasWide) {
      _widePageIndices.add(pageIndex);
      if (_splitWideEnabled || _rotateWideEnabled) {
        _rebuildVirtualSlotsAndAnchor();
      }
    } else if (!nowWide && wasWide) {
      _widePageIndices.remove(pageIndex);
      if (_splitWideEnabled || _rotateWideEnabled) {
        _rebuildVirtualSlotsAndAnchor();
      }
    }
    if (prevSize != size && mounted) {
      final slotIdx = _pageToGalleryIndex(pageIndex);
      _applyScaleTransformForGalleryIndex(slotIdx);
    }
  }

  @override
  int get _contentItemCount => _virtualSlots.length;

  @override
  int get _initialGalleryIndex =>
      gallerySlotIndexForCanonicalPage(_virtualSlots, _clampedStartIndex);

  @override
  int _pageToGalleryIndex(int pageIndex) =>
      gallerySlotIndexForCanonicalPage(_virtualSlots, pageIndex);

  @override
  int _galleryIndexToCanonicalPage(int galleryIndex) {
    if (_virtualSlots.isEmpty) return 0;
    final clamped = galleryIndex.clamp(0, _virtualSlots.length - 1);
    return _virtualSlots[clamped].pageIndex;
  }

  @override
  Size? _naturalSizeForGalleryIndex(int galleryIndex) {
    if (_virtualSlots.isEmpty) return null;
    final clamped = galleryIndex.clamp(0, _virtualSlots.length - 1);
    final slot = _virtualSlots[clamped];
    final size = _pageNaturalSizes[slot.pageIndex];
    if (size == null) return null;
    if (slot.half != WidePageHalf.full) {
      return Size(size.width / 2.0, size.height);
    }
    if (shouldRotateWidePageInPortrait(
      rotateWidePages: _rotateWideEnabled,
      splitWidePages: _splitWideEnabled,
      isWide: isWidePageSize(size),
      viewport: _lastGalleryViewport,
    )) {
      return Size(size.height, size.width);
    }
    return size;
  }

  @override
  String? get _currentSplitHalfBadge => widePageHalfBadgeLabel(_currentHalf);

  @override
  void _onGalleryPageChange(int galleryIndex) {
    if (galleryIndex >= 0 && galleryIndex < _virtualSlots.length) {
      final nextHalf = _virtualSlots[galleryIndex].half;
      if (nextHalf != _currentHalf && mounted) {
        setState(() => _currentHalf = nextHalf);
      }
    }
    super._onGalleryPageChange(galleryIndex);
  }

  @override
  Object? get _extraGalleryStamp => normalizeSinglePageWideGalleryStamp(
    splitWidePages: _splitWideEnabled,
    invertWideSplit: _invertWideSplit,
    rotateWidePages: _rotateWideEnabled,
    widePageCount: _widePageIndices.length,
  );

  @override
  Key get _canvasBackgroundKey =>
      const ValueKey<String>('reader_gallery_canvas_bg');

  @override
  int? _loadingPlaceholderPageNumber() => _currentPageNumberOrNull();

  @override
  Widget _buildGalleryItemContent(BuildContext context, int index) {
    final vertical = widget.readerDirection == ReaderDirection.topToBottom;
    final slot = _virtualSlots[index.clamp(0, _virtualSlots.length - 1)];
    final pageIndex = slot.pageIndex;
    final pageUrl = widget.pagesResult.pages[pageIndex].url;
    final isWide = _widePageIndices.contains(pageIndex);
    final trimEnabled =
        _readerPagedTrimEnabled &&
        !shouldUseAiPageImageProvider(AiReaderScope.of(context), pageUrl);
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final viewport = Size(
          constraints.hasBoundedWidth
              ? constraints.maxWidth
              : MediaQuery.sizeOf(context).width,
          constraints.hasBoundedHeight
              ? constraints.maxHeight
              : MediaQuery.sizeOf(context).height,
        );
        final rotate = shouldRotateWidePageInPortrait(
          rotateWidePages: _rotateWideEnabled,
          splitWidePages: _splitWideEnabled,
          isWide: isWide,
          viewport: viewport,
        );
        return Padding(
          padding: readerSidePaddingOf(
            context,
            constraints,
            verticalReader: vertical,
          ),
          child: _ReaderGalleryPageImage(
            url: pageUrl,
            pageNumber: pageIndex + 1,
            pressZoomController: _pressZoomController,
            scaleType: currentReaderScaleType,
            splitHalf: slot.half,
            rotateToFitPortrait: rotate,
            trimReaderMargins: trimEnabled,
            onNaturalSize: (size) =>
                _onPageNaturalSizeResolved(pageIndex, size),
          ),
        );
      },
    );
  }
}

class _ComicReaderTwoPageGalleryState extends _BaseComicReaderGalleryState {
  final Set<int> _widePageIndices = <int>{};
  final Map<int, Size> _pageNaturalSizes = <int, Size>{};

  int get _spreadCount => twoPageSpreadCount(
    widget.pagesResult.pages.length,
    singleCover: widget.twoPageSingleCover,
    widePages: _widePageIndices,
  );

  @override
  void initState() {
    final pages = widget.pagesResult.pages;
    for (var i = 0; i < pages.length; i++) {
      final cached = _lookupCachedGalleryNaturalSize(pages[i].url);
      if (cached != null) {
        _pageNaturalSizes[i] = cached;
        if (isWidePageSize(cached)) {
          _widePageIndices.add(i);
        }
      }
    }
    super.initState();
  }

  void _onPageNaturalSizeResolved(int pageIndex, Size size) {
    final prevSize = _pageNaturalSizes[pageIndex];
    _pageNaturalSizes[pageIndex] = size;
    final wasWide = _widePageIndices.contains(pageIndex);
    final nowWide = isWidePageSize(size);
    if (nowWide != wasWide) {
      final canonicalPage = _currentNotifier.value;
      if (nowWide) {
        _widePageIndices.add(pageIndex);
      } else {
        _widePageIndices.remove(pageIndex);
      }
      if (mounted) {
        final targetSpread = _pageToGalleryIndex(canonicalPage);
        setState(() {});
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !_pageController.hasClients) return;
          final currentSpread = _pageController.page?.round();
          if (currentSpread != targetSpread &&
              targetSpread >= 0 &&
              targetSpread < _spreadCount) {
            _pageController.jumpToPage(targetSpread);
          }
        });
      }
    } else if (prevSize != size && mounted) {
      _applyScaleTransformForGalleryIndex(_pageToGalleryIndex(pageIndex));
    }
  }

  @override
  int get _contentItemCount => _spreadCount;

  @override
  int get _initialGalleryIndex =>
      _spreadCount > 0 ? _pageToGalleryIndex(_clampedStartIndex) : 0;

  @override
  int _pageToGalleryIndex(int pageIndex) => twoPageToSpread(
    pageIndex,
    widget.pagesResult.pages.length,
    singleCover: widget.twoPageSingleCover,
    widePages: _widePageIndices,
  );

  @override
  int _galleryIndexToCanonicalPage(int galleryIndex) => twoPageSpreadFirstPage(
    galleryIndex,
    widget.pagesResult.pages.length,
    singleCover: widget.twoPageSingleCover,
    widePages: _widePageIndices,
  );

  @override
  Size? _naturalSizeForGalleryIndex(int galleryIndex) {
    final pages = twoPageSpreadPages(
      galleryIndex,
      widget.pagesResult.pages.length,
      singleCover: widget.twoPageSingleCover,
      widePages: _widePageIndices,
    );
    if (pages.isEmpty) return null;
    if (pages.length == 1) {
      return _pageNaturalSizes[pages.first];
    }
    final first = _pageNaturalSizes[pages[0]];
    final second = _pageNaturalSizes[pages[1]];
    if (first == null && second == null) return null;
    final w = (first?.width ?? second!.width) + (second?.width ?? first!.width);
    final h = math.max(first?.height ?? 0.0, second?.height ?? 0.0);
    return Size(w, h);
  }

  @override
  Object? get _extraGalleryStamp => Object.hash(
    currentTwoPageDirection,
    currentReaderTwoPageDirection,
    widget.twoPageSingleCover,
    _widePageIndices.length,
  );

  @override
  Key get _canvasBackgroundKey =>
      const ValueKey<String>('reader_two_page_gallery_canvas_bg');

  @override
  int? _loadingPlaceholderPageNumber() => null;

  @override
  FilterQuality? get _galleryFilterQuality => FilterQuality.high;

  @override
  Widget _buildGalleryItemContent(BuildContext context, int spreadIndex) {
    final pageCount = widget.pagesResult.pages.length;
    final spreadIndices = twoPageSpreadPages(
      spreadIndex,
      pageCount,
      singleCover: widget.twoPageSingleCover,
      widePages: _widePageIndices,
    );
    final isSoloCover =
        widget.twoPageSingleCover &&
        spreadIndex == 0 &&
        spreadIndices.length == 1;
    final isSoloWide =
        !isSoloCover &&
        spreadIndices.length == 1 &&
        _widePageIndices.contains(spreadIndices.first);
    final isSoloFullWidth = isSoloCover || isSoloWide;

    Widget left = spreadIndices.isNotEmpty
        ? _buildPageImage(context, spreadIndices[0])
        : const SizedBox.shrink();
    Widget right = spreadIndices.length > 1
        ? _buildPageImage(context, spreadIndices[1])
        : const SizedBox.shrink();

    if (!isSoloFullWidth &&
        currentTwoPageDirection == TwoPageDirection.rightToLeft) {
      final tmp = left;
      left = right;
      right = tmp;
    }

    late Alignment leftAlignment, rightAlignment;
    switch (currentReaderTwoPageDirection) {
      case ReaderTwoPageDirection.closeTo:
        leftAlignment = Alignment.centerRight;
        rightAlignment = Alignment.centerLeft;
        break;
      case ReaderTwoPageDirection.pullAway:
        leftAlignment = Alignment.centerLeft;
        rightAlignment = Alignment.centerRight;
        break;
      case ReaderTwoPageDirection.eachCentered:
        leftAlignment = Alignment.center;
        rightAlignment = Alignment.center;
        break;
    }

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final w = constraints.hasBoundedWidth
            ? constraints.maxWidth
            : MediaQuery.of(context).size.width;
        final h = constraints.hasBoundedHeight
            ? constraints.maxHeight
            : MediaQuery.of(context).size.height;
        final vertical = widget.readerDirection == ReaderDirection.topToBottom;
        final frame = readerSideFrame(
          verticalReader: vertical,
          viewport: Size(w, h),
        );
        final contentW = vertical ? frame.fit(w) : w;
        final contentH = vertical ? h : frame.fit(h);
        final Widget spreadContent = isSoloFullWidth
            ? SizedBox(
                key: ValueKey<String>(
                  isSoloCover
                      ? 'reader_two_page_solo_cover'
                      : 'reader_two_page_solo_wide',
                ),
                width: contentW,
                height: contentH,
                child: Center(child: left),
              )
            : SizedBox(
                width: contentW,
                height: contentH,
                child: Row(
                  children: [
                    SizedBox(
                      width: contentW / 2,
                      height: contentH,
                      child: Align(alignment: leftAlignment, child: left),
                    ),
                    SizedBox(
                      width: contentW / 2,
                      height: contentH,
                      child: Align(alignment: rightAlignment, child: right),
                    ),
                  ],
                ),
              );
        return SizedBox(
          width: w,
          height: h,
          child: Align(alignment: Alignment.center, child: spreadContent),
        );
      },
    );
  }

  Widget _buildPageImage(BuildContext context, int index) {
    if (index < 0 || index >= widget.pagesResult.pages.length) {
      return const SizedBox.shrink();
    }
    final pageUrl = widget.pagesResult.pages[index].url;
    final trimEnabled =
        _readerPagedTrimEnabled &&
        !shouldUseAiPageImageProvider(AiReaderScope.of(context), pageUrl);
    return _ReaderGalleryPageImage(
      url: pageUrl,
      pageNumber: index + 1,
      pressZoomController: _pressZoomController,
      scaleType: currentReaderScaleType,
      trimReaderMargins: trimEnabled,
      onNaturalSize: (size) => _onPageNaturalSizeResolved(index, size),
    );
  }

  @override
  List<_ReaderPageOption> _currentPageOptions() {
    final pages = widget.pagesResult.pages;
    if (pages.isEmpty) return const <_ReaderPageOption>[];
    final fallbackSpread = _pageToGalleryIndex(_currentNotifier.value);
    final spreadIndex = _pageController.hasClients
        ? (_pageController.page?.round() ?? fallbackSpread)
        : fallbackSpread;
    final clampedSpread = spreadIndex
        .clamp(0, math.max(0, _spreadCount - 1))
        .toInt();
    final spreadIndices = twoPageSpreadPages(
      clampedSpread,
      pages.length,
      singleCover: widget.twoPageSingleCover,
      widePages: _widePageIndices,
    );
    if (spreadIndices.isEmpty) {
      return const <_ReaderPageOption>[];
    }
    if (spreadIndices.length == 1) {
      final firstIndex = spreadIndices.first;
      return <_ReaderPageOption>[
        _ReaderPageOption(
          pageIndex: firstIndex,
          url: pages[firstIndex].url,
          label: '第 ${firstIndex + 1} 页',
        ),
      ];
    }
    final firstIndex = spreadIndices[0];
    final secondIndex = spreadIndices[1];
    final isRtl = currentTwoPageDirection == TwoPageDirection.rightToLeft;
    final leftPageIndex = isRtl ? secondIndex : firstIndex;
    final rightPageIndex = isRtl ? firstIndex : secondIndex;
    return <_ReaderPageOption>[
      _ReaderPageOption(
        pageIndex: leftPageIndex,
        url: pages[leftPageIndex].url,
        label: '左页 · 第 ${leftPageIndex + 1} 页',
      ),
      _ReaderPageOption(
        pageIndex: rightPageIndex,
        url: pages[rightPageIndex].url,
        label: '右页 · 第 ${rightPageIndex + 1} 页',
      ),
    ];
  }

  @override
  void _needJumpTo(int pageIndex, bool animation) {
    if (!_pageController.hasClients || _spreadCount <= 0) {
      return;
    }
    final target = _pageToGalleryIndex(pageIndex);
    final currentSpread =
        _pageController.page?.round() ??
        _pageToGalleryIndex(_currentNotifier.value);
    if (target == currentSpread) {
      final canonicalIndex = _galleryIndexToCanonicalPage(target);
      if (_sliderNotifier.value != canonicalIndex && mounted) {
        _sliderNotifier.value = canonicalIndex;
      }
      return;
    }
    _goToGalleryIndex(target, animate: !_noAnimation() && animation);
  }
}

const int _maxGalleryNaturalSizeCacheEntries = 256;
final Map<String, Size> _galleryNaturalSizeCache = <String, Size>{};

Size? _lookupCachedGalleryNaturalSize(String url) =>
    _galleryNaturalSizeCache[url];

void _rememberGalleryNaturalSize(String url, Size size) {
  _galleryNaturalSizeCache.remove(url);
  _galleryNaturalSizeCache[url] = size;
  while (_galleryNaturalSizeCache.length > _maxGalleryNaturalSizeCacheEntries) {
    _galleryNaturalSizeCache.remove(_galleryNaturalSizeCache.keys.first);
  }
}

class _ReaderGalleryPageImage extends StatefulWidget {
  final String url;
  final int pageNumber;
  final ReaderPressZoomController? pressZoomController;
  final ReaderScaleType scaleType;
  final WidePageHalf splitHalf;
  final bool rotateToFitPortrait;
  final bool trimReaderMargins;
  final ValueChanged<Size>? onNaturalSize;

  const _ReaderGalleryPageImage({
    required this.url,
    required this.pageNumber,
    this.pressZoomController,
    this.scaleType = ReaderScaleType.fitScreen,
    this.splitHalf = WidePageHalf.full,
    this.rotateToFitPortrait = false,
    this.trimReaderMargins = false,
    this.onNaturalSize,
  });

  @override
  State<_ReaderGalleryPageImage> createState() =>
      _ReaderGalleryPageImageState();
}

class _ReaderGalleryPageImageState extends State<_ReaderGalleryPageImage> {
  final ImageAutoRetryScheduler _autoRetry = ImageAutoRetryScheduler();
  int _reloadToken = 0;
  ImageProvider<Object>? _dimensionProvider;
  ImageStream? _dimensionStream;
  ImageStreamListener? _dimensionListener;
  Size? _reportedNaturalSize;
  ReaderTrimEdges? _trimEdges;
  int _trimGeneration = 0;

  @override
  void initState() {
    super.initState();
    _reportedNaturalSize = _lookupCachedGalleryNaturalSize(widget.url);
    if (widget.trimReaderMargins) {
      _loadTrimEdges();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncDimensionStream();
  }

  ImageProvider<Object> _currentImageProvider(BuildContext context) {
    return comicPageImageProvider(context, url: widget.url, upscale: true);
  }

  void _syncDimensionStream({bool force = false}) {
    final provider = _currentImageProvider(context);
    _attachDimensionStream(provider, force: force);
  }

  @override
  void didUpdateWidget(covariant _ReaderGalleryPageImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url) {
      _detachDimensionStream();
      _autoRetry.reset();
      _reloadToken = 0;
      _reportedNaturalSize = _lookupCachedGalleryNaturalSize(widget.url);
      _trimEdges = null;
      _trimGeneration++;
      if (widget.trimReaderMargins) {
        _loadTrimEdges();
      }
      _syncDimensionStream();
    } else if (oldWidget.trimReaderMargins != widget.trimReaderMargins) {
      _trimGeneration++;
      if (widget.trimReaderMargins) {
        _loadTrimEdges();
      } else {
        _trimEdges = null;
      }
    }
  }

  void _loadTrimEdges() {
    final gen = ++_trimGeneration;
    final targetUrl = widget.url;
    unawaited(
      detectReaderTrimForUrl(targetUrl).then((edges) {
        if (!mounted || gen != _trimGeneration || targetUrl != widget.url) {
          return;
        }
        if (_trimEdges != edges) {
          setState(() => _trimEdges = edges);
        }
      }),
    );
  }

  void _attachDimensionStream(
    ImageProvider<Object> provider, {
    bool force = false,
  }) {
    if (!force && _dimensionStream != null && _dimensionProvider == provider) {
      return;
    }
    _detachDimensionStream();
    _dimensionProvider = provider;
    final stream = provider.resolve(ImageConfiguration.empty);
    _dimensionStream = stream;
    _dimensionListener = ImageStreamListener((
      ImageInfo info,
      bool synchronousCall,
    ) {
      final size = Size(
        info.image.width.toDouble(),
        info.image.height.toDouble(),
      );
      if (size.width <= 0 || size.height <= 0) return;
      _rememberGalleryNaturalSize(widget.url, size);
      if (_reportedNaturalSize != size) {
        _reportedNaturalSize = size;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            widget.onNaturalSize?.call(size);
          }
        });
      }
    }, onError: (_, _) {});
    stream.addListener(_dimensionListener!);
  }

  void _detachDimensionStream() {
    if (_dimensionStream != null && _dimensionListener != null) {
      _dimensionStream!.removeListener(_dimensionListener!);
    }
    _dimensionProvider = null;
    _dimensionStream = null;
    _dimensionListener = null;
  }

  @override
  void dispose() {
    _detachDimensionStream();
    _autoRetry.dispose();
    super.dispose();
  }

  void _retry(ImageProvider<Object> provider, {required bool manual}) {
    if (!mounted) {
      return;
    }
    if (manual) {
      _autoRetry.reset();
    } else {
      _autoRetry.cancelPending();
    }
    try {
      PaintingBinding.instance.imageCache.evict(provider);
    } catch (_) {
      // Ignore when called outside an initialized Flutter binding.
    }
    setState(() {
      _reloadToken++;
    });
    _syncDimensionStream(force: true);
  }

  Widget _applyFourEdgeTrim(Widget child) {
    final edges = _trimEdges;
    if (!widget.trimReaderMargins || edges == null || !edges.hasTrim) {
      return child;
    }
    final hTotal = edges.left + edges.right;
    final vTotal = edges.top + edges.bottom;
    final retainedW = 1.0 - hTotal;
    final retainedH = 1.0 - vTotal;
    if (retainedW <= 0 || retainedH <= 0) {
      return child;
    }
    final alignX = hTotal > 0 ? (2 * edges.left / hTotal) - 1 : 0.0;
    final alignY = vTotal > 0 ? (2 * edges.top / vTotal) - 1 : 0.0;
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        if (!constraints.hasBoundedWidth ||
            !constraints.hasBoundedHeight ||
            constraints.maxWidth <= 0 ||
            constraints.maxHeight <= 0) {
          return child;
        }
        final expandedW = constraints.maxWidth / retainedW;
        final expandedH = constraints.maxHeight / retainedH;
        return ClipRect(
          child: OverflowBox(
            alignment: Alignment(alignX, alignY),
            minWidth: expandedW,
            maxWidth: expandedW,
            minHeight: expandedH,
            maxHeight: expandedH,
            child: child,
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final provider = _dimensionProvider ?? _currentImageProvider(context);
    final attemptToken = _reloadToken;
    Widget content = Image(
      image: provider,
      gaplessPlayback: true,
      fit: boxFitForReaderScaleType(widget.scaleType),
      filterQuality: FilterQuality.high,
      frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
        if (wasSynchronouslyLoaded || frame != null) {
          _autoRetry.reset();
          return buildReaderPageColorFiltered(
            child: child,
            useReaderColorFilter: true,
          );
        }
        return buildReaderPageLoading(pageNumber: widget.pageNumber);
      },
      errorBuilder: (context, error, stackTrace) {
        _autoRetry.scheduleRetry(
          attemptKey: attemptToken,
          url: widget.url,
          error: error,
          onRetry: () {
            if (!mounted || _reloadToken != attemptToken) {
              return;
            }
            _retry(provider, manual: false);
          },
        );
        return buildError(
          null,
          null,
          onRetry: () => _retry(provider, manual: true),
          readerPageNumber: widget.pageNumber,
        );
      },
    );

    if (widget.trimReaderMargins &&
        !shouldUseAiPageImageProvider(AiReaderScope.of(context), widget.url)) {
      content = _applyFourEdgeTrim(content);
    }

    if (widget.splitHalf != WidePageHalf.full) {
      content = ClipRect(
        child: Align(
          alignment: widget.splitHalf == WidePageHalf.left
              ? Alignment.centerLeft
              : Alignment.centerRight,
          widthFactor: 0.5,
          child: content,
        ),
      );
    } else if (widget.rotateToFitPortrait) {
      content = RotatedBox(quarterTurns: 1, child: content);
    }

    return KeyedSubtree(key: ValueKey<int>(_reloadToken), child: content);
  }
}

class _ReaderThumbnailGridSheet extends StatefulWidget {
  final List<ComicPage> pages;
  final int initialPageIndex;
  final Set<int> bookmarkedPageIndices;
  final ScrollController scrollController;
  final String host;
  final FeedNetworkPolicy networkPolicy;

  const _ReaderThumbnailGridSheet({
    required this.pages,
    required this.initialPageIndex,
    required this.bookmarkedPageIndices,
    required this.scrollController,
    required this.host,
    required this.networkPolicy,
  });

  @override
  State<_ReaderThumbnailGridSheet> createState() =>
      _ReaderThumbnailGridSheetState();
}

class _ThumbnailTileState {
  final String? localPath;
  final bool isLoading;
  final bool isFailed;
  final bool isManualPending;

  const _ThumbnailTileState({
    this.localPath,
    this.isLoading = false,
    this.isFailed = false,
    this.isManualPending = false,
  });

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is _ThumbnailTileState &&
            other.localPath == localPath &&
            other.isLoading == isLoading &&
            other.isFailed == isFailed &&
            other.isManualPending == isManualPending);
  }

  @override
  int get hashCode =>
      Object.hash(localPath, isLoading, isFailed, isManualPending);
}

class _ReaderThumbnailGridSheetState extends State<_ReaderThumbnailGridSheet> {
  static const int _maxConcurrentFetches = 2;
  static const int _maxDecodeWidth = 360;
  static const double _gridSpacing = 8.0;
  static const double _gridHorizontalPadding = 16.0;
  static const double _tileAspectRatio = 3.0 / 4.0;

  late final TextEditingController _jumpController;
  final Map<int, String> _resolvedPaths = <int, String>{};
  final Set<int> _diskChecked = <int>{};
  final Set<int> _diskChecking = <int>{};
  final Set<int> _failedIndices = <int>{};
  final Set<int> _manualPendingIndices = <int>{};
  final Set<int> _manualRequestedIndices = <int>{};
  final Map<int, image_cache.ImageRequestCancelToken> _inFlight =
      <int, image_cache.ImageRequestCancelToken>{};
  final Set<int> _visibleIndices = <int>{};
  final Map<int, ValueNotifier<_ThumbnailTileState>> _tileNotifiers =
      <int, ValueNotifier<_ThumbnailTileState>>{};
  final Map<int, Future<OfflineDownloadComicPageIndex>> _offlineComicIndices =
      <int, Future<OfflineDownloadComicPageIndex>>{};

  int _lastCrossAxisCount = 3;
  double _lastTileWidth = 100.0;
  bool _didInitialScroll = false;
  bool _viewportUpdateScheduled = false;

  bool get _canAutoFetchOnline {
    final kind = widget.networkPolicy.kind;
    if (kind == FeedNetworkKind.offline) {
      return false;
    }
    if (kind == FeedNetworkKind.mobile &&
        !widget.networkPolicy.allowMobilePreload) {
      return false;
    }
    return true;
  }

  _ThumbnailTileState _computeTileState(int index) {
    return _ThumbnailTileState(
      localPath: _resolvedPaths[index],
      isLoading: _inFlight.containsKey(index) || _diskChecking.contains(index),
      isFailed: _failedIndices.contains(index),
      isManualPending: _manualPendingIndices.contains(index),
    );
  }

  ValueNotifier<_ThumbnailTileState> _notifierForTile(int index) {
    return _tileNotifiers.putIfAbsent(
      index,
      () => ValueNotifier<_ThumbnailTileState>(_computeTileState(index)),
    );
  }

  void _updateTileState(int index) {
    final notifier = _tileNotifiers[index];
    if (notifier == null) return;
    notifier.value = _computeTileState(index);
  }

  Future<OfflineDownloadComicPageIndex> _ensureOfflineComicIndex(int comicId) {
    return _offlineComicIndices.putIfAbsent(
      comicId,
      () => loadOfflineDownloadPageIndex(comicId),
    );
  }

  void _preloadOfflineComicIndices() {
    for (final page in widget.pages) {
      if (!isOfflineDownloadImageUri(page.url)) continue;
      final parsed = tryParseOfflineDownloadPageUri(page.url);
      if (parsed != null) {
        _ensureOfflineComicIndex(parsed.comicId);
      }
    }
  }

  @override
  void initState() {
    super.initState();
    _jumpController = TextEditingController();
    _preloadOfflineComicIndices();
    widget.scrollController.addListener(_onScroll);
    widget.networkPolicy.addListener(_onNetworkPolicyChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _scrollToInitialPage();
      _updateVisibleWindow();
    });
  }

  @override
  void dispose() {
    widget.scrollController.removeListener(_onScroll);
    widget.networkPolicy.removeListener(_onNetworkPolicyChanged);
    for (final token in _inFlight.values) {
      token.cancel();
    }
    _inFlight.clear();
    for (final notifier in _tileNotifiers.values) {
      notifier.dispose();
    }
    _tileNotifiers.clear();
    _offlineComicIndices.clear();
    _jumpController.dispose();
    super.dispose();
  }

  void _onNetworkPolicyChanged() {
    if (!mounted) return;
    if (_canAutoFetchOnline && _manualPendingIndices.isNotEmpty) {
      final cleared = List<int>.of(_manualPendingIndices);
      _manualPendingIndices.clear();
      for (final index in cleared) {
        _updateTileState(index);
      }
      _fillNetworkSlots();
    }
  }

  void _onScroll() {
    if (!mounted || _viewportUpdateScheduled) return;
    _viewportUpdateScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _viewportUpdateScheduled = false;
      if (!mounted) return;
      _updateVisibleWindow();
    });
  }

  void _scrollToInitialPage() {
    if (_didInitialScroll || !widget.scrollController.hasClients) return;
    _didInitialScroll = true;
    final pageCount = widget.pages.length;
    if (pageCount <= 0) return;
    final position = widget.scrollController.position;
    if (!position.hasViewportDimension || position.maxScrollExtent <= 0) {
      return;
    }
    final columns = _lastCrossAxisCount;
    final tileHeight = _lastTileWidth / _tileAspectRatio;
    final rowExtent = tileHeight + _gridSpacing;
    final targetRow = widget.initialPageIndex ~/ columns;
    final centeredOffset =
        targetRow * rowExtent - (position.viewportDimension - tileHeight) / 2;
    final clampedOffset = centeredOffset.clamp(0.0, position.maxScrollExtent);
    if ((position.pixels - clampedOffset).abs() > 1.0) {
      widget.scrollController.jumpTo(clampedOffset);
    }
  }

  void _updateVisibleWindow() {
    final pageCount = widget.pages.length;
    if (pageCount <= 0) return;

    var firstIndex = 0;
    var lastIndex = math.min(pageCount - 1, _lastCrossAxisCount * 4 - 1);
    if (widget.scrollController.hasClients) {
      final position = widget.scrollController.position;
      if (position.hasViewportDimension) {
        final columns = _lastCrossAxisCount;
        final tileHeight = _lastTileWidth / _tileAspectRatio;
        final rowExtent = tileHeight + _gridSpacing;
        if (rowExtent > 0) {
          final totalRows = (pageCount + columns - 1) ~/ columns;
          final firstRow = math.max(0, (position.pixels / rowExtent).floor());
          final lastRow = math.min(
            totalRows - 1,
            ((position.pixels + position.viewportDimension) / rowExtent).ceil(),
          );
          firstIndex = firstRow * columns;
          lastIndex = math.min(pageCount - 1, (lastRow + 1) * columns - 1);
        }
      }
    }

    _visibleIndices
      ..clear()
      ..addAll(
        Iterable<int>.generate(
          math.max(0, lastIndex - firstIndex + 1),
          (offset) => firstIndex + offset,
        ),
      );

    // Cancelling a cache waiter cannot abort an active HTTP download.
    // Keep both slots occupied until completion, then refill from this window.
    for (final index in _visibleIndices) {
      _ensureTileResolved(index);
    }
    _fillNetworkSlots();
  }

  void _ensureTileResolved(int index) {
    if (index < 0 || index >= widget.pages.length) return;
    if (_resolvedPaths.containsKey(index) ||
        _diskChecking.contains(index) ||
        _inFlight.containsKey(index)) {
      return;
    }
    final url = widget.pages[index].url;
    if (isOfflineDownloadImageUri(url)) {
      if (_diskChecked.contains(index) && _failedIndices.contains(index)) {
        return;
      }
      _diskChecking.add(index);
      _updateTileState(index);
      unawaited(_resolveOfflineTile(index, url));
      return;
    }
    if (!_diskChecked.contains(index)) {
      _diskChecking.add(index);
      _updateTileState(index);
      unawaited(_lookupDiskCacheTile(index, url));
    }
  }

  Future<void> _resolveOfflineTile(
    int index,
    String url, {
    bool forceRequery = false,
  }) async {
    try {
      final CacheImageResult result;
      final parsed = forceRequery ? null : tryParseOfflineDownloadPageUri(url);
      if (parsed != null) {
        final comicIndex = await _ensureOfflineComicIndex(parsed.comicId);
        result = await resolveOfflineDownloadPageFromIndex(
          index: comicIndex,
          rawUrl: url,
          decodeDimensions: false,
        );
      } else {
        result = await resolveOfflineDownloadImage(
          url,
          decodeDimensions: false,
        );
      }
      if (!mounted) return;
      _diskChecking.remove(index);
      _diskChecked.add(index);
      _failedIndices.remove(index);
      _resolvedPaths[index] = result.localPath;
      _updateTileState(index);
    } catch (_) {
      if (!mounted) return;
      _diskChecking.remove(index);
      _diskChecked.add(index);
      _failedIndices.add(index);
      _updateTileState(index);
    }
  }

  Future<void> _lookupDiskCacheTile(int index, String url) async {
    CacheImageResult? cached;
    if (widget.host.isNotEmpty) {
      cached = await image_cache.lookupCachedImage(
        host: widget.host,
        url: url,
        ignoreFormat: true,
      );
    }
    if (!mounted) return;
    _diskChecking.remove(index);
    _diskChecked.add(index);
    if (cached != null) {
      _failedIndices.remove(index);
      _manualPendingIndices.remove(index);
      _resolvedPaths[index] = cached.localPath;
    } else if (!_canAutoFetchOnline &&
        !_manualRequestedIndices.contains(index)) {
      _manualPendingIndices.add(index);
    }
    _updateTileState(index);
    if (cached == null) {
      _fillNetworkSlots();
    }
  }

  void _requestManualTileLoad(int index) {
    if (index < 0 || index >= widget.pages.length) return;
    final url = widget.pages[index].url;
    if (isOfflineDownloadImageUri(url)) {
      if (_diskChecking.contains(index) || _resolvedPaths.containsKey(index)) {
        return;
      }
      _failedIndices.remove(index);
      _diskChecking.add(index);
      _updateTileState(index);
      unawaited(_resolveOfflineTile(index, url, forceRequery: true));
      return;
    }
    _failedIndices.remove(index);
    _manualPendingIndices.remove(index);
    _manualRequestedIndices.add(index);
    _diskChecked.add(index);
    _updateTileState(index);
    _fillNetworkSlots();
  }

  void _fillNetworkSlots() {
    if (!mounted || widget.host.isEmpty) return;
    for (final index in _visibleIndices) {
      if (_inFlight.length >= _maxConcurrentFetches) return;
      if (_resolvedPaths.containsKey(index) ||
          _inFlight.containsKey(index) ||
          _failedIndices.contains(index) ||
          !_diskChecked.contains(index)) {
        continue;
      }
      final url = widget.pages[index].url;
      if (isOfflineDownloadImageUri(url)) continue;
      final allowed =
          _canAutoFetchOnline || _manualRequestedIndices.contains(index);
      if (!allowed) continue;

      final token = image_cache.ImageRequestCancelToken();
      _inFlight[index] = token;
      _updateTileState(index);
      unawaited(_fetchOnlineTile(index, url, token));
    }
  }

  Future<void> _fetchOnlineTile(
    int index,
    String url,
    image_cache.ImageRequestCancelToken token,
  ) async {
    try {
      final result = await image_cache.cacheImage(
        host: widget.host,
        url: url,
        ignoreFormat: true,
        priority: image_cache.ImageLoadPriority.visible,
        cancelToken: token,
      );
      if (!mounted || token.isCancelled) return;
      _failedIndices.remove(index);
      _manualPendingIndices.remove(index);
      _resolvedPaths[index] = result.localPath;
      _updateTileState(index);
    } on image_cache.ImageRequestCancelledException {
      // Cancelled due to scroll or sheet dismiss; allow future retry.
    } catch (_) {
      if (!mounted || token.isCancelled) return;
      _failedIndices.add(index);
      _updateTileState(index);
    } finally {
      if (identical(_inFlight[index], token)) {
        _inFlight.remove(index);
      }
      if (mounted) {
        _updateTileState(index);
        _fillNetworkSlots();
      }
    }
  }

  void _submitNumericJump() {
    final parsed = int.tryParse(_jumpController.text.trim());
    if (parsed == null) {
      Navigator.of(context).pop();
      return;
    }
    Navigator.of(context).pop(parsed.clamp(1, widget.pages.length));
  }

  int _computeCrossAxisCount(double width, bool isLandscape) {
    if (!isLandscape) return 3;
    if (width >= 720) return 5;
    if (width >= 520) return 4;
    return 3;
  }

  Widget _buildThumbnailTile({
    required BuildContext context,
    required int index,
    required double tileLogicalWidth,
    required double dpr,
    required ColorScheme scheme,
  }) {
    final isCurrent = index == widget.initialPageIndex;
    final isBookmarked = widget.bookmarkedPageIndices.contains(index);

    final decodeWidth = math.min(
      _maxDecodeWidth,
      (tileLogicalWidth * dpr).round().clamp(1, _maxDecodeWidth),
    );
    final decodeHeight = (decodeWidth / _tileAspectRatio).round();

    final content = ValueListenableBuilder<_ThumbnailTileState>(
      valueListenable: _notifierForTile(index),
      builder:
          (BuildContext context, _ThumbnailTileState tileState, Widget? _) {
            final localPath = tileState.localPath;
            if (localPath != null) {
              return Image(
                image: ResizeImage.resizeIfNeeded(
                  decodeWidth,
                  decodeHeight,
                  FileImage(File(localPath)),
                ),
                fit: BoxFit.cover,
                gaplessPlayback: true,
                filterQuality: FilterQuality.low,
                errorBuilder: (_, _, _) => const Center(
                  child: Icon(
                    Icons.broken_image_outlined,
                    color: Colors.white38,
                    size: 24,
                  ),
                ),
              );
            }
            if (tileState.isManualPending || tileState.isFailed) {
              final isFailed = tileState.isFailed;
              return Center(
                child: Tooltip(
                  message: isFailed ? '点击重试加载缩略图' : '流量网络下点击加载缩略图',
                  child: Material(
                    type: MaterialType.transparency,
                    child: InkWell(
                      key: ValueKey<String>('reader_thumbnail_load_$index'),
                      borderRadius: BorderRadius.circular(22),
                      onTap: () => _requestManualTileLoad(index),
                      child: SizedBox(
                        width: 44,
                        height: 44,
                        child: Icon(
                          isFailed
                              ? Icons.refresh_rounded
                              : Icons.cloud_download_outlined,
                          color: Colors.white60,
                          size: 24,
                        ),
                      ),
                    ),
                  ),
                ),
              );
            }
            if (tileState.isLoading) {
              return const Center(
                child: SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              );
            }
            return const Center(
              child: Icon(
                Icons.image_outlined,
                color: Colors.white24,
                size: 24,
              ),
            );
          },
    );

    return Semantics(
      button: true,
      selected: isCurrent,
      label:
          '第 ${index + 1} 页${isCurrent ? '，当前页' : ''}${isBookmarked ? '，已加书签' : ''}',
      child: Material(
        color: const Color(0xFF2A2A2C),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: isCurrent
              ? BorderSide(color: scheme.primary, width: 2)
              : const BorderSide(color: Colors.white12, width: 1),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: ValueKey<String>('reader_thumbnail_tile_$index'),
          onTap: () => Navigator.of(context).pop(index + 1),
          child: Stack(
            fit: StackFit.expand,
            children: [
              content,
              if (isCurrent)
                Positioned(
                  top: 6,
                  left: 6,
                  child: Container(
                    key: ValueKey<String>(
                      'reader_thumbnail_current_badge_$index',
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: scheme.primary,
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      '当前',
                      style: TextStyle(
                        color: scheme.onPrimary,
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              if (isBookmarked)
                Positioned(
                  top: 4,
                  right: 4,
                  child: Icon(
                    Icons.bookmark,
                    key: ValueKey<String>('reader_thumbnail_bookmark_$index'),
                    color: Colors.amber,
                    size: 18,
                    shadows: const <Shadow>[
                      Shadow(color: Color(0xAA000000), blurRadius: 4),
                    ],
                  ),
                ),
              Positioned(
                bottom: 6,
                right: 6,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xD90E0E10),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    '${index + 1}',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11,
                      fontWeight: FontWeight.w500,
                      fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pageCount = widget.pages.length;
    final currentPage = (widget.initialPageIndex + 1).clamp(1, pageCount);
    final media = MediaQuery.of(context);
    final isLandscape = media.size.width > media.size.height;
    final dpr = media.devicePixelRatio;

    return ReaderDarkSheetChrome(
      key: const ValueKey<String>('reader_page_jump_dialog'),
      dragHandleKey: const ValueKey<String>(
        'reader_thumbnail_grid_drag_handle',
      ),
      expandChild: true,
      child: Builder(
        builder: (BuildContext themedContext) {
          final scheme = Theme.of(themedContext).colorScheme;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 2, 8, 6),
                child: Row(
                  children: [
                    const Text(
                      '页面预览',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const Spacer(),
                    Text(
                      '$currentPage/$pageCount',
                      key: const ValueKey<String>(
                        'reader_thumbnail_sheet_counter',
                      ),
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 13,
                        fontFeatures: <FontFeature>[
                          FontFeature.tabularFigures(),
                        ],
                      ),
                    ),
                    const SizedBox(width: 4),
                    IconButton(
                      key: const ValueKey<String>('reader_page_jump_cancel'),
                      tooltip: '关闭',
                      icon: const Icon(
                        Icons.close,
                        color: Colors.white70,
                        size: 20,
                      ),
                      constraints: const BoxConstraints(
                        minWidth: 44,
                        minHeight: 44,
                      ),
                      onPressed: () => Navigator.of(themedContext).pop(),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                        key: const ValueKey<String>('reader_page_jump_input'),
                        controller: _jumpController,
                        keyboardType: TextInputType.number,
                        textInputAction: TextInputAction.go,
                        inputFormatters: <TextInputFormatter>[
                          FilteringTextInputFormatter.digitsOnly,
                        ],
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 14,
                          fontFeatures: <FontFeature>[
                            FontFeature.tabularFigures(),
                          ],
                        ),
                        decoration: InputDecoration(
                          isDense: true,
                          filled: true,
                          fillColor: const Color(0xFF2A2A2C),
                          hintText: '输入页码 (1 - $pageCount)',
                          hintStyle: const TextStyle(
                            color: Colors.white38,
                            fontSize: 14,
                          ),
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 12,
                          ),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10),
                            borderSide: const BorderSide(color: Colors.white24),
                          ),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10),
                            borderSide: const BorderSide(color: Colors.white24),
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10),
                            borderSide: BorderSide(color: scheme.primary),
                          ),
                        ),
                        onSubmitted: (_) => _submitNumericJump(),
                      ),
                    ),
                    const SizedBox(width: 8),
                    ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 44),
                      child: ElevatedButton(
                        key: const ValueKey<String>('reader_page_jump_confirm'),
                        style: ElevatedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 18),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                        onPressed: _submitNumericJump,
                        child: const Text('跳转'),
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: LayoutBuilder(
                  builder: (BuildContext context, BoxConstraints constraints) {
                    final crossAxisCount = _computeCrossAxisCount(
                      constraints.maxWidth,
                      isLandscape,
                    );
                    final gridWidth = math.max(
                      1.0,
                      constraints.maxWidth - _gridHorizontalPadding * 2,
                    );
                    final tileWidth =
                        (gridWidth - _gridSpacing * (crossAxisCount - 1)) /
                        crossAxisCount;
                    final crossAxisChanged =
                        _lastCrossAxisCount != crossAxisCount;
                    _lastCrossAxisCount = crossAxisCount;
                    _lastTileWidth = tileWidth;
                    if (crossAxisChanged && _didInitialScroll) {
                      _onScroll();
                    }
                    return GridView.builder(
                      key: const ValueKey<String>('reader_thumbnail_grid'),
                      controller: widget.scrollController,
                      padding: const EdgeInsets.fromLTRB(
                        _gridHorizontalPadding,
                        0,
                        _gridHorizontalPadding,
                        20,
                      ),
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: crossAxisCount,
                        mainAxisSpacing: _gridSpacing,
                        crossAxisSpacing: _gridSpacing,
                        childAspectRatio: _tileAspectRatio,
                      ),
                      itemCount: pageCount,
                      itemBuilder: (BuildContext context, int index) {
                        return _buildThumbnailTile(
                          context: context,
                          index: index,
                          tileLogicalWidth: tileWidth,
                          dpr: dpr,
                          scheme: scheme,
                        );
                      },
                    );
                  },
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _FullScreenStatusPill extends StatefulWidget {
  final ValueListenable<int> currentNotifier;
  final int pageCount;
  final String? Function() halfBadgeProvider;
  final bool showPageNumber;
  final bool showClock;
  final bool showBattery;

  const _FullScreenStatusPill({
    required this.currentNotifier,
    required this.pageCount,
    required this.halfBadgeProvider,
    required this.showPageNumber,
    required this.showClock,
    required this.showBattery,
  });

  @override
  State<_FullScreenStatusPill> createState() => _FullScreenStatusPillState();
}

class _FullScreenStatusPillState extends State<_FullScreenStatusPill>
    with WidgetsBindingObserver {
  Timer? _minuteTimer;
  DateTime _now = DateTime.now();
  AndroidBatteryStatus? _batteryStatus;
  bool _resumed = true;

  bool get _needsMinuteTick => widget.showClock || widget.showBattery;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _resumed = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    if (_resumed && _needsMinuteTick) {
      _refreshNowAndBattery();
      _scheduleNextMinuteTick();
    }
  }

  @override
  void didUpdateWidget(covariant _FullScreenStatusPill oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_needsMinuteTick) {
      _cancelMinuteTimer();
      _batteryStatus = null;
      return;
    }
    if (!widget.showBattery) {
      _batteryStatus = null;
    }
    if (_resumed) {
      if (widget.showBattery && !oldWidget.showBattery) {
        unawaited(_refreshBattery());
      }
      if (_minuteTimer == null) {
        _now = DateTime.now();
        _scheduleNextMinuteTick();
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final nextResumed = state == AppLifecycleState.resumed;
    if (nextResumed == _resumed) return;
    _resumed = nextResumed;
    if (_resumed && _needsMinuteTick) {
      _refreshNowAndBattery();
      _scheduleNextMinuteTick();
    } else {
      _cancelMinuteTimer();
    }
  }

  void _cancelMinuteTimer() {
    _minuteTimer?.cancel();
    _minuteTimer = null;
  }

  void _refreshNowAndBattery() {
    _now = DateTime.now();
    if (widget.showBattery) {
      unawaited(_refreshBattery());
    }
  }

  Future<void> _refreshBattery() async {
    final status = await methods.androidGetBatteryStatus();
    if (!mounted || !widget.showBattery) return;
    setState(() {
      _batteryStatus = status;
    });
  }

  void _scheduleNextMinuteTick() {
    _cancelMinuteTimer();
    if (!mounted || !_resumed || !_needsMinuteTick) return;
    final now = DateTime.now();
    final remainingMs = 60000 - (now.second * 1000 + now.millisecond);
    final delay = Duration(milliseconds: remainingMs < 50 ? 50 : remainingMs);
    _minuteTimer = Timer(delay, () {
      if (!mounted || !_resumed || !_needsMinuteTick) return;
      setState(() {
        _now = DateTime.now();
      });
      if (widget.showBattery) {
        unawaited(_refreshBattery());
      }
      _scheduleNextMinuteTick();
    });
  }

  @override
  void dispose() {
    _cancelMinuteTimer();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  String _formatClock(DateTime time) {
    final hh = time.hour.toString().padLeft(2, '0');
    final mm = time.minute.toString().padLeft(2, '0');
    return '$hh:$mm';
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: widget.currentNotifier,
      builder: (BuildContext context, int current, Widget? _) {
        final segments = <String>[];
        if (widget.showPageNumber && widget.pageCount > 0) {
          final halfBadge = widget.halfBadgeProvider();
          final baseText = '${current + 1} / ${widget.pageCount}';
          segments.add(halfBadge == null ? baseText : '$baseText · $halfBadge');
        }
        if (widget.showClock) {
          segments.add(_formatClock(_now));
        }
        final battery = widget.showBattery ? _batteryStatus : null;
        if (battery != null) {
          segments.add('${battery.level}%');
        }
        if (segments.isEmpty) {
          return const SizedBox.shrink();
        }
        return Container(
          key: const ValueKey<String>('reader_fullscreen_status_pill'),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            color: const Color(0xBF000000),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: Colors.white.withValues(alpha: 0.12),
              width: 1,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Text(
                segments.join(' · '),
                style: const TextStyle(
                  color: Color(0xE6FFFFFF),
                  fontSize: 11,
                  height: 1.1,
                  fontWeight: FontWeight.w500,
                  fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
                ),
              ),
              if (battery != null) ...[
                const SizedBox(width: 5),
                if (battery.isCharging)
                  const Icon(
                    Icons.bolt,
                    key: ValueKey<String>('reader_fullscreen_battery_charging'),
                    size: 13,
                    color: Color(0xE6FFFFFF),
                  )
                else
                  CustomPaint(
                    key: const ValueKey<String>(
                      'reader_fullscreen_battery_icon',
                    ),
                    size: const Size(15, 9),
                    painter: _BatteryGlyphPainter(level: battery.level),
                  ),
              ],
            ],
          ),
        );
      },
    );
  }
}

class _BatteryGlyphPainter extends CustomPainter {
  final int level;

  const _BatteryGlyphPainter({required this.level});

  @override
  void paint(Canvas canvas, Size size) {
    const color = Color(0xE6FFFFFF);
    final strokePaint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;
    final fillPaint = Paint()
      ..color = color
      ..style = PaintingStyle.fill;

    final bodyRect = RRect.fromRectAndRadius(
      Rect.fromLTWH(0.6, 0.6, size.width - 3.2, size.height - 1.2),
      const Radius.circular(1.8),
    );
    canvas.drawRRect(bodyRect, strokePaint);

    final capRect = Rect.fromLTWH(
      size.width - 1.8,
      size.height * 0.28,
      1.6,
      size.height * 0.44,
    );
    canvas.drawRect(capRect, fillPaint);

    final fillFraction = (level.clamp(0, 100)) / 100.0;
    final innerMaxWidth = size.width - 6.0;
    final innerWidth = innerMaxWidth * fillFraction;
    if (innerWidth > 0.5) {
      final fillRect = RRect.fromRectAndRadius(
        Rect.fromLTWH(2.0, 2.0, innerWidth, size.height - 4.0),
        const Radius.circular(0.8),
      );
      canvas.drawRRect(fillRect, fillPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _BatteryGlyphPainter oldDelegate) =>
      oldDelegate.level != level;
}

class _ReaderSliderBookmarkTicksPainter extends CustomPainter {
  final Set<int> bookmarkedIndices;
  final int maxIndex;
  final bool rtl;

  const _ReaderSliderBookmarkTicksPainter({
    required this.bookmarkedIndices,
    required this.maxIndex,
    required this.rtl,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (maxIndex <= 0 || bookmarkedIndices.isEmpty || size.width <= 28) {
      return;
    }
    const horizontalInset = 14.0;
    final usableWidth = size.width - horizontalInset * 2;
    if (usableWidth <= 0) return;

    final paint = Paint()
      ..color = Colors.amberAccent.withValues(alpha: 0.85)
      ..style = PaintingStyle.fill;
    final centerY = size.height / 2;

    for (final index in bookmarkedIndices) {
      if (index < 0 || index > maxIndex) continue;
      final ratio = index / maxIndex;
      final effectiveRatio = rtl ? (1.0 - ratio) : ratio;
      final x = horizontalInset + usableWidth * effectiveRatio;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: Offset(x, centerY), width: 2.5, height: 8.0),
          const Radius.circular(1.2),
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _ReaderSliderBookmarkTicksPainter oldDelegate) {
    return oldDelegate.maxIndex != maxIndex ||
        oldDelegate.rtl != rtl ||
        oldDelegate.bookmarkedIndices.length != bookmarkedIndices.length ||
        !oldDelegate.bookmarkedIndices.containsAll(bookmarkedIndices);
  }
}

class _ReaderBookmarksSheet extends StatefulWidget {
  final int comicId;
  final int pageCount;
  final int currentPageIndex;
  final int? returnPageIndex;
  final List<reader_history.ReaderBookmark> initialBookmarks;
  final ValueChanged<int> onJumpToBookmark;
  final VoidCallback onReturnToProgress;

  const _ReaderBookmarksSheet({
    required this.comicId,
    required this.pageCount,
    required this.currentPageIndex,
    required this.returnPageIndex,
    required this.initialBookmarks,
    required this.onJumpToBookmark,
    required this.onReturnToProgress,
  });

  @override
  State<_ReaderBookmarksSheet> createState() => _ReaderBookmarksSheetState();
}

class _ReaderBookmarksSheetState extends State<_ReaderBookmarksSheet> {
  late List<reader_history.ReaderBookmark> _bookmarks;

  @override
  void initState() {
    super.initState();
    _bookmarks = List<reader_history.ReaderBookmark>.of(
      widget.initialBookmarks,
    );
  }

  Future<void> _reload() async {
    final loaded = await methods.loadReaderBookmarks(widget.comicId);
    if (!mounted) return;
    setState(() {
      _bookmarks = loaded;
    });
  }

  Future<void> _toggleCurrentPage() async {
    if (widget.pageCount <= 0) return;
    final clamped = widget.currentPageIndex.clamp(0, widget.pageCount - 1);
    await methods.toggleReaderBookmark(widget.comicId, clamped);
    await _reload();
  }

  Future<void> _deleteBookmark(reader_history.ReaderBookmark bookmark) async {
    await methods.deleteReaderBookmark(widget.comicId, bookmark.pageIndex);
    await _reload();
  }

  Future<void> _editNote(reader_history.ReaderBookmark bookmark) async {
    final saved = await showDialog<String>(
      context: context,
      builder: (BuildContext dialogContext) {
        return _BookmarkNoteEditDialog(
          pageNumber: bookmark.pageIndex + 1,
          initialNote: bookmark.note,
        );
      },
    );
    if (saved == null) return;
    await methods.saveReaderBookmarkNote(
      widget.comicId,
      bookmark.pageIndex,
      saved,
    );
    await _reload();
  }

  String _formatTimestamp(int epochMs) {
    if (epochMs <= 0) return '';
    final dt = DateTime.fromMillisecondsSinceEpoch(epochMs);
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    return '$m-$d $hh:$mm';
  }

  @override
  Widget build(BuildContext context) {
    final currentBookmarked = _bookmarks.any(
      (b) => b.pageIndex == widget.currentPageIndex,
    );
    final showReturnChip =
        widget.returnPageIndex != null &&
        widget.returnPageIndex != widget.currentPageIndex &&
        widget.returnPageIndex! >= 0 &&
        widget.returnPageIndex! < widget.pageCount;
    final maxHeight = MediaQuery.sizeOf(context).height * 0.72;

    return ReaderDarkSheetChrome(
      dragHandleKey: const ValueKey<String>('reader_bookmarks_drag_handle'),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 12, 8),
              child: Row(
                children: [
                  const Icon(
                    Icons.bookmarks_outlined,
                    color: Colors.white,
                    size: 20,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '页码书签（${_bookmarks.length}）',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                      fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
                    ),
                  ),
                  const Spacer(),
                  if (widget.pageCount > 0)
                    TextButton.icon(
                      key: const ValueKey<String>(
                        'reader_bookmark_sheet_toggle_current',
                      ),
                      onPressed: _toggleCurrentPage,
                      icon: Icon(
                        currentBookmarked
                            ? Icons.bookmark_remove_outlined
                            : Icons.bookmark_add_outlined,
                        size: 18,
                      ),
                      label: Text(
                        currentBookmarked
                            ? '取消第 ${widget.currentPageIndex + 1} 页'
                            : '收藏第 ${widget.currentPageIndex + 1} 页',
                      ),
                    ),
                ],
              ),
            ),
            if (showReturnChip)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: ActionChip(
                    key: const ValueKey<String>('reader_bookmark_return_chip'),
                    avatar: const Icon(
                      Icons.undo,
                      size: 16,
                      color: Colors.amberAccent,
                    ),
                    label: Text(
                      '返回原进度 · 第 ${widget.returnPageIndex! + 1} 页',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontFeatures: <FontFeature>[
                          FontFeature.tabularFigures(),
                        ],
                      ),
                    ),
                    onPressed: widget.onReturnToProgress,
                  ),
                ),
              ),
            const Divider(height: 1, color: Colors.white12),
            if (_bookmarks.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 24,
                  vertical: 32,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: const [
                    Icon(
                      Icons.bookmark_border,
                      size: 36,
                      color: Colors.white38,
                    ),
                    SizedBox(height: 8),
                    Text(
                      '还没有页码书签',
                      style: TextStyle(color: Colors.white70, fontSize: 14),
                    ),
                    SizedBox(height: 4),
                    Text(
                      '点击顶部书签图标即可一键记录当前页',
                      style: TextStyle(color: Colors.white54, fontSize: 12),
                    ),
                  ],
                ),
              )
            else
              Flexible(
                child: ListView.separated(
                  shrinkWrap: true,
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  itemCount: _bookmarks.length,
                  separatorBuilder: (_, _) =>
                      const Divider(height: 1, color: Colors.white12),
                  itemBuilder: (BuildContext context, int index) {
                    final bookmark = _bookmarks[index];
                    final isCurrent =
                        bookmark.pageIndex == widget.currentPageIndex;
                    final timeText = _formatTimestamp(bookmark.createdAt);
                    return InkWell(
                      key: ValueKey<String>(
                        'reader_bookmark_row_${bookmark.pageIndex}',
                      ),
                      onTap: () => widget.onJumpToBookmark(bookmark.pageIndex),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 8,
                        ),
                        child: Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 5,
                              ),
                              decoration: BoxDecoration(
                                color: isCurrent
                                    ? Colors.amberAccent.withValues(alpha: 0.2)
                                    : Colors.white10,
                                borderRadius: BorderRadius.circular(8),
                                border: isCurrent
                                    ? Border.all(
                                        color: Colors.amberAccent.withValues(
                                          alpha: 0.7,
                                        ),
                                      )
                                    : null,
                              ),
                              child: Text(
                                '第 ${bookmark.pageIndex + 1} 页',
                                style: TextStyle(
                                  color: isCurrent
                                      ? Colors.amberAccent
                                      : Colors.white,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  fontFeatures: const <FontFeature>[
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (bookmark.note.isNotEmpty)
                                    Text(
                                      bookmark.note,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 13,
                                      ),
                                    ),
                                  if (timeText.isNotEmpty)
                                    Text(
                                      timeText,
                                      style: const TextStyle(
                                        color: Colors.white54,
                                        fontSize: 11,
                                        fontFeatures: <FontFeature>[
                                          FontFeature.tabularFigures(),
                                        ],
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            IconButton(
                              key: ValueKey<String>(
                                'reader_bookmark_edit_${bookmark.pageIndex}',
                              ),
                              tooltip: '编辑备注',
                              constraints: const BoxConstraints(
                                minWidth: 44,
                                minHeight: 44,
                              ),
                              padding: EdgeInsets.zero,
                              onPressed: () => _editNote(bookmark),
                              icon: const Icon(
                                Icons.edit_outlined,
                                size: 19,
                                color: Colors.white70,
                              ),
                            ),
                            IconButton(
                              key: ValueKey<String>(
                                'reader_bookmark_delete_${bookmark.pageIndex}',
                              ),
                              tooltip: '删除书签',
                              constraints: const BoxConstraints(
                                minWidth: 44,
                                minHeight: 44,
                              ),
                              padding: EdgeInsets.zero,
                              onPressed: () => _deleteBookmark(bookmark),
                              icon: const Icon(
                                Icons.delete_outline,
                                size: 19,
                                color: Colors.white70,
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _BookmarkNoteEditDialog extends StatefulWidget {
  final int pageNumber;
  final String initialNote;

  const _BookmarkNoteEditDialog({
    required this.pageNumber,
    required this.initialNote,
  });

  @override
  State<_BookmarkNoteEditDialog> createState() =>
      _BookmarkNoteEditDialogState();
}

class _BookmarkNoteEditDialogState extends State<_BookmarkNoteEditDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialNote);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final sheetTheme = buildReaderDarkSheetTheme(Theme.of(context));
    return Theme(
      data: sheetTheme,
      child: AlertDialog(
        backgroundColor: const Color(0xFF222224),
        title: Text('第 ${widget.pageNumber} 页备注'),
        content: TextField(
          key: const ValueKey<String>('reader_bookmark_note_input'),
          controller: _controller,
          autofocus: true,
          maxLength: 80,
          style: const TextStyle(color: Colors.white),
          decoration: InputDecoration(
            hintText: '输入简短备注（可选）',
            hintStyle: const TextStyle(color: Colors.white38),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
          ),
          onSubmitted: (value) => Navigator.of(context).pop(value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          ElevatedButton(
            key: const ValueKey<String>('reader_bookmark_note_save'),
            onPressed: () => Navigator.of(context).pop(_controller.text),
            child: const Text('保存'),
          ),
        ],
      ),
    );
  }
}
