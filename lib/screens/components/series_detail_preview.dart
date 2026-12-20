import 'dart:async';

import 'package:flutter/foundation.dart'
    show ValueListenable, visibleForTesting;
import 'package:flutter/material.dart';
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/basic/commons.dart' show defaultToast;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/screens/components/detail_preview.dart';

const seriesDetailPreviewRetryButtonKey = Key(
  'SERIES_DETAIL_PREVIEW_RETRY_BUTTON',
);

typedef SeriesDetailPreviewDetailLoader =
    Future<site.ComicDetailResult> Function(int chapterId);
typedef SeriesDetailPreviewPagesLoader =
    Future<ComicPagesResult> Function(int chapterId);

/// Loads lightweight first-chapter preview metadata once after the detail cover
/// settles, then delegates rendering and bounded fallback to [DetailPreview].
class SeriesDetailPreview extends StatefulWidget {
  final int chapterId;
  final ValueListenable<bool> coverSettled;
  final bool enabled;
  final void Function(ComicPagesResult pages, int index) onOpen;
  final SeriesDetailPreviewDetailLoader? loadChapterDetailForTest;
  final SeriesDetailPreviewPagesLoader? loadChapterPagesForTest;
  final DetailPreviewImageLoader? imageLoaderForTest;
  final VoidCallback? onViewportCheckForTest;
  final ValueChanged<String>? onFeedbackForTest;

  const SeriesDetailPreview({
    super.key,
    required this.chapterId,
    required this.coverSettled,
    required this.enabled,
    required this.onOpen,
    @visibleForTesting this.loadChapterDetailForTest,
    @visibleForTesting this.loadChapterPagesForTest,
    @visibleForTesting this.imageLoaderForTest,
    @visibleForTesting this.onViewportCheckForTest,
    @visibleForTesting this.onFeedbackForTest,
  });

  @override
  State<SeriesDetailPreview> createState() => _SeriesDetailPreviewState();
}

enum _MetadataState { idle, loading, ready, empty, failed }

class _SeriesDetailPreviewState extends State<SeriesDetailPreview> {
  _MetadataState _state = _MetadataState.idle;
  site.ComicPreviewResult? _preview;
  int _previewVersion = 0;
  String? _originHost;
  bool _wasHostCurrent = true;
  ModalRoute<dynamic>? _modalRoute;
  bool _routeCurrent = true;
  bool _tickerEnabled = true;
  bool _offstage = false;
  bool _metadataScheduled = false;
  bool _userTriggeredRetry = false;
  bool _openingPreview = false;
  int _metadataGeneration = 0;
  int _openGeneration = 0;

  bool get _hasValidChapterId => widget.chapterId > 0;

  String? _currentHostOrNull() {
    try {
      return host_config.host;
    } catch (_) {
      return null;
    }
  }

  bool get _isHostCurrent {
    final current = _currentHostOrNull();
    return _originHost == null ? current == null : current == _originHost;
  }

  /// Opaque routes above this one disable [TickerMode]; transient dialogs do
  /// not, so a non-current route alone is not enough to discard work.
  bool get _isHidden => _offstage || !_tickerEnabled;

  bool get _isRouteCurrentNow =>
      mounted && _routeCurrent && (_modalRoute?.isCurrent ?? true);

  bool get _isInteractive =>
      widget.enabled &&
      _isHostCurrent &&
      _isRouteCurrentNow &&
      _tickerEnabled &&
      !_offstage;

  bool get _canStartMetadataLoad =>
      _hasValidChapterId && _isInteractive && widget.coverSettled.value;

  bool _canAcceptMetadata(int generation, int chapterId) =>
      mounted &&
      generation == _metadataGeneration &&
      chapterId == widget.chapterId &&
      widget.enabled &&
      _isHostCurrent &&
      !_isHidden;

  bool _isInsideOffstage() {
    var hidden = false;
    context.visitAncestorElements((element) {
      final ancestor = element.widget;
      if (ancestor is Offstage && ancestor.offstage) {
        hidden = true;
        return false;
      }
      return true;
    });
    return hidden;
  }

