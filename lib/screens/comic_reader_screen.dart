import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:another_xlider/another_xlider.dart';
import 'package:another_xlider/models/slider_step.dart';
import 'package:another_xlider/models/tooltip/tooltip.dart';
import 'package:another_xlider/models/trackbar.dart';
import 'package:event/event.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:wnacg/basic/commons.dart';
import 'package:wnacg/backend/cache.dart' as image_cache;
import 'package:wnacg/backend/history.dart' as reader_history;
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/translation_visibility.dart';
import '../../basic/methods.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/feed_network.dart';
import '../../configs/reader_controller_type.dart';
import '../../configs/reader_direction.dart';
import '../../configs/reader_scroll_by_screen_percentage.dart';
import '../../configs/reader_slider_position.dart';
import '../../configs/reader_two_page_direction.dart';
import '../../configs/reader_type.dart';
import '../../configs/reader_trim.dart';
import '../../configs/reader_side_inset.dart';
import '../../configs/reader_wheel.dart';
import '../../configs/reader_zoom_scale.dart';
import '../../configs/two_page_direction.dart';
import '../configs/appearance.dart' show appearance;
import '../configs/full_screen_page_number.dart';
import '../configs/drag_region_lock.dart';
import '../configs/gesture_speed.dart';
import '../configs/no_reader_anime.dart';
import '../configs/themes.dart' show appShouldReduceMotion;
import '../configs/volume_controller.dart';
import './components/content_error.dart';
import 'package:modal_bottom_sheet/modal_bottom_sheet.dart' as mbs;
import 'package:photo_view/photo_view.dart';
import 'package:photo_view/photo_view_gallery.dart';
import 'package:zoomable_positioned_list/zoomable_positioned_list.dart'
    as zoomable;

import 'components/ai_reader.dart';
import 'components/images.dart';
import 'components/reader_press_zoom.dart';
import 'components/reader_position.dart';
import 'components/reader_prefetch.dart';
import 'components/reader_wheel.dart';
import 'file_photo_view_screen.dart';
import '../configs/webtoon_scroll_mode.dart';
import '../backend/cloud_sync/cloud_sync_activity.dart';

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
    Key? key,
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
  }) : super(key: key);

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

class _ComicReaderScreenState extends State<ComicReaderScreen> {
  late final _ReaderProgressQueue _progress;
  late ReaderType _readerType;
  late ReaderDirection _readerDirection;
  late Future<ComicPagesResult> _resultFuture;
  late final Future<ReaderPosition?> _positionFuture;
  late int _startIndex;
  late bool _fullScreenOnInit;
  int _readerRevision = 0;
  bool _ownsSystemUi = true;
  FocusNode? _keyboardFocusNode;
  late final String _readerHost = host_config.host;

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

  Future<ComicPagesResult> _loadNextChapter() {
    if (!_hasNextChapter || host_config.host != _readerHost) {
      return Future.error(StateError('阅读入口属于原分流。'));
    }
    return methods.comicPages(widget.chapters[widget.chapterIndex + 1].id);
  }

  bool get _hasNextChapter =>
      widget.chapterIndex >= 0 &&
      widget.chapterIndex + 1 < widget.chapters.length;