  @override
  void initState() {
    super.initState();
    _originHost = _currentHostOrNull();
    widget.coverSettled.addListener(_onCoverSettledChanged);
    host_config.hostEvent.subscribe(_onHostChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _modalRoute = ModalRoute.of(context);
    _routeCurrent = ModalRoute.isCurrentOf(context) ?? true;
    _tickerEnabled = TickerMode.of(context);
    _offstage = _isInsideOffstage();
    _handleActivationChange(fromBuildPhase: true);
  }

  @override
  void didUpdateWidget(covariant SeriesDetailPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.coverSettled, widget.coverSettled)) {
      oldWidget.coverSettled.removeListener(_onCoverSettledChanged);
      widget.coverSettled.addListener(_onCoverSettledChanged);
    }
    if (oldWidget.chapterId != widget.chapterId) {
      _invalidateInFlight();
      _previewVersion++;
      _state = _MetadataState.idle;
      _preview = null;
      _originHost = _currentHostOrNull();
      _wasHostCurrent = true;
    } else if (oldWidget.enabled != widget.enabled) {
      if (!widget.enabled) {
        _invalidateInFlight();
      } else if (_state == _MetadataState.idle) {
        _originHost = _currentHostOrNull();
        _wasHostCurrent = true;
      }
    }
    _offstage = _isInsideOffstage();
    _handleActivationChange(fromBuildPhase: true);
  }

  @override
  void dispose() {
    _metadataGeneration++;
    _openGeneration++;
    _openingPreview = false;
    _modalRoute = null;
    widget.coverSettled.removeListener(_onCoverSettledChanged);
    host_config.hostEvent.unsubscribe(_onHostChanged);
    super.dispose();
  }

  void _invalidateInFlight() {
    _metadataGeneration++;
    _openGeneration++;
    _openingPreview = false;
    _metadataScheduled = false;
    if (_state == _MetadataState.loading) {
      _state = _MetadataState.idle;
      _userTriggeredRetry = false;
    }
  }

  void _onCoverSettledChanged() {
    _handleActivationChange(fromBuildPhase: false);
  }

  void _onHostChanged(Object? _) {
    if (!mounted) return;
    final currentMatch = _isHostCurrent;
    if (currentMatch == _wasHostCurrent) return;
    _wasHostCurrent = currentMatch;
    if (!currentMatch) {
      _invalidateInFlight();
      if (_routeCurrent) setState(() {});
      return;
    }
    if (_routeCurrent) setState(() {});
    _handleActivationChange(fromBuildPhase: false);
  }

  void _handleActivationChange({required bool fromBuildPhase}) {
    if (_isHidden) {
      if (_state == _MetadataState.loading || _openingPreview) {
        _invalidateInFlight();
      }
      return;
    }
    if (!_isInteractive && _openingPreview) {
      _openGeneration++;
      _openingPreview = false;
    }
    if (!fromBuildPhase && _state == _MetadataState.failed && mounted) {
      setState(() {});
    }
    if (_state == _MetadataState.idle && _canStartMetadataLoad) {
      _scheduleMetadataCheck();
    }
  }

  void _scheduleMetadataCheck() {
    if (_metadataScheduled || !mounted || _state != _MetadataState.idle) return;
    if (!_canStartMetadataLoad) return;
    _metadataScheduled = true;
    final binding = WidgetsBinding.instance;
    binding.addPostFrameCallback((_) {
      _metadataScheduled = false;
      if (!mounted || _state != _MetadataState.idle) return;
      if (!_canStartMetadataLoad) return;
      unawaited(_loadMetadata(userTriggered: false));
    });
    binding.ensureVisualUpdate();
  }

  site.ComicPreviewResult? _extractSafePreview(
    site.ComicDetailResult detail,
    int chapterId,
  ) {
    if (detail.chapters.comics.isNotEmpty) return null;
    final preview = detail.preview;
    if (preview != null) {
      if (preview.isSeries ||
          preview.chapterCount > 0 ||
          preview.comicId != chapterId) {
        return null;
      }
      return preview;
    }
    return site.ComicPreviewResult(
      comicId: chapterId,
      thumbnails: const <site.ComicPreviewThumbnail>[],
    );
  }

  void _handleStaleMetadataHost(int generation, int chapterId) {
    if (mounted &&
        generation == _metadataGeneration &&
        chapterId == widget.chapterId &&
        !_isHostCurrent) {
      _wasHostCurrent = false;
      _invalidateInFlight();
      if (_routeCurrent) setState(() {});
    }
  }

  Future<void> _loadMetadata({required bool userTriggered}) async {
    if (!_canStartMetadataLoad || _state == _MetadataState.loading) return;
    if (!userTriggered && _state != _MetadataState.idle) return;
    if (userTriggered && _state != _MetadataState.failed) return;

    final chapterId = widget.chapterId;
    final requestHost = _originHost;
    final customLoader = widget.loadChapterDetailForTest;
    if (customLoader == null && (requestHost == null || requestHost.isEmpty)) {
      return;
    }

    final generation = ++_metadataGeneration;
    _state = _MetadataState.loading;
    _userTriggeredRetry = userTriggered;
    if (userTriggered) setState(() {});

    try {
      final detail = await (customLoader != null
          ? customLoader(chapterId)
          : site.comicDetail(host: requestHost!, id: chapterId, maxPages: 1));
      if (!_canAcceptMetadata(generation, chapterId)) {
        _handleStaleMetadataHost(generation, chapterId);
        return;
      }
      final preview = _extractSafePreview(detail, chapterId);
      setState(() {
        _userTriggeredRetry = false;
        _preview = preview;
        _previewVersion++;
        _state = preview == null ? _MetadataState.empty : _MetadataState.ready;
      });
    } catch (_) {
      if (!_canAcceptMetadata(generation, chapterId)) {
        _handleStaleMetadataHost(generation, chapterId);
        return;
      }
      setState(() {
        _userTriggeredRetry = false;
        _preview = null;
        _state = _MetadataState.failed;
      });
    }
  }

  bool _ensureInteractive() {
    if (!_isHostCurrent) {
      if (_wasHostCurrent) {
        _wasHostCurrent = false;
        _invalidateInFlight();
        if (mounted) setState(() {});
      }
      return false;
    }
    return _isInteractive;
  }

  void _showFeedback(String message) {
    if (!_isInteractive) return;
    final hook = widget.onFeedbackForTest;
    if (hook != null) {
      hook(message);
      return;
    }
    defaultToast(context, message);
  }

  Future<ComicPagesResult?> _fetchChapterPages({
    required int chapterId,
    required int expectedGeneration,
  }) async {
    final requestHost = _originHost;
    final customLoader = widget.loadChapterPagesForTest;
    if (customLoader == null && (requestHost == null || requestHost.isEmpty)) {
      throw StateError('Missing active host for series preview pages.');
    }
    final pages = await (customLoader != null
        ? customLoader(chapterId)
        : site.comicPages(host: requestHost!, id: chapterId));
    if (!mounted ||
        expectedGeneration != _metadataGeneration ||
        chapterId != widget.chapterId ||
        !_ensureInteractive()) {
      return null;
    }
    return pages;
  }

  Future<ComicPagesResult> _loadOriginalPagesForDetailPreview() async {
    if (!_ensureInteractive()) {
      throw StateError('Series preview is no longer active.');
    }
    final pages = await _fetchChapterPages(
      chapterId: widget.chapterId,
      expectedGeneration: _metadataGeneration,
    );
    if (pages == null) {
      throw StateError('Series preview is no longer active.');
    }
    return pages;
  }

  Future<void> _openThumbnail(site.ComicPreviewThumbnail thumbnail) async {
    if (_openingPreview || !_ensureInteractive()) return;
    final chapterId = widget.chapterId;
    final metadataGeneration = _metadataGeneration;
    final openGeneration = ++_openGeneration;
    _openingPreview = true;
    try {
      final pages = await _fetchChapterPages(
        chapterId: chapterId,
        expectedGeneration: metadataGeneration,
      );
      if (pages == null ||
          openGeneration != _openGeneration ||
          !_ensureInteractive()) {
        return;
      }
      final index = resolveDetailPreviewPageIndex(thumbnail, pages.pages);
      if (index == null) {
        _showFeedback('暂无法确认预览对应的页面');
        return;
      }
      widget.onOpen(pages, index);
    } catch (_) {
      if (mounted &&
          metadataGeneration == _metadataGeneration &&
          openGeneration == _openGeneration &&
          chapterId == widget.chapterId &&
          _isInteractive) {
        _showFeedback('暂无法打开预览对应的页面');
      }
    } finally {
      if (openGeneration == _openGeneration) {
        _openingPreview = false;
      }
    }
  }

  void _handleOpenOriginalPage(ComicPagesResult pages, int index) {
    if (_openingPreview || !_ensureInteractive()) return;
    if (index < 0 || index >= pages.pages.length) return;
    final openGeneration = ++_openGeneration;
    _openingPreview = true;
    try {
      widget.onOpen(pages, index);
    } finally {
      if (openGeneration == _openGeneration) {
        _openingPreview = false;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_hasValidChapterId) return const SizedBox.shrink();
    if (_state == _MetadataState.ready && _preview != null) {
      return DetailPreview.withDependencies(
        key: ValueKey<String>(
          'series-preview-${widget.chapterId}-$_previewVersion',
        ),
        preview: _preview!,
        coverSettled: widget.coverSettled,
        enabled: widget.enabled && _isHostCurrent,
        onOpenPage: (thumbnail) => unawaited(_openThumbnail(thumbnail)),
        loadOriginalPages: _loadOriginalPagesForDetailPreview,
        onOpenOriginalPage: _handleOpenOriginalPage,
        imageLoader: widget.imageLoaderForTest,
        onViewportCheck: widget.onViewportCheckForTest,
      );
    }
    if ((_state == _MetadataState.failed ||
            (_state == _MetadataState.loading && _userTriggeredRetry)) &&
        widget.enabled &&
        _isHostCurrent) {
      final loading = _state == _MetadataState.loading;
      return Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
        child: Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            key: seriesDetailPreviewRetryButtonKey,
            onPressed: !loading && _canStartMetadataLoad
                ? () => unawaited(_loadMetadata(userTriggered: true))
                : null,
            child: Text(
              loading ? '加载中…' : '重试预览',
              semanticsLabel: loading ? '正在重试加载预览图' : '重试加载预览图',
            ),
          ),
        ),
      );
    }
    return const SizedBox.shrink();
  }
}