  void _openChapter(
    int index,
    bool fullScreen, [
    Future<ComicPagesResult>? preloadedPages,
  ]) {
    if (!mounted || !_ownsSystemUi) return;
    final chapter = widget.chapters[index];
    final sameWork =
        widget.chapters.any((entry) => entry.id == widget.comic.id) &&
        widget.chapters.any((entry) => entry.id == chapter.id);
    _ownsSystemUi = false;
    try {
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(
          builder: (BuildContext context) {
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
                return reused ?? methods.comicPages(chapter.id);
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
      return await widget.loadResult();
    } catch (_) {
      if (mounted && _fullScreenOnInit) {
        _restoreSystemUi();
      }
      rethrow;
    }
  }

  void _restoreSystemUi() {
    if (_ownsSystemUi && _supportsSystemUiMode()) {
      SystemChrome.setEnabledSystemUIMode(
        SystemUiMode.manual,
        overlays: SystemUiOverlay.values,
      );
    }
  }

  void _reloadReader(int index, bool fullScreen) {
    if (!mounted) return;
    setState(() {
      _startIndex = index;
      _fullScreenOnInit = fullScreen;
      _readerType = currentReaderType;
      _readerDirection = currentReaderDirection;
      _readerRevision++;
    });
  }

  @override
  void initState() {
    CloudSyncActivity.enterReader();
    _startIndex = widget.initRank;
    _fullScreenOnInit = widget.fullScreenOnInit;
    _readerType = currentReaderType;
    _readerDirection = currentReaderDirection;
    // Read before the existing initial progress write; do not delay page loading.
    _positionFuture = _loadPosition();
    unawaited(loadReaderTrimEnabled());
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
    CloudSyncActivity.leaveReader();
    _keyboardFocusNode?.dispose();
    _keyboardFocusNode = null;
    _restoreSystemUi();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder(
      future: _resultFuture,
      builder:
          (BuildContext context, AsyncSnapshot<ComicPagesResult> snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              final initialPageNumber = _startIndex >= 0
                  ? _startIndex + 1
                  : null;
              return Scaffold(
                backgroundColor: Colors.black,
                appBar: _fullScreenOnInit
                    ? null
                    : AppBar(title: CcText(widget.comic.title)),
                body: buildReaderPageLoading(pageNumber: initialPageNumber),
              );
            }
            if (snapshot.hasError) {
              return Scaffold(
                appBar: AppBar(),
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
            final offline = isOfflineComicPages(widget.comic, pagesResult);
            Widget screen = Scaffold(
              backgroundColor: Colors.black,
              body: _ComicReader(
                key: ValueKey<int>(_readerRevision),
                comic: widget.comic,
                pagesResult: pagesResult,
                startIndex: _startIndex,
                positionFuture: _readerRevision == 0 ? _positionFuture : null,
                showAiButton: !offline,
                reload: _reloadReader,
                onNextChapter: _hasNextChapter
                    ? (fullScreen, pages) => _openChapter(
                        widget.chapterIndex + 1,
                        fullScreen,
                        pages,
                      )
                    : null,
                nextChapterLoader: _hasNextChapter ? _loadNextChapter : null,
                onCompletion: _completionEligible ? widget.onCompletion : null,
                completionWorkId: _completionEligible
                    ? widget.completionWorkId
                    : null,
                onProgress: _progress.enqueue,
                readerType: _readerType,
                readerDirection: _readerDirection,
                fullScreenOnInit: _fullScreenOnInit,
              ),
            );
            if (!offline) {
              screen = AiReaderScope(
                aid: widget.comic.id,
                translationAvailable: widget.translationAvailable,
                child: screen,
              );
            }
            return readerKeyboardHolder(screen, focusNode: _keyboardFocusNode);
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

void _onVolumeEvent(dynamic args) {
  _readerControllerEvent.broadcast(_ReaderControllerEventArgs("$args"));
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
    widget = RawKeyboardListener(
      focusNode: focusNode ?? FocusNode(),
      child: widget,
      autofocus: true,
      onKey: (event) {
        if (event is RawKeyDownEvent) {
          if (event.isKeyPressed(LogicalKeyboardKey.arrowUp)) {
            _readerControllerEvent.broadcast(_ReaderControllerEventArgs("UP"));
          }
          if (event.isKeyPressed(LogicalKeyboardKey.arrowDown)) {
            _readerControllerEvent.broadcast(
              _ReaderControllerEventArgs("DOWN"),
            );
          }
        }
      },
    );
  }
  return widget;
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

Event<_ReaderControllerEventArgs> _readerControllerEvent =
    Event<_ReaderControllerEventArgs>();

class _ReaderControllerEventArgs extends EventArgs {
  final String key;

  _ReaderControllerEventArgs(this.key);
}

class _ComicReader extends StatefulWidget {
  final ComicSimple comic;
  final ComicPagesResult pagesResult;
  final FutureOr Function(int, bool) reload;
  final void Function(
    bool fullScreen,
    Future<ComicPagesResult>? preloadedPages,
  )?
  onNextChapter;
  final VoidCallback? onCompletion;
  final int? completionWorkId;
  final ReaderNextChapterPagesLoader? nextChapterLoader;
  final ValueChanged<int> onProgress;
  final bool showAiButton;
  final int startIndex;
  final Future<ReaderPosition?>? positionFuture;
  final ReaderType readerType;
  final ReaderDirection readerDirection;
  final bool fullScreenOnInit;

  const _ComicReader({
    required this.comic,
    required this.pagesResult,
    required this.reload,
    required this.startIndex,
    this.positionFuture,
    required this.readerType,
    required this.readerDirection,
    required this.fullScreenOnInit,
    required this.onProgress,
    this.onNextChapter,
    this.onCompletion,
    this.completionWorkId,
    this.nextChapterLoader,
    this.showAiButton = false,
    Key? key,
  }) : super(key: key);

  @override
  // ignore: no_logic_in_create_state
  State<StatefulWidget> createState() {
    switch (readerType) {
      case ReaderType.webtoon:
        return _ComicReaderWebToonState();
      case ReaderType.gallery:
        return _ComicReaderGalleryState();
      case ReaderType.webToonFreeZoom:
        return _ListViewReaderState();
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
  Widget _buildViewer();

  _needJumpTo(int pageIndex, bool animation);

  bool _noAnimation() => noAnimation(mounted ? context : null);

  bool _wheelNoAnimation() => readerWheelNoAnimation() || _noAnimation();

  void _needScrollForward() {
    if (_current < widget.pagesResult.pages.length - 1) {
      _needJumpTo(_current + 1, !_noAnimation());
    }
  }

  void _needScrollBackward() {
    if (_current > 0) {
      _needJumpTo(_current - 1, !_noAnimation());
    }
  }

  late final bool _listVolume = volumeController;
  late bool _fullScreen;
  late int _current;
  late int _slider;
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
  Timer? _positionSettle;

  bool get _positionEligible => readerPositionModeEligible(
    readerType: widget.readerType,
    readerDirection: widget.readerDirection,
  );

  bool get _readerTrimEligible => _positionEligible;

  void _onReaderTrimChanged() {
    if (!mounted || !_readerTrimEligible) return;
    final enabled = readerTrimEnabled.value;
    if (enabled != _readerTrimEnabled) {
      setState(() => _readerTrimEnabled = enabled);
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
      final expected =
          frame.fit(viewport.width) * trueSize.height / trueSize.width;
      for (final item in items.itemPositions.value) {
        if (item.index != saved.page) continue;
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

  bool _onPositionScroll(ScrollNotification notification) {
    if (notification.depth != 0 || !_positionEligible) return false;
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
    zoomable.ItemPosition? leading;
    for (final item in positions) {
      if (item.index < 0 ||
          item.index >= sizes.length ||
          item.itemTrailingEdge <= 0 ||
          item.itemLeadingEdge >= 1) {
        continue;
      }
      if (leading == null || item.index < leading.index) leading = item;
    }
    if (leading == null || sizes[leading.index].value == null) return;
    final extent =
        (leading.itemTrailingEdge - leading.itemLeadingEdge) * viewport.height;
    final fraction = readerPositionFraction(
      leadingEdge: leading.itemLeadingEdge,
      viewportExtent: viewport.height,
      pageExtent: extent,
    );
    final position = ReaderPosition(
      chapterId: widget.comic.id,
      page: leading.index,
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
          onPointerSignal: (_) => _cancelPositionRestore(),
          child: child,
        ),
      );
  ModalRoute<dynamic>? _modalRoute;
  final ReaderPressZoomController _pressZoomController =
      ReaderPressZoomController();

  EdgeInsets _pressZoomVisibleInsets({bool reservesBottomBar = false}) {
    final mediaPadding = MediaQuery.paddingOf(context);
    if (_fullScreen) {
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
        ? math.max(mediaPadding.left, 35.0)
        : mediaPadding.left;
    final rightInset = currentReaderSliderPosition == ReaderSliderPosition.right
        ? math.max(mediaPadding.right, 35.0)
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
    final index = _current.clamp(0, pages.length - 1);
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
    if (len <= 0 || _current < 0 || _current >= len) {
      return null;
    }
    return _current + 1;
  }

  int? _leadingPageIndex(Iterable<zoomable.ItemPosition> positions) {
    final pageCount = widget.pagesResult.pages.length;
    int? minIndex;
    for (final pos in positions) {
      if (pos.index >= 0 && pos.index < pageCount) {
        if (minIndex == null || pos.index < minIndex) {
          minIndex = pos.index;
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

  Future _onFullScreenChange(bool fullScreen) async {
    if (!mounted) return;
    _pressZoomController.cancel(immediate: true);
    if (_supportsSystemUiMode()) {
      SystemChrome.setEnabledSystemUIMode(
        SystemUiMode.manual,
        overlays: fullScreen ? [] : SystemUiOverlay.values,
      );
    }
    setState(() {
      _fullScreen = fullScreen;
    });
  }

  void _onCurrentChange(int index, {int? pendingImageRequests}) {
    if (!mounted) return;
    final len = widget.pagesResult.pages.length;
    if (len <= 0) return;
    final clamped = index.clamp(0, len - 1);
    if (clamped != _current) {
      final now = DateTime.now();
      final previousAt = _lastPageChangeAt;
      final delta = clamped > _current ? 1.0 : -1.0;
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
      setState(() {
        _current = clamped;
        _slider = clamped;
      });
      widget.onProgress(clamped);
    }
  }

  @override
  void initState() {
    _prefetch = ReaderPrefetchController(networkPolicy: feedNetwork);
    _pageUrls = List<String>.unmodifiable(
      widget.pagesResult.pages.map((page) => page.url),
    );
    _fullScreen = widget.fullScreenOnInit;
    if (_fullScreen && _supportsSystemUiMode()) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual, overlays: []);
    }
    _current = _clampedStartIndex;
    _slider = _current;
    _readerControllerEvent.subscribe(_onPageControl);
    if (_listVolume) {
      addVolumeListen();
    }
    readerSideInsetListenable.addListener(_onSideInsetChanged);
    if (_readerTrimEligible) {
      _readerTrimEnabled = readerTrimEnabled.value;
      readerTrimEnabled.addListener(_onReaderTrimChanged);
    }
    super.initState();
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

  @override
  void dispose() {
    _positionSettle?.cancel();
    _positionSettle = null;
    _modalRoute = null;
    if (_prefetchRoute != null) routeObserver.unsubscribe(this);
    _prefetchRoute = null;
    _prefetch.dispose();
    readerSideInsetListenable.removeListener(_onSideInsetChanged);
    if (_readerTrimEligible) {
      readerTrimEnabled.removeListener(_onReaderTrimChanged);
    }
    _readerControllerEvent.unsubscribe(_onPageControl);
    if (_listVolume) {
      delVolumeListen();
    }
    super.dispose();
  }

  void _onPageControl(_ReaderControllerEventArgs? args) {
    if (!mounted || args == null || widget.pagesResult.pages.isEmpty) {
      return;
    }
    if (_modalRoute?.isCurrent == false) {
      return;
    }
    _pressZoomController.cancel(immediate: true);
    var event = args.key;
    final isWebToonReader =
        widget.readerType == ReaderType.webtoon ||
        widget.readerType == ReaderType.webToonFreeZoom;
    final step = widget.readerType == ReaderType.twoPageGallery ? 2 : 1;
    switch (event) {
      case "UP":
        if (isWebToonReader &&
            currentWebToonScrollMode == WebToonScrollMode.screen) {
          _needScrollBackward();
          break;
        }
        if (_current > 0) {
          var target = _current - step;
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
        if (_current < widget.pagesResult.pages.length - 1) {
          var target = _current + step;
          final max = widget.pagesResult.pages.length - 1;
          if (target > max) target = max;
          _needJumpTo(target, !_noAnimation());
        }
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        _buildControllerBody(),
        IgnorePointer(child: _buildFullScreenPageFloating()),
      ],
    );
  }

  Widget _buildControllerBody() {
    switch (currentReaderControllerType) {
      // 按钮
      case ReaderControllerType.controller:
        return Stack(
          children: [
            _buildViewer(),
            _buildBar(_buildFullScreenControllerStackItem()),
          ],
        );
      case ReaderControllerType.touchOnce:
        return Stack(
          children: [
            _buildTouchOnceControllerAction(_buildViewer()),
            _buildBar(Container()),
          ],
        );
      case ReaderControllerType.touchDouble:
        return Stack(
          children: [
            _buildTouchDoubleControllerAction(_buildViewer()),
            _buildBar(Container()),
          ],
        );
      case ReaderControllerType.touchDoubleOnceNext:
        return Stack(
          children: [
            _buildTouchDoubleOnceNextControllerAction(_buildViewer()),
            _buildBar(Container()),
          ],
        );
      case ReaderControllerType.threeArea:
        return Stack(
          children: [
            _buildViewer(),
            _buildBar(_buildThreeAreaControllerAction()),
          ],
        );
    }
  }

  Widget _buildFullScreenPageFloating() {
    if (!_fullScreen || !fullScreenShowPageNumber) {
      return Container();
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
        child: Container(
          margin: margin,
          padding: const EdgeInsets.only(left: 6, right: 6, top: 2, bottom: 2),
          decoration: BoxDecoration(
            color: const Color(0x66000000),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(
            "${_current + 1} / ${widget.pagesResult.pages.length}",
            style: const TextStyle(
              color: Colors.white,
              fontSize: 10,
              height: 1.1,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildFullScreenControllerStackItem() {
    if (!_fullScreen) {
      return Container();
    }
    if (currentReaderSliderPosition == ReaderSliderPosition.right) {
      return SafeArea(
        child: Align(
          alignment: Alignment.bottomRight,
          child: Material(
            color: Colors.transparent,
            child: Container(
              padding: const EdgeInsets.only(
                left: 10,
                right: 10,
                top: 4,
                bottom: 4,
              ),
              margin: const EdgeInsets.only(bottom: 10),
              decoration: const BoxDecoration(
                borderRadius: BorderRadius.only(
                  topLeft: Radius.circular(10),
                  bottomLeft: Radius.circular(10),
                ),
                color: Color(0x88000000),
              ),
              child: GestureDetector(
                onTap: () {
                  _onFullScreenChange(!_fullScreen);
                },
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
      );
    }
    return SafeArea(
      child: Align(
        alignment: Alignment.bottomLeft,
        child: Material(
          color: Colors.transparent,
          child: Container(
            padding: const EdgeInsets.only(
              left: 10,
              right: 10,
              top: 4,
              bottom: 4,
            ),
            margin: const EdgeInsets.only(bottom: 10),
            decoration: const BoxDecoration(
              borderRadius: BorderRadius.only(
                topRight: Radius.circular(10),
                bottomRight: Radius.circular(10),
              ),
              color: Color(0x88000000),
            ),
            child: GestureDetector(
              onTap: () {
                _onFullScreenChange(!_fullScreen);
              },
              child: Icon(
                _fullScreen ? Icons.fullscreen_exit : Icons.fullscreen_outlined,
                size: 30,
                color: Colors.white,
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
        _readerControllerEvent.broadcast(_ReaderControllerEventArgs("DOWN"));
      },
      onDoubleTap: () {
        _onFullScreenChange(!_fullScreen);
      },
      child: child,
    );
  }

  Widget _buildThreeAreaControllerAction() {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        var up = Expanded(
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTap: () {
              _readerControllerEvent.broadcast(
                _ReaderControllerEventArgs("UP"),
              );
            },
            child: Container(),
          ),
        );
        var down = Expanded(
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTap: () {
              _readerControllerEvent.broadcast(
                _ReaderControllerEventArgs("DOWN"),
              );
            },
            child: Container(),
          ),
        );
        var fullScreen = Expanded(
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTap: () => _onFullScreenChange(!_fullScreen),
            child: Container(),
          ),
        );
        late Widget child;
        switch (widget.readerDirection) {
          case ReaderDirection.topToBottom:
            child = Column(children: [up, fullScreen, down]);
            break;
          case ReaderDirection.leftToRight:
            child = Row(children: [up, fullScreen, down]);
            break;
          case ReaderDirection.rightToLeft:
            child = Row(children: [down, fullScreen, up]);
            break;
        }
        return SizedBox(
          width: constraints.maxWidth,
          height: constraints.maxHeight,
          child: child,
        );
      },
    );
  }

  Widget _buildBar(Widget child) {
    final isBottom = currentReaderSliderPosition == ReaderSliderPosition.bottom;
    final body = isBottom
        ? child
        : Stack(
            children: [
              child,
              if (currentReaderSliderPosition == ReaderSliderPosition.left)
                _buildSliderLeft()
              else
                _buildSliderRight(),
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

  List<Widget> _buildBottomChrome({required bool includeSlider}) {
    if (_fullScreen) {
      return const <Widget>[];
    }
    final pageCount = widget.pagesResult.pages.length;
    final currentPage = pageCount > 0 ? (_current + 1).clamp(1, pageCount) : 0;
    return <Widget>[
      Container(
        height: 45,
        color: const Color(0x88000000),
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            IconButton(
              icon: const Icon(Icons.fullscreen),
              tooltip: '全屏',
              color: Colors.white,
              onPressed: () {
                _onFullScreenChange(!_fullScreen);
              },
            ),
            if (includeSlider) ...[
              const SizedBox(width: 4),
              Expanded(child: _buildSliderBottom()),
            ] else
              const Spacer(),
            if (pageCount > 0) ...[
              const SizedBox(width: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 64),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerRight,
                  child: Text(
                    '$currentPage/$pageCount',
                    key: const ValueKey<String>('reader_bottom_page_indicator'),
                    maxLines: 1,
                    softWrap: false,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ),
            ],
            if (widget.onNextChapter != null) ...[
              const SizedBox(width: 4),
              Tooltip(
                message: '下一章',
                excludeFromSemantics: true,
                child: Semantics(
                  container: true,
                  button: true,
                  label: '下一章',
                  child: Material(
                    type: MaterialType.transparency,
                    child: InkWell(
                      key: const ValueKey<String>('reader_bottom_next_chapter'),
                      borderRadius: BorderRadius.circular(6),
                      onTap: _onNextOrClose,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          minWidth: 48,
                          maxWidth: 56,
                          minHeight: 45,
                          maxHeight: 45,
                        ),
                        child: const Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 2,
                          ),
                          child: ExcludeSemantics(
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.skip_next_outlined,
                                    color: Colors.white,
                                    size: 20,
                                  ),
                                  Text(
                                    '下一章',
                                    maxLines: 1,
                                    softWrap: false,
                                    style: TextStyle(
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
              ),
            ],
          ],
        ),
      ),
      Container(
        color: const Color(0x88000000),
        child: SafeArea(top: false, child: Container()),
      ),
    ];
  }

  Widget _buildAppBar() => _fullScreen
      ? Container()
      : AppBar(
          title: CcText(widget.comic.title),
          actions: [
            if (widget.showAiButton) const AiReaderButton(),
            IconButton(
              tooltip: '更多',
              onPressed: _onMoreSetting,
              icon: const Icon(Icons.more_horiz),
            ),
          ],
        );

  Widget _buildSliderBottom() {
    return Column(
      children: [
        Expanded(child: Container()),
        SizedBox(height: 25, child: _buildSliderWidget(Axis.horizontal)),
        Expanded(child: Container()),
      ],
    );
  }

  Widget _buildSliderLeft() => _fullScreen
      ? Container()
      : Align(
          alignment: Alignment.centerLeft,
          child: Material(
            color: Colors.transparent,
            child: Container(
              width: 35,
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
        );

  Widget _buildSliderRight() => _fullScreen
      ? Container()
      : Align(
          alignment: Alignment.centerRight,
          child: Material(
            color: Colors.transparent,
            child: Container(
              width: 35,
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
        );

  Widget _buildSliderWidget(Axis axis) {
    final maxIndex = widget.pagesResult.pages.length - 1;
    if (maxIndex <= 0) {
      return const SizedBox.shrink();
    }
    final sliderValue = _slider.clamp(0, maxIndex).toDouble();
    return FlutterSlider(
      axis: axis,
      values: [sliderValue],
      min: 0,
      max: maxIndex.toDouble(),
      onDragging: (handlerIndex, lowerValue, upperValue) {
        _slider = (lowerValue.toInt());
      },
      onDragCompleted: (handlerIndex, lowerValue, upperValue) {
        _slider = (lowerValue.toInt());
        if (_slider != _current) {
          _needJumpTo(_slider, false);
        }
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
  }

  //
  Future<void> _onMoreSetting() async {
    if (_settingsOpen) return;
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
    final openedType = widget.readerType;
    final pageOptions = _currentPageOptions();
    final pageSummary = pageOptions.isEmpty
        ? null
        : pageOptions.map((option) => option.label).join(' / ');
    var sheetPopped = false;
    final shouldPreview = await mbs.showMaterialModalBottomSheet<bool>(
      context: context,
      backgroundColor: const Color(0xAA000000),
      builder: (BuildContext sheetContext) {
        return SizedBox(
          height: MediaQuery.of(sheetContext).size.height * .45,
          child: _SettingPanel(
            currentPageSummary: pageSummary,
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
          ),
        );
      },
    );
    if (!mounted) return;
    if (shouldPreview == true) {
      if (openedDirection != currentReaderDirection ||
          openedType != currentReaderType) {
        widget.reload(_current, _fullScreen);
      }
      return;
    }
    if (openedDirection != currentReaderDirection ||
        openedType != currentReaderType) {
      widget.reload(_current, _fullScreen);
      return;
    }
    setState(() {});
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
    return 45;
  }

  bool _fullscreenController() {
    switch (currentReaderControllerType) {
      case ReaderControllerType.touchOnce:
        return false;
      case ReaderControllerType.controller:
        return false;
      case ReaderControllerType.touchDouble:
        return false;
      case ReaderControllerType.touchDoubleOnceNext:
        return false;
      case ReaderControllerType.threeArea:
        return true;
    }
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
        final index = (_current + direction).clamp(0, lastIndex);
        if (index == _current) return Future.value();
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

/// The image alone determines page extent. Only the compact notice is hit-testable;
/// the bounded, clipped overlay cannot consume unrelated page gestures.
class _ReaderAiPageOverlay extends StatelessWidget {
  final String url;
  final Widget child;
  final ReaderPressZoomController? pressZoomController;

  const _ReaderAiPageOverlay({
    required this.url,
    required this.child,
    this.pressZoomController,
  });

  @override
  Widget build(BuildContext context) => Stack(
    alignment: Alignment.center,
    clipBehavior: Clip.hardEdge,
    children: [
      child,
      Positioned(
        top: 4,
        right: 4,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360, maxHeight: 64),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.topRight,
            child: ReaderPressZoomExclude(
              controller: pressZoomController,
              child: AiPageFailureNotice(url: url),
            ),
          ),
        ),
      ),
    ],
  );
}

class _SettingPanel extends StatefulWidget {
  final String? currentPageSummary;
  final Future<bool> Function()? onPreviewCurrentImage;

  const _SettingPanel({this.currentPageSummary, this.onPreviewCurrentImage});

  @override
  State<StatefulWidget> createState() => _SettingPanelState();
}

class _SettingPanelState extends State<_SettingPanel> {
  bool _previewingCurrentImage = false;
  int? _draftScrollByScreenPercentage;
  int? _draftWheelEventsPerPage;
  int? _draftWheelStepPercent;
  double? _draftZoomMinScale;
  double? _draftZoomMaxScale;
  double? _draftZoomDoubleTapScale;
  double? _draftGestureSpeed;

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
    _flushPendingSliders();
    unawaited(commitReaderSideInsetPortrait().catchError((_) {}));
    unawaited(commitReaderSideInsetLandscape().catchError((_) {}));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final webtoonLike =
        currentReaderType == ReaderType.webtoon ||
        currentReaderType == ReaderType.webToonFreeZoom;
    final platform = Theme.of(context).platform;
    final showDesktopWheelSettings =
        platform != TargetPlatform.android && platform != TargetPlatform.iOS;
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
    return ListView(
      padding: const EdgeInsets.all(15),
      children: [
        if (widget.onPreviewCurrentImage != null) ...[
          Padding(
            padding: const EdgeInsets.only(left: 4, right: 4, bottom: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (widget.currentPageSummary != null)
                  Padding(
                    padding: const EdgeInsets.only(left: 4, bottom: 8),
                    child: Text(
                      '当前图片（${widget.currentPageSummary}）',
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 12,
                      ),
                    ),
                  ),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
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
                      padding: const EdgeInsets.symmetric(vertical: 10),
                    ),
                    icon: Icon(
                      _previewingCurrentImage
                          ? Icons.hourglass_top
                          : Icons.photo_outlined,
                      size: 18,
                    ),
                    label: Text(_previewingCurrentImage ? '正在准备预览…' : '预览当前图片'),
                  ),
                ),
              ],
            ),
          ),
          const Divider(color: Colors.white24),
        ],
        _chooseTile(
          icon: Icons.crop_sharp,
          title: "阅读方向",
          value: readerDirectionName(currentReaderDirection, context),
          onTap: () async {
            await chooseReaderDirection(context);
            if (mounted) setState(() {});
          },
        ),
        _chooseTile(
          icon: Icons.view_day_outlined,
          title: "阅读模式",
          subtitle: readerTypeDescription(currentReaderType, context),
          value: readerTypeName(currentReaderType, context),
          onTap: () async {
            await chooseReaderType(context);
            if (mounted) setState(() {});
          },
        ),
        const ReaderTrimSetting(),
        _chooseTile(
          icon: Icons.control_camera_outlined,
          title: "控制器",
          value: currentReaderControllerTypeName(),
          onTap: () async {
            await chooseReaderControllerType(context);
            if (mounted) setState(() {});
          },
        ),
        _chooseTile(
          icon: Icons.straighten_sharp,
          title: "进度条位置",
          value: currentReaderSliderPositionName,
          onTap: () async {
            await chooseReaderSliderPosition(context);
            if (mounted) setState(() {});
          },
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
        if (currentReaderType == ReaderType.twoPageGallery) ...[
          _chooseTile(
            icon: Icons.chrome_reader_mode,
            title: "双页方向",
            value: twoPageDirectionName(currentTwoPageDirection),
            onTap: () async {
              await chooseTwoPageDirection(context);
              if (mounted) setState(() {});
            },
          ),
          _chooseTile(
            icon: Icons.view_column_outlined,
            title: "双页排列",
            value: readerTwoPageDirectionName(currentReaderTwoPageDirection),
            onTap: () async {
              await chooseReaderTwoPageDirection(context);
              if (mounted) setState(() {});
            },
          ),
        ],
        if (webtoonLike) ...[
          const Divider(color: Colors.white24),
          _chooseTile(
            icon: Icons.swap_vert,
            title: "WebToon 滚动方式",
            value: webToonScrollModeName(currentWebToonScrollMode),
            onTap: () async {
              await chooseWebToonScrollMode(context);
              if (mounted) setState(() {});
            },
          ),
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
          if (showDesktopWheelSettings) ...[
            _chooseTile(
              icon: Icons.mouse,
              title: "滚轮翻页方式",
              value: readerWheelModeName(),
              onTap: () async {
                await chooseReaderWheelMode(context);
                if (mounted) setState(() {});
              },
            ),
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
          const Divider(color: Colors.white24),
          _chooseTile(
            icon: Icons.space_bar,
            title: "两侧留白方式",
            value: readerSideInsetModeName(),
            onTap: () async {
              await chooseReaderSideInsetMode(context);
              if (mounted) setState(() {});
            },
          ),
          _sliderTile(
            icon: Icons.stay_current_portrait,
            title: "竖屏留白",
            valueLabel: readerSideInsetValueLabel(readerSideInsetPortrait),
            min: 0,
            max: insetMax,
            divisions: insetDivisions,
            value: readerSideInsetPortrait.clamp(0, insetMax).toDouble(),
            onChanged: (value) {
              previewReaderSideInsetPortrait(value.roundToDouble());
              if (mounted) setState(() {});
            },
            onChangeEnd: (value) async {
              await commitReaderSideInsetPortrait(value.roundToDouble());
              if (mounted) setState(() {});
            },
          ),
          _sliderTile(
            icon: Icons.stay_current_landscape,
            title: "横屏留白",
            valueLabel: readerSideInsetValueLabel(readerSideInsetLandscape),
            min: 0,
            max: insetMax,
            divisions: insetDivisions,
            value: readerSideInsetLandscape.clamp(0, insetMax).toDouble(),
            onChanged: (value) {
              previewReaderSideInsetLandscape(value.roundToDouble());
              if (mounted) setState(() {});
            },
            onChangeEnd: (value) async {
              await commitReaderSideInsetLandscape(value.roundToDouble());
              if (mounted) setState(() {});
            },
          ),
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
    );
  }

  Widget _chooseTile({
    required IconData icon,
    required String title,
    String? subtitle,
    required String value,
    required FutureOr<void> Function() onTap,
  }) {
    return ListTile(
      leading: Icon(icon, color: Colors.white),
      title: Text(title, style: const TextStyle(color: Colors.white)),
      subtitle: subtitle == null
          ? null
          : Text(
              subtitle,
              style: const TextStyle(color: Colors.white60, fontSize: 12),
            ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 150),
            child: Text(
              value,
              textAlign: TextAlign.right,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white70),
            ),
          ),
          const SizedBox(width: 4),
          const Icon(Icons.chevron_right, color: Colors.white70),
        ],
      ),
      onTap: () async => await onTap(),
    );
  }

  Widget _switchTile({
    required IconData icon,
    required String title,
    required bool value,
    required FutureOr<void> Function(bool) onChanged,
  }) {
    return ListTile(
      leading: Icon(icon, color: Colors.white),
      title: Text(title, style: const TextStyle(color: Colors.white)),
      trailing: Switch(
        value: value,
        onChanged: (v) async => await onChanged(v),
        activeThumbColor: Theme.of(context).colorScheme.secondary,
      ),
    );
  }

  Widget _sliderTile({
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

class _ComicReaderWebToonState extends _ComicReaderState {
  var _controllerTime = DateTime.now().millisecondsSinceEpoch + 400;
  late final List<ValueNotifier<Size?>> _trueSizeNotifiers;
  late final zoomable.ItemScrollController _itemScrollController;
  late final zoomable.ItemPositionsListener _itemPositionsListener;
  late final zoomable.ScrollOffsetController _scrollOffsetController;
  late final zoomable.ScrollOffsetListener _scrollOffsetListener;
  StreamSubscription<double>? _scrollOffsetSubscription;
  late final ReaderWheel _wheel;

  @override
  void initState() {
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
      lastIndex: math.max(0, widget.pagesResult.pages.length - 1),
    );
    super.initState();
  }

  @override
  void dispose() {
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
    _cancelPositionRestore();
    if (!_itemScrollController.isAttached || widget.pagesResult.pages.isEmpty) {
      return;
    }
    final target = index.clamp(0, widget.pagesResult.pages.length - 1);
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
      decoration: const BoxDecoration(color: Colors.black),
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
        final horizontalMaxHeight =
            constraints.maxHeight -
            super._appBarHeight() -
            (super._fullScreen
                ? super._appBarHeight()
                : super._bottomBarHeight());
        return _positionNotifications(
          zoomable.ZoomablePositionedList.builder(
            enableZoom: false,
            onPointerScroll: _wheel.onScroll,
            gestureSpeed: currentGestureSpeed,
            dragRegionLock: dragRegionLock,
            scrollOffsetController: _scrollOffsetController,
            scrollOffsetListener: _scrollOffsetListener,
            initialScrollIndex: _clampedStartIndex,
            scrollDirection: vertical ? Axis.vertical : Axis.horizontal,
            reverse: widget.readerDirection == ReaderDirection.rightToLeft,
            padding: EdgeInsets.only(
              // 不管全屏与否, 滚动方向如何, 顶部永远保持间距
              top: super._appBarHeight(),
              bottom: vertical
                  ? 130 // 纵向滚动 底部永远都是130的空白
                  : ( // 横向滚动
                    super._fullScreen
                        ? super
                              ._appBarHeight() // 全屏时底部和顶部到屏幕边框距离一样保持美观
                        : super._bottomBarHeight()),
              // 非全屏时, 顶部去掉顶部BAR的高度, 底部去掉底部BAR的高度, 形成看似填充的效果
            ),
            itemScrollController: _itemScrollController,
            itemPositionsListener: _itemPositionsListener,
            itemCount: widget.pagesResult.pages.length + 1,
            itemBuilder: (BuildContext context, int index) {
              if (widget.pagesResult.pages.length == index) {
                return _buildNextEp();
              }
              final sizeNotifier = _trueSizeNotifiers[index];
              final pageUrl = widget.pagesResult.pages[index].url;
              return frame.place(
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
                    return _ReaderAiPageOverlay(
                      url: pageUrl,
                      pressZoomController: _pressZoomController,
                      child: ComicImage(
                        url: pageUrl,
                        trimReaderMargins:
                            vertical &&
                            _readerTrimEnabled &&
                            !isOfflineDownloadUrl(pageUrl) &&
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
                      ),
                    );
                  },
                ),
              );
            },
          ),
        );
      },
    );
  }

  Widget _buildNextEp() {
    if (super._fullscreenController()) {
      return Container();
    }
    return ReaderPressZoomExclude(
      controller: _pressZoomController,
      child: Container(
        color: Colors.transparent,
        padding: const EdgeInsets.all(20),
        child: MaterialButton(
          onPressed: super._onNextOrClose,
          textColor: Colors.white,
          child: Container(
            padding: const EdgeInsets.only(top: 40, bottom: 40),
            child: Text(super._nextEpText),
          ),
        ),
      ),
    );
  }
}

class _ComicReaderGalleryState extends _ComicReaderState {
  late PageController _pageController;
  late PhotoViewGallery _gallery;
  late final ReaderWheel _wheel;
  PhotoViewScaleState _wheelScale = PhotoViewScaleState.initial;

  bool get _wheelPageEnabled =>
      _wheelScale == PhotoViewScaleState.initial ||
      _wheelScale == PhotoViewScaleState.zoomedOut;

  bool get _disableGalleryGestures =>
      currentReaderControllerType == ReaderControllerType.touchDouble ||
      currentReaderControllerType == ReaderControllerType.touchDoubleOnceNext;

  @override
  void initState() {
    _pageController = PageController(initialPage: _clampedStartIndex);
    _wheel = _newPageWheel(_wheelTurn);
    super.initState();
  }

  int? _galleryStamp;

  Widget _syncedGallery() {
    final stamp = Object.hash(
      readerSideInsetListenable.value,
      currentReaderControllerType,
      readerZoomMaxScale,
    );
    if (_galleryStamp != stamp) {
      _galleryStamp = stamp;
      _gallery = _createGallery();
    }
    return _gallery;
  }

  PhotoViewGallery _createGallery() {
    final maxZoom = math.max(4.0, readerZoomMaxScale);
    return PhotoViewGallery.builder(
      scrollDirection: widget.readerDirection == ReaderDirection.topToBottom
          ? Axis.vertical
          : Axis.horizontal,
      reverse: widget.readerDirection == ReaderDirection.rightToLeft,
      backgroundDecoration: const BoxDecoration(color: Colors.black),
      loadingBuilder: (context, event) => LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          return buildReaderPageLoading(
            width: constraints.maxWidth,
            height: constraints.maxHeight,
            pageNumber: _currentPageNumberOrNull(),
          );
        },
      ),
      pageController: _pageController,
      onPageChanged: _onGalleryPageChange,
      scaleStateChangedCallback: (state) => _wheelScale = state,
      itemCount: widget.pagesResult.pages.length,
      allowImplicitScrolling: true,
      builder: (BuildContext context, int index) {
        final vertical = widget.readerDirection == ReaderDirection.topToBottom;
        final pageUrl = widget.pagesResult.pages[index].url;
        return PhotoViewGalleryPageOptions.customChild(
          initialScale: PhotoViewComputedScale.contained,
          minScale: PhotoViewComputedScale.contained,
          maxScale: PhotoViewComputedScale.contained * maxZoom,
          disableGestures: _disableGalleryGestures,
          child: readerMouseWheel(
            enabled: () => _wheelPageEnabled,
            onScroll: _wheel.onScroll,
            child: LayoutBuilder(
              builder: (BuildContext context, BoxConstraints constraints) {
                return Padding(
                  padding: readerSidePaddingOf(
                    context,
                    constraints,
                    verticalReader: vertical,
                  ),
                  child: _ReaderGalleryPageImage(
                    url: pageUrl,
                    pageNumber: index + 1,
                    pressZoomController: _pressZoomController,
                  ),
                );
              },
            ),
          ),
        );
      },
    );
  }

  Future<void> _wheelTurn(int direction) {
    if (!_pageController.hasClients) return Future.value();
    final current = _pageController.page?.round() ?? _current;
    final last = widget.pagesResult.pages.length - 1;
    if (last < 0) return Future.value();
    final index = (current + direction).clamp(0, last);
    if (index == current) return Future.value();
    if (_wheelNoAnimation()) {
      _pageController.jumpToPage(index);
      return Future.value();
    }
    return _pageController.animateToPage(
      index,
      duration: const Duration(milliseconds: 400),
      curve: Curves.ease,
    );
  }

  @override
  void dispose() {
    _wheel.dispose();
    _pageController.dispose();
    super.dispose();
  }

  @override
  Widget _buildViewer() {
    return Column(
      children: [
        Container(height: _fullScreen ? 0 : super._appBarHeight()),
        Expanded(
          child: Stack(
            children: [
              _wrapPressZoom(_syncedGallery(), reservesBottomBar: true),
              _buildNextEpController(),
            ],
          ),
        ),
        Container(height: _fullScreen ? 0 : super._bottomBarHeight()),
      ],
    );
  }

  @override
  _needJumpTo(int pageIndex, bool animation) {
    if (!_pageController.hasClients || widget.pagesResult.pages.isEmpty) {
      return;
    }
    final target = pageIndex.clamp(0, widget.pagesResult.pages.length - 1);
    if (!_noAnimation() && animation) {
      _pageController.animateToPage(
        target,
        duration: const Duration(milliseconds: 400),
        curve: Curves.ease,
      );
    } else {
      _pageController.jumpToPage(target);
    }
  }

  void _onGalleryPageChange(int to) {
    _wheelScale = PhotoViewScaleState.initial;
    super._onCurrentChange(to);
  }

  Widget _buildNextEpController() {
    if (super._fullscreenController()) {
      return Container();
    }
    if (_current < widget.pagesResult.pages.length - 1) return Container();
    return Align(
      alignment: Alignment.bottomRight,
      child: Material(
        color: Colors.transparent,
        child: Container(
          margin: const EdgeInsets.only(bottom: 10),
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
          child: GestureDetector(
            onTap: super._onNextOrClose,
            child: Text(
              super._nextEpText,
              style: const TextStyle(color: Colors.white),
            ),
          ),
        ),
      ),
    );
  }
}

class _ListViewReaderState extends _ComicReaderState
    with SingleTickerProviderStateMixin {
  late final List<ValueNotifier<Size?>> _trueSizeNotifiers;
  var _controllerTime = DateTime.now().millisecondsSinceEpoch + 400;
  late final zoomable.ItemScrollController _itemScrollController;
  late final zoomable.ItemPositionsListener _itemPositionsListener;
  late final zoomable.ScrollOffsetController _scrollOffsetController;
  late final zoomable.ScrollOffsetListener _scrollOffsetListener;
  StreamSubscription<double>? _scrollOffsetSubscription;
  late final ReaderWheel _wheel;

  @override
  void initState() {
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
      lastIndex: math.max(0, widget.pagesResult.pages.length - 1),
    );
    super.initState();
  }

  @override
  void dispose() {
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
  void _needJumpTo(int index, bool animation) {
    _cancelPositionRestore();
    if (!_itemScrollController.isAttached || widget.pagesResult.pages.isEmpty) {
      return;
    }
    final target = index.clamp(0, widget.pagesResult.pages.length - 1);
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

  double _screenStepSize() {
    if (widget.readerDirection == ReaderDirection.topToBottom) {
      return MediaQuery.sizeOf(context).height * readerScrollByScreenPercentage;
    }
    return MediaQuery.sizeOf(context).width * readerScrollByScreenPercentage;
  }

  @override
  void _needScrollForward() {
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

  void _onListCurrentChange() {
    if (!mounted) return;
    final positions = _itemPositionsListener.itemPositions.value;
    final to = _leadingPageIndex(positions);
    if (to != null) {
      super._onCurrentChange(to);
    }
  }

  @override
  Widget _buildViewer() {
    return Container(
      decoration: const BoxDecoration(color: Colors.black),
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
        final horizontalMaxHeight =
            constraints.maxHeight -
            super._appBarHeight() -
            (super._fullScreen
                ? super._appBarHeight()
                : super._bottomBarHeight());
        return _positionNotifications(
          zoomable.ZoomablePositionedList.builder(
            enableZoom: true,
            onPointerScroll: _wheel.onScroll,
            gestureSpeed: currentGestureSpeed,
            dragRegionLock: dragRegionLock,
            minScale: readerZoomMinScale,
            maxScale: readerZoomMaxScale,
            doubleTapScale: readerZoomDoubleTapScale,
            doubleTapAnimationDuration: _noAnimation()
                ? Duration.zero
                : const Duration(milliseconds: 200),
            enableDoubleTapZoom:
                currentReaderControllerType !=
                    ReaderControllerType.touchDouble &&
                currentReaderControllerType !=
                    ReaderControllerType.touchDoubleOnceNext,
            scrollOffsetController: _scrollOffsetController,
            scrollOffsetListener: _scrollOffsetListener,
            initialScrollIndex: _clampedStartIndex,
            scrollDirection: vertical ? Axis.vertical : Axis.horizontal,
            reverse: widget.readerDirection == ReaderDirection.rightToLeft,
            padding: EdgeInsets.only(
              // 不管全屏与否, 滚动方向如何, 顶部永远保持间距
              top: super._appBarHeight(),
              bottom: vertical
                  ? 130 // 纵向滚动 底部永远都是130的空白
                  : ( // 横向滚动
                    super._fullScreen
                        ? super
                              ._appBarHeight() // 全屏时底部和顶部到屏幕边框距离一样保持美观
                        : super._bottomBarHeight()),
              // 非全屏时, 顶部去掉顶部BAR的高度, 底部去掉底部BAR的高度, 形成看似填充的效果
            ),
            itemScrollController: _itemScrollController,
            itemPositionsListener: _itemPositionsListener,
            itemCount: widget.pagesResult.pages.length + 1,
            itemBuilder: (BuildContext context, int index) {
              if (widget.pagesResult.pages.length == index) {
                return _buildNextEp();
              }
              final sizeNotifier = _trueSizeNotifiers[index];
              final pageUrl = widget.pagesResult.pages[index].url;
              return frame.place(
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
                    return _ReaderAiPageOverlay(
                      url: pageUrl,
                      pressZoomController: _pressZoomController,
                      child: ComicImage(
                        url: pageUrl,
                        trimReaderMargins:
                            vertical &&
                            _readerTrimEnabled &&
                            !isOfflineDownloadUrl(pageUrl) &&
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
                      ),
                    );
                  },
                ),
              );
            },
          ),
        );
      },
    );
  }

  Widget _buildNextEp() {
    if (super._fullscreenController()) {
      return Container();
    }
    return ReaderPressZoomExclude(
      controller: _pressZoomController,
      child: Container(
        padding: const EdgeInsets.all(20),
        child: MaterialButton(
          onPressed: super._onNextOrClose,
          textColor: Colors.white,
          child: Container(
            padding: const EdgeInsets.only(top: 40, bottom: 40),
            child: Text(super._nextEpText),
          ),
        ),
      ),
    );
  }
}

class _ComicReaderTwoPageGalleryState extends _ComicReaderState {
  late PageController _pageController;
  late PhotoViewGallery _gallery;
  late final int _spreadCount;
  late final ReaderWheel _wheel;
  PhotoViewScaleState _wheelScale = PhotoViewScaleState.initial;

  bool get _wheelPageEnabled =>
      _wheelScale == PhotoViewScaleState.initial ||
      _wheelScale == PhotoViewScaleState.zoomedOut;

  bool get _disableGalleryGestures =>
      currentReaderControllerType == ReaderControllerType.touchDouble ||
      currentReaderControllerType == ReaderControllerType.touchDoubleOnceNext;

  @override
  void initState() {
    _spreadCount = (widget.pagesResult.pages.length + 1) ~/ 2;
    final initialSpread = _spreadCount > 0
        ? (_clampedStartIndex ~/ 2).clamp(0, _spreadCount - 1)
        : 0;
    _pageController = PageController(initialPage: initialSpread);
    _wheel = _newPageWheel(_wheelTurn);
    super.initState();
  }

  int? _galleryStamp;

  Widget _syncedGallery() {
    final stamp = Object.hash(
      readerSideInsetListenable.value,
      currentReaderControllerType,
      currentTwoPageDirection,
      currentReaderTwoPageDirection,
      readerZoomMaxScale,
    );
    if (_galleryStamp != stamp) {
      _galleryStamp = stamp;
      _gallery = _createGallery();
    }
    return _gallery;
  }

  PhotoViewGallery _createGallery() {
    final maxZoom = math.max(4.0, readerZoomMaxScale);
    return PhotoViewGallery.builder(
      scrollDirection: widget.readerDirection == ReaderDirection.topToBottom
          ? Axis.vertical
          : Axis.horizontal,
      reverse: widget.readerDirection == ReaderDirection.rightToLeft,
      backgroundDecoration: const BoxDecoration(color: Colors.black),
      loadingBuilder: (context, event) => LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          return buildReaderPageLoading(
            width: constraints.maxWidth,
            height: constraints.maxHeight,
            pageNumber: null,
          );
        },
      ),
      pageController: _pageController,
      onPageChanged: _onGalleryPageChange,
      scaleStateChangedCallback: (state) => _wheelScale = state,
      itemCount: _spreadCount,
      allowImplicitScrolling: true,
      builder: (BuildContext context, int spreadIndex) {
        final leftIndex = spreadIndex * 2;
        final rightIndex = leftIndex + 1;

        Widget left = _buildPageImage(leftIndex);
        Widget right = rightIndex < widget.pagesResult.pages.length
            ? _buildPageImage(rightIndex)
            : const SizedBox.shrink();

        if (currentTwoPageDirection == TwoPageDirection.rightToLeft) {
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

        return PhotoViewGalleryPageOptions.customChild(
          initialScale: PhotoViewComputedScale.contained,
          minScale: PhotoViewComputedScale.contained,
          maxScale: PhotoViewComputedScale.contained * maxZoom,
          disableGestures: _disableGalleryGestures,
          filterQuality: FilterQuality.high,
          child: readerMouseWheel(
            enabled: () => _wheelPageEnabled,
            onScroll: _wheel.onScroll,
            child: LayoutBuilder(
              builder: (BuildContext context, BoxConstraints constraints) {
                final w = constraints.hasBoundedWidth
                    ? constraints.maxWidth
                    : MediaQuery.of(context).size.width;
                final h = constraints.hasBoundedHeight
                    ? constraints.maxHeight
                    : MediaQuery.of(context).size.height;
                final vertical =
                    widget.readerDirection == ReaderDirection.topToBottom;
                final frame = readerSideFrame(
                  verticalReader: vertical,
                  viewport: Size(w, h),
                );
                final contentW = vertical ? frame.fit(w) : w;
                final contentH = vertical ? h : frame.fit(h);
                return SizedBox(
                  width: w,
                  height: h,
                  child: Align(
                    alignment: Alignment.center,
                    child: SizedBox(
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
                            child: Align(
                              alignment: rightAlignment,
                              child: right,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        );
      },
    );
  }

  Future<void> _wheelTurn(int direction) {
    if (!_pageController.hasClients) return Future.value();
    final current = _pageController.page?.round() ?? (widget.startIndex ~/ 2);
    final last = _spreadCount - 1;
    if (last < 0) return Future.value();
    final index = (current + direction).clamp(0, last);
    if (index == current) return Future.value();
    if (_wheelNoAnimation()) {
      _pageController.jumpToPage(index);
      return Future.value();
    }
    return _pageController.animateToPage(
      index,
      duration: const Duration(milliseconds: 400),
      curve: Curves.ease,
    );
  }

  Widget _buildPageImage(int index) {
    if (index < 0 || index >= widget.pagesResult.pages.length) {
      return const SizedBox.shrink();
    }
    final pageUrl = widget.pagesResult.pages[index].url;
    return _ReaderGalleryPageImage(
      url: pageUrl,
      pageNumber: index + 1,
      pressZoomController: _pressZoomController,
    );
  }

  @override
  List<_ReaderPageOption> _currentPageOptions() {
    final pages = widget.pagesResult.pages;
    if (pages.isEmpty) return const <_ReaderPageOption>[];
    final spreadIndex = _pageController.hasClients
        ? (_pageController.page?.round() ?? (_current ~/ 2))
        : (_current ~/ 2);
    final clampedSpread = spreadIndex
        .clamp(0, math.max(0, _spreadCount - 1))
        .toInt();
    final firstIndex = clampedSpread * 2;
    final secondIndex = firstIndex + 1;
    if (firstIndex >= pages.length) {
      return const <_ReaderPageOption>[];
    }
    if (secondIndex >= pages.length) {
      return <_ReaderPageOption>[
        _ReaderPageOption(
          pageIndex: firstIndex,
          url: pages[firstIndex].url,
          label: '第 ${firstIndex + 1} 页',
        ),
      ];
    }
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
  void dispose() {
    _wheel.dispose();
    _pageController.dispose();
    super.dispose();
  }

  @override
  Widget _buildViewer() {
    return Column(
      children: [
        Container(height: _fullScreen ? 0 : super._appBarHeight()),
        Expanded(
          child: Stack(
            children: [
              _wrapPressZoom(_syncedGallery(), reservesBottomBar: true),
              _buildNextEpController(),
            ],
          ),
        ),
        Container(height: _fullScreen ? 0 : super._bottomBarHeight()),
      ],
    );
  }

  @override
  _needJumpTo(int pageIndex, bool animation) {
    if (!_pageController.hasClients || _spreadCount <= 0) {
      return;
    }
    final target = (pageIndex ~/ 2).clamp(0, _spreadCount - 1);
    final currentSpread = _pageController.page?.round() ?? (_current ~/ 2);
    if (target == currentSpread) {
      final canonicalIndex = target * 2;
      if (_slider != canonicalIndex && mounted) {
        setState(() {
          _slider = canonicalIndex;
        });
      }
      return;
    }
    if (!_noAnimation() && animation) {
      _pageController.animateToPage(
        target,
        duration: const Duration(milliseconds: 400),
        curve: Curves.ease,
      );
    } else {
      _pageController.jumpToPage(target);
    }
  }

  void _onGalleryPageChange(int spreadIndex) {
    _wheelScale = PhotoViewScaleState.initial;
    super._onCurrentChange(spreadIndex * 2);
  }

  Widget _buildNextEpController() {
    if (super._fullscreenController()) {
      return Container();
    }
    if (_current < widget.pagesResult.pages.length - 2) return Container();
    return Align(
      alignment: Alignment.bottomRight,
      child: Material(
        color: Colors.transparent,
        child: Container(
          margin: const EdgeInsets.only(bottom: 10),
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
          child: GestureDetector(
            onTap: super._onNextOrClose,
            child: Text(
              super._nextEpText,
              style: const TextStyle(color: Colors.white),
            ),
          ),
        ),
      ),
    );
  }
}

class _ReaderGalleryPageImage extends StatefulWidget {
  final String url;
  final int pageNumber;
  final ReaderPressZoomController? pressZoomController;

  const _ReaderGalleryPageImage({
    required this.url,
    required this.pageNumber,
    this.pressZoomController,
  });

  @override
  State<_ReaderGalleryPageImage> createState() =>
      _ReaderGalleryPageImageState();
}

class _ReaderGalleryPageImageState extends State<_ReaderGalleryPageImage> {
  final ImageAutoRetryScheduler _autoRetry = ImageAutoRetryScheduler();
  int _reloadToken = 0;

  @override
  void didUpdateWidget(covariant _ReaderGalleryPageImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url) {
      _autoRetry.reset();
      _reloadToken = 0;
    }
  }

  @override
  void dispose() {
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
  }

  @override
  Widget build(BuildContext context) {
    final provider = comicPageImageProvider(
      context,
      url: widget.url,
      upscale: true,
    );
    final attemptToken = _reloadToken;
    return _ReaderAiPageOverlay(
      url: widget.url,
      pressZoomController: widget.pressZoomController,
      child: KeyedSubtree(
        key: ValueKey<int>(_reloadToken),
        child: Image(
          image: provider,
          gaplessPlayback: true,
          fit: BoxFit.contain,
          filterQuality: FilterQuality.high,
          frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
            if (wasSynchronouslyLoaded || frame != null) {
              _autoRetry.reset();
              return child;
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
        ),
      ),
    );
  }
}
