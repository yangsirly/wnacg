import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:wnacg/backend/cache.dart' show ImageDownloadMetric;
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/shelf/later_controller.dart';
import 'package:wnacg/screens/components/images.dart';

import '../../basic/commons.dart';
import '../../configs/content_convert.dart';
import '../../configs/pager_column_number.dart';
import '../../configs/pager_view_mode.dart';
import '../comic_info_screen.dart';
import 'comic_info_card.dart';
import 'detail_cover_motion.dart';
import 'feed_prefetch_controller.dart';

class PagerMenu {
  final String name;
  final FutureOr Function(ComicSimple item) callback;

  PagerMenu({required this.name, required this.callback});
}

const List<PagerMenu> defaultPagerMenus = [];

const double _kInfoModeMaxReadableWidth = 840.0;

double _effectiveComicListContainerWidth(
  BuildContext context, {
  double? containerWidth,
}) {
  if (containerWidth != null && containerWidth.isFinite && containerWidth > 0) {
    return containerWidth;
  }
  final renderObject = context.findRenderObject();
  if (renderObject is RenderBox &&
      renderObject.hasSize &&
      renderObject.size.width.isFinite &&
      renderObject.size.width > 0) {
    return renderObject.size.width;
  }
  return MediaQuery.sizeOf(context).width;
}

int resolveComicListCrossAxisCount(
  BuildContext context, {
  double? containerWidth,
}) {
  if (currentPagerViewMode == PagerViewMode.info) {
    return 1;
  }
  final width = _effectiveComicListContainerWidth(
    context,
    containerWidth: containerWidth,
  );
  return resolvePagerColumnCount(width);
}

/// Computes the display-matched cover decode cacheWidth for the active
/// [ComicList] view mode and column count, usable even before the first scroll.
int? estimateComicListCoverCacheWidth(
  BuildContext context, {
  double? containerWidth,
}) {
  final width = _effectiveComicListContainerWidth(
    context,
    containerWidth: containerWidth,
  );
  final cols = resolveComicListCrossAxisCount(context, containerWidth: width);
  switch (currentPagerViewMode) {
    case PagerViewMode.cover:
    case PagerViewMode.titleInCover:
      final colW = width / cols;
      final rowH = math.max(1.0, colW / (coverWidth / coverHeight));
      return computeCoverDisplayCacheWidth(
        context,
        width: math.max(1.0, colW - 8.0),
        height: math.max(1.0, rowH - 8.0),
      );
    case PagerViewMode.titleAndCover:
      final tileW = math.max(1.0, (width - 20.0) / cols);
      final tileCoverH = tileW * coverHeight / coverWidth;
      return computeCoverDisplayCacheWidth(
        context,
        width: math.max(1.0, tileW - 8.0),
        height: math.max(1.0, tileCoverH - 8.0),
      );
    case PagerViewMode.info:
      return computeCoverDisplayCacheWidth(
        context,
        width: 100.0 * coverWidth / coverHeight,
        height: 100.0,
      );
  }
}

int currentComicListCrossAxisCount([BuildContext? context]) {
  if (currentPagerViewMode == PagerViewMode.info) {
    return 1;
  }
  if (context != null) {
    return resolveComicListCrossAxisCount(context);
  }
  return pagerColumnNumber > 0 ? pagerColumnNumber : 3;
}

/// Uses the existing list geometry for explicit pager position controls.
int comicListIndexAtOffset(
  BuildContext context,
  double offset,
  int itemCount, {
  double? containerWidth,
}) {
  if (itemCount <= 0) return 0;
  final (:crossAxisCount, :rowHeight, :topPadding, coverW: _, coverH: _) =
      _comicListScrollGeometry(context, containerWidth: containerWidth);
  final row = (math.max(0.0, offset - topPadding) / rowHeight).floor();
  return (row * crossAxisCount).clamp(0, itemCount - 1).toInt();
}

double comicListOffsetAtIndex(
  BuildContext context,
  int index, {
  double? containerWidth,
}) {
  if (index <= 0) return 0.0;
  final (:crossAxisCount, :rowHeight, :topPadding, coverW: _, coverH: _) =
      _comicListScrollGeometry(context, containerWidth: containerWidth);
  return topPadding + (index ~/ crossAxisCount) * rowHeight;
}

const double _kTitleAndCoverLineHeight = 1.3;
const double _kTitleAndCoverBottomPadding = 10.0;
const double _kTitleAndCoverMinTitleHeight = 50.0;
const double _kInfoModeMinRowHeight = 118.0;

double comicListTitleAndCoverTitleHeight(BuildContext context) {
  final textScaler = MediaQuery.textScalerOf(context);
  final fontSize =
      DefaultTextStyle.of(context).style.fontSize ??
      Theme.of(context).textTheme.bodyMedium?.fontSize ??
      14.0;
  final twoLineHeight =
      (textScaler.scale(fontSize) * 2 * _kTitleAndCoverLineHeight)
          .ceilToDouble();
  return math.max(
    _kTitleAndCoverMinTitleHeight,
    twoLineHeight + _kTitleAndCoverBottomPadding + 2.0,
  );
}

double comicListInfoRowHeight(BuildContext context) {
  final textScaler = MediaQuery.textScalerOf(context);
  final titleFontSize =
      DefaultTextStyle.of(context).style.fontSize ??
      Theme.of(context).textTheme.bodyMedium?.fontSize ??
      14.0;
  final labelFontSize =
      Theme.of(context).textTheme.labelSmall?.fontSize ?? 11.0;
  final titleHeight = (textScaler.scale(titleFontSize) * 2 * 1.35)
      .ceilToDouble();
  final labelHeight = (textScaler.scale(labelFontSize) * 1.35).ceilToDouble();
  return math.max(
    _kInfoModeMinRowHeight,
    titleHeight + 4.0 + labelHeight + 10.0,
  );
}

({
  int crossAxisCount,
  double rowHeight,
  double topPadding,
  double coverW,
  double coverH,
})
_comicListScrollGeometry(BuildContext context, {double? containerWidth}) {
  final width = _effectiveComicListContainerWidth(
    context,
    containerWidth: containerWidth,
  );
  late final int crossAxisCount;
  late final double rowHeight;
  late final double topPadding;
  late final double coverW;
  late final double coverH;

  switch (currentPagerViewMode) {
    case PagerViewMode.cover:
    case PagerViewMode.titleInCover:
      crossAxisCount = resolvePagerColumnCount(width);
      final colW = width / crossAxisCount;
      rowHeight = math.max(1.0, colW / (coverWidth / coverHeight));
      topPadding = 0.0;
      coverW = math.max(1.0, colW - 8.0);
      coverH = math.max(1.0, rowHeight - 8.0);
      break;
    case PagerViewMode.titleAndCover:
      crossAxisCount = resolvePagerColumnCount(width);
      final tileW = math.max(1.0, (width - 20.0) / crossAxisCount);
      final tileCoverH = tileW * coverHeight / coverWidth;
      final titleHeight = comicListTitleAndCoverTitleHeight(context);
      rowHeight = math.max(1.0, tileCoverH + titleHeight);
      topPadding = 10.0;
      coverW = math.max(1.0, tileW - 8.0);
      coverH = math.max(1.0, tileCoverH - 8.0);
      break;
    case PagerViewMode.info:
      crossAxisCount = 1;
      rowHeight = comicListInfoRowHeight(context);
      topPadding = 10.0;
      coverW = 100.0 * coverWidth / coverHeight;
      coverH = 100.0;
      break;
  }

  return (
    crossAxisCount: crossAxisCount,
    rowHeight: rowHeight,
    topPadding: topPadding,
    coverW: coverW,
    coverH: coverH,
  );
}

Key comicListShelfRemoveButtonKey(ComicSimple comic) => ValueKey<String>(
  'COMIC_LIST_SHELF_REMOVE_${comic.id}_${comic.shelfTargetKey}',
);

class ComicList extends StatefulWidget {
  final bool inScroll;
  final List<ComicSimple> data;
  final int? dataVersion;
  final List<ComicSimple>? selected;
  final bool showViewedMark;
  final Map<String, bool> viewedMap;
  final bool showDownloadedMark;
  final Set<int> downloadedIds;
  final Widget? append;
  final ScrollController? controller;
  final Function? onScroll;
  final ValueChanged<FeedScrollSnapshot>? onScrollMetrics;
  final void Function(ImageDownloadMetric metric)? onCoverNetworkMetric;
  final VoidCallback? onCoverNetworkError;
  final List<PagerMenu> menus;
  final Future<void> Function(ComicSimple comic)? onComicInfoClosed;
  final Future<void> Function(ComicSimple comic)? onDeleteFavourite;
  final ValueChanged<ComicSimple>? onItemLongPressSelect;
  final ValueChanged<ComicSimple>? onItemQuickActions;
  final VoidCallback? onSelectionChanged;
  final void Function(ComicSimple comic, bool selected)? onSelectionItemToggled;
  final Future<void> Function(ComicSimple comic)? onRequestRemoveFavourite;
  final bool deleting;

  const ComicList({
    super.key,
    required this.data,
    this.dataVersion,
    this.selected,
    this.showViewedMark = false,
    this.viewedMap = const {},
    this.showDownloadedMark = false,
    this.downloadedIds = const <int>{},
    this.append,
    this.controller,
    this.inScroll = false,
    this.onScroll,
    this.onScrollMetrics,
    this.onCoverNetworkMetric,
    this.onCoverNetworkError,
    this.menus = defaultPagerMenus,
    this.onComicInfoClosed,
    this.onDeleteFavourite,
    this.onItemLongPressSelect,
    this.onItemQuickActions,
    this.onSelectionChanged,
    this.onSelectionItemToggled,
    this.onRequestRemoveFavourite,
    this.deleting = false,
  });

  @override
  State<StatefulWidget> createState() => _ComicListState();
}

@visibleForTesting
int debugComicListFullKeyRebuildCount(State state) =>
    (state as _ComicListState)._debugFullKeyRebuildCount;

@visibleForTesting
int debugComicListIncrementalKeyAppendCount(State state) =>
    (state as _ComicListState)._debugIncrementalKeyAppendCount;

@visibleForTesting
List<Key> debugComicListTileKeys(State state) =>
    List<Key>.unmodifiable((state as _ComicListState)._tileKeys);

@visibleForTesting
int? debugComicListIndexForKey(State state, Key key) =>
    (state as _ComicListState)._tileIndices[key];

class _ComicListState extends State<ComicList> {
  double? _lastScrollPixels;
  double? _lastLayoutWidth;
  final Set<String> _deletingKeys = <String>{};
  final List<Key> _tileKeys = <Key>[];
  final Map<Key, int> _tileIndices = <Key, int>{};
  final Map<(int, String, String), int> _tileKeyOccurrences =
      <(int, String, String), int>{};
  int? _syncedDataVersion;
  int _syncedDataLength = -1;
  (int, String, String)? _syncedFirstIdentity;
  (int, String, String)? _syncedMidIdentity;
  (int, String, String)? _syncedLastIdentity;
  int _debugFullKeyRebuildCount = 0;
  int _debugIncrementalKeyAppendCount = 0;

  final Set<int> _selectedIds = <int>{};
  final Map<int, int> _selectedIdCounts = <int, int>{};
  final Set<ComicSimple> _selectedItems = <ComicSimple>{};
  List<ComicSimple>? _syncedSelectedList;
  int _syncedSelectedLength = -1;
  ComicSimple? _syncedSelectedFirst;
  ComicSimple? _syncedSelectedLast;

  @override
  void initState() {
    currentPagerViewModeEvent.addListener(_setState);
    pageColumnEvent.addListener(_setState);
    super.initState();
  }

  @override
  void didUpdateWidget(covariant ComicList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      _lastScrollPixels = null;
    }
  }

  @override
  void dispose() {
    currentPagerViewModeEvent.removeListener(_setState);
    pageColumnEvent.removeListener(_setState);
    super.dispose();
  }

  void _setState() {
    if (mounted) {
      setState(() {});
    }
  }

  FeedScrollSnapshot _buildScrollSnapshot(
    BuildContext context,
    ScrollNotification notification,
  ) {
    final metrics = notification.metrics;
    final pixels = metrics.pixels;
    final viewport = metrics.viewportDimension;
    final prevPixels = _lastScrollPixels;
    _lastScrollPixels = pixels;

    double delta = 0.0;
    var isOverscrollForward = false;
    if (notification is ScrollUpdateNotification) {
      delta =
          notification.scrollDelta ??
          (prevPixels != null ? pixels - prevPixels : 0.0);
    } else if (notification is OverscrollNotification) {
      delta = notification.overscroll;
      isOverscrollForward = notification.overscroll > 0;
    }

    final itemCount = widget.data.length;
    if (itemCount == 0) {
      return FeedScrollSnapshot(
        pixels: pixels,
        maxScrollExtent: metrics.maxScrollExtent,
        viewportDimension: viewport,
        delta: delta,
        isOverscrollForward: isOverscrollForward,
        firstVisibleIndex: 0,
        lastVisibleIndex: -1,
        crossAxisCount: resolveComicListCrossAxisCount(
          context,
          containerWidth: _lastLayoutWidth,
        ),
        coverCacheWidth: null,
      );
    }

    final maxIdx = itemCount - 1;
    final (:crossAxisCount, :rowHeight, :topPadding, :coverW, :coverH) =
        _comicListScrollGeometry(context, containerWidth: _lastLayoutWidth);
    final adjustedTop = math.max(0.0, pixels - topPadding);
    final adjustedBottom = math.max(0.0, pixels + viewport - topPadding);
    final firstRow = (adjustedTop / rowHeight).floor();
    final lastRow = (adjustedBottom / rowHeight).ceil();
    final firstVisible = (firstRow * crossAxisCount).clamp(0, maxIdx);
    final lastVisible = math
        .max(firstVisible, (lastRow * crossAxisCount) - 1)
        .clamp(0, maxIdx);

    final cacheWidth = computeCoverDisplayCacheWidth(
      context,
      width: coverW,
      height: coverH,
    );

    return FeedScrollSnapshot(
      pixels: pixels,
      maxScrollExtent: metrics.maxScrollExtent,
      viewportDimension: viewport,
      delta: delta,
      isOverscrollForward: isOverscrollForward,
      firstVisibleIndex: firstVisible,
      lastVisibleIndex: lastVisible,
      crossAxisCount: crossAxisCount,
      coverCacheWidth: cacheWidth,
    );
  }

  Widget _wrapScrollListener(Widget view) {
    return NotificationListener<ScrollNotification>(
      onNotification: (scrollNotification) {
        if (scrollNotification is ScrollUpdateNotification ||
            scrollNotification is ScrollEndNotification ||
            scrollNotification is OverscrollNotification) {
          widget.onScroll?.call();
          final metricsCallback = widget.onScrollMetrics;
          if (metricsCallback != null) {
            metricsCallback(_buildScrollSnapshot(context, scrollNotification));
          }
        }
        return false;
      },
      child: view,
    );
  }

  bool get _useLongPressSelect => widget.onItemLongPressSelect != null;

  bool get _showShelfItemRemoveAction =>
      widget.onRequestRemoveFavourite != null && widget.selected == null;

  GestureLongPressCallback? _longPressCallbackFor(ComicSimple comic) {
    if (widget.selected != null) {
      return null;
    }
    if (_useLongPressSelect) {
      return () => widget.onItemLongPressSelect!(comic);
    }
    final existing = _buildDeleteDialog(comic);
    if (existing != null) {
      return existing;
    }
    if (widget.onItemQuickActions != null) {
      return () => widget.onItemQuickActions!(comic);
    }
    return () {
      unawaited(toggleLaterWithFeedback(context, comic));
    };
  }

  GestureTapCallback _tapCallbackFor(
    ComicSimple comic, {
    ComicDetailCoverSourceHandle? coverHandle,
  }) {
    if (widget.selected == null) {
      return () {
        _pushToComicInfo(comic, coverHandle: coverHandle);
      };
    }
    return () {
      if (widget.deleting) {
        return;
      }
      final selected = widget.selected!;
      _syncSelectionCache();
      final nextSelected = !_isComicSelected(comic);
      if (nextSelected) {
        selected.add(comic);
        _selectedIds.add(comic.id);
        _selectedIdCounts[comic.id] = (_selectedIdCounts[comic.id] ?? 0) + 1;
        _selectedItems.add(comic);
      } else {
        if (selected.isNotEmpty && selected.last == comic) {
          selected.removeLast();
        } else {
          selected.remove(comic);
        }
        _selectedItems.remove(comic);
        final prevCount = _selectedIdCounts[comic.id] ?? 0;
        if (prevCount <= 1) {
          _selectedIdCounts.remove(comic.id);
          _selectedIds.remove(comic.id);
        } else {
          _selectedIdCounts[comic.id] = prevCount - 1;
        }
      }
      _recordSyncedSelectedSnapshot(selected);
      widget.onSelectionItemToggled?.call(comic, nextSelected);
      widget.onSelectionChanged?.call();
      setState(() {});
    };
  }

  Widget? _buildInfoShelfRemoveButton(BuildContext context, ComicSimple comic) {
    if (!_showShelfItemRemoveAction) {
      return null;
    }
    final color = Theme.of(context).colorScheme.onSurfaceVariant;
    return IconButton(
      key: comicListShelfRemoveButtonKey(comic),
      tooltip: '移除收藏',
      constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
      style: IconButton.styleFrom(
        minimumSize: const Size(48, 48),
        tapTargetSize: MaterialTapTargetSize.padded,
      ),
      icon: Icon(Icons.bookmark_remove_outlined, size: 20, color: color),
      onPressed: widget.deleting
          ? null
          : () => unawaited(widget.onRequestRemoveFavourite!(comic)),
    );
  }

  List<Widget> _shelfCoverRemoveOverlay(
    BuildContext context,
    ComicSimple comic,
  ) {
    if (!_showShelfItemRemoveAction) {
      return const [];
    }
    return [
      Positioned(
        top: 0,
        right: 0,
        child: Tooltip(
          message: '移除收藏',
          child: Semantics(
            button: true,
            enabled: !widget.deleting,
            label: '移除收藏',
            child: SizedBox(
              key: comicListShelfRemoveButtonKey(comic),
              width: 48,
              height: 48,
              child: Material(
                type: MaterialType.transparency,
                shape: const CircleBorder(),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: widget.deleting
                      ? null
                      : () =>
                            unawaited(widget.onRequestRemoveFavourite!(comic)),
                  child: Center(
                    child: Container(
                      width: 28,
                      height: 28,
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.56),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        Icons.bookmark_remove_outlined,
                        size: 16,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ];
  }

  int? _comicIndexForKey(Key key) => _tileIndices[key];

  (int, String, String) _tileIdentityFor(ComicSimple comic) =>
      (comic.id, comic.shelfTargetKey, comic.cover);

  void _recordSyncedDataSnapshot(List<ComicSimple> data, int? dataVersion) {
    _syncedDataVersion = dataVersion;
    _syncedDataLength = data.length;
    if (data.isEmpty) {
      _syncedFirstIdentity = null;
      _syncedMidIdentity = null;
      _syncedLastIdentity = null;
    } else {
      _syncedFirstIdentity = _tileIdentityFor(data.first);
      _syncedMidIdentity = _tileIdentityFor(data[data.length ~/ 2]);
      _syncedLastIdentity = _tileIdentityFor(data.last);
    }
  }

  void _appendTileKeys(List<ComicSimple> data, int startIndex) {
    for (var index = startIndex; index < data.length; index++) {
      final identity = _tileIdentityFor(data[index]);
      final occurrence = _tileKeyOccurrences[identity] ?? 0;
      _tileKeyOccurrences[identity] = occurrence + 1;
      final key = ValueKey<((int, String, String), int)>((
        identity,
        occurrence,
      ));
      _tileKeys.add(key);
      _tileIndices[key] = index;
    }
  }

  void _rebuildAllTileKeys() {
    // Occurrence distinguishes repeated comics without duplicate sibling keys.
    _debugFullKeyRebuildCount++;
    _tileKeyOccurrences.clear();
    _tileKeys.clear();
    _tileIndices.clear();
    _appendTileKeys(widget.data, 0);
    _recordSyncedDataSnapshot(widget.data, widget.dataVersion);
  }

  void _syncTileKeys() {
    final dataVersion = widget.dataVersion;
    final data = widget.data;
    if (dataVersion == null) {
      _rebuildAllTileKeys();
      return;
    }
    if (_syncedDataVersion == dataVersion && _syncedDataLength == data.length) {
      return;
    }
    if (_syncedDataVersion != null &&
        dataVersion > _syncedDataVersion! &&
        _syncedDataLength > 0 &&
        data.length > _syncedDataLength &&
        _syncedFirstIdentity == _tileIdentityFor(data[0]) &&
        _syncedMidIdentity == _tileIdentityFor(data[_syncedDataLength ~/ 2]) &&
        _syncedLastIdentity == _tileIdentityFor(data[_syncedDataLength - 1])) {
      _debugIncrementalKeyAppendCount++;
      _appendTileKeys(data, _syncedDataLength);
      _recordSyncedDataSnapshot(data, dataVersion);
      return;
    }
    _rebuildAllTileKeys();
  }

  void _recordSyncedSelectedSnapshot(List<ComicSimple> selected) {
    _syncedSelectedList = selected;
    _syncedSelectedLength = selected.length;
    if (selected.isEmpty) {
      _syncedSelectedFirst = null;
      _syncedSelectedLast = null;
    } else {
      _syncedSelectedFirst = selected.first;
      _syncedSelectedLast = selected.last;
    }
  }

  void _syncSelectionCache() {
    final selected = widget.selected;
    if (selected == null) {
      if (_syncedSelectedList != null || _selectedIds.isNotEmpty) {
        _selectedIds.clear();
        _selectedIdCounts.clear();
        _selectedItems.clear();
        _syncedSelectedList = null;
        _syncedSelectedLength = -1;
        _syncedSelectedFirst = null;
        _syncedSelectedLast = null;
      }
      return;
    }
    if (identical(_syncedSelectedList, selected) &&
        _syncedSelectedLength == selected.length &&
        (selected.isEmpty ||
            (identical(_syncedSelectedFirst, selected.first) &&
                identical(_syncedSelectedLast, selected.last)))) {
      return;
    }
    _selectedIds.clear();
    _selectedIdCounts.clear();
    _selectedItems.clear();
    for (final item in selected) {
      _selectedIds.add(item.id);
      _selectedIdCounts[item.id] = (_selectedIdCounts[item.id] ?? 0) + 1;
      _selectedItems.add(item);
    }
    _recordSyncedSelectedSnapshot(selected);
  }

  bool _isComicSelected(ComicSimple comic) {
    if (!_selectedIds.contains(comic.id)) {
      return false;
    }
    return _selectedItems.contains(comic);
  }

  List<Widget> _selectionOverlay(BuildContext context, ComicSimple comic) {
    if (widget.selected == null) {
      return const [];
    }
    return [
      Row(
        children: [
          Expanded(child: Container()),
          Padding(
            padding: const EdgeInsets.all(5),
            child: Icon(
              _isComicSelected(comic)
                  ? Icons.check_circle_sharp
                  : Icons.circle_outlined,
              color: Theme.of(context).colorScheme.secondary,
            ),
          ),
        ],
      ),
    ];
  }

  Widget? _buildCoverStatusBadges(ComicSimple comic) {
    if (widget.selected != null) {
      return null;
    }
    final showViewed =
        widget.showViewedMark && widget.viewedMap[comic.id.toString()] == true;
    final showDownloaded =
        widget.showDownloadedMark && widget.downloadedIds.contains(comic.id);
    if (!showViewed && !showDownloaded) {
      return null;
    }
    final badges = <Widget>[
      if (showViewed)
        Container(
          decoration: const BoxDecoration(
            color: Colors.orange,
            shape: BoxShape.circle,
          ),
          padding: const EdgeInsets.all(4),
          child: const Icon(Icons.visibility, color: Colors.white, size: 14),
        ),
      if (showDownloaded)
        Container(
          decoration: const BoxDecoration(
            color: Colors.teal,
            shape: BoxShape.circle,
          ),
          padding: const EdgeInsets.all(4),
          child: const Icon(
            Icons.download_done_rounded,
            color: Colors.white,
            size: 14,
          ),
        ),
    ];
    if (badges.length == 1) {
      return badges.first;
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [badges.first, const SizedBox(width: 4), badges.last],
    );
  }

  List<Widget> _coverStatusBadgeOverlay(ComicSimple comic) {
    final badges = _buildCoverStatusBadges(comic);
    if (badges == null) {
      return const [];
    }
    return [Positioned(top: 6, left: 6, child: badges)];
  }

  @override
  Widget build(BuildContext context) {
    _syncTileKeys();
    _syncSelectionCache();
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final availableWidth =
            constraints.maxWidth.isFinite && constraints.maxWidth > 0
            ? constraints.maxWidth
            : MediaQuery.sizeOf(context).width;
        _lastLayoutWidth = availableWidth;
        switch (currentPagerViewMode) {
          case PagerViewMode.cover:
            const double childAspectRatio = coverWidth / coverHeight;
            final crossAxisCount = resolvePagerColumnCount(availableWidth);
            final columnWidth = availableWidth / crossAxisCount;
            final tileHeight = columnWidth / childAspectRatio;
            return _buildGridMode(
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: crossAxisCount,
                childAspectRatio: childAspectRatio,
              ),
              inScrollTileSize: Size(columnWidth, tileHeight),
              tileBuilder:
                  (BuildContext context, ComicSimple comic, Key tileKey) {
                    return _buildGridTileShell(
                      context,
                      comic,
                      tileKey,
                      contentBuilder: (context, coverHandle, deleteMenus) {
                        return _buildCoverCard(
                          comic: comic,
                          coverHandle: coverHandle,
                          deleteMenus: deleteMenus,
                          clipBehavior: Clip.antiAlias,
                          ignoreFormat: true,
                        );
                      },
                    );
                  },
            );
          case PagerViewMode.info:
            return _buildInfoMode(availableWidth: availableWidth);
          case PagerViewMode.titleInCover:
            const double childAspectRatio = coverWidth / coverHeight;
            final crossAxisCount = resolvePagerColumnCount(availableWidth);
            final columnWidth = availableWidth / crossAxisCount;
            final tileHeight = columnWidth / childAspectRatio;
            return _buildGridMode(
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: crossAxisCount,
                childAspectRatio: childAspectRatio,
              ),
              inScrollTileSize: Size(columnWidth, tileHeight),
              tileBuilder:
                  (BuildContext context, ComicSimple comic, Key tileKey) {
                    return _buildGridTileShell(
                      context,
                      comic,
                      tileKey,
                      contentBuilder: (context, coverHandle, deleteMenus) {
                        return _buildCoverCard(
                          comic: comic,
                          coverHandle: coverHandle,
                          deleteMenus: deleteMenus,
                          overlayBuilder: (context, constraints, image) {
                            return Stack(
                              children: [
                                image,
                                Align(
                                  alignment: Alignment.bottomCenter,
                                  child: Container(
                                    padding: const EdgeInsets.all(3),
                                    color: Colors.black.withAlpha(180),
                                    width: constraints.maxWidth,
                                    child: CcText(
                                      comic.title,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      textAlign: TextAlign.center,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        height: _kTitleAndCoverLineHeight,
                                      ),
                                      strutStyle: const StrutStyle(
                                        height: _kTitleAndCoverLineHeight,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            );
                          },
                        );
                      },
                    );
                  },
            );
          case PagerViewMode.titleAndCover:
            final crossAxisCount = resolvePagerColumnCount(availableWidth);
            final width = math.max(
              1.0,
              (availableWidth - 20.0) / crossAxisCount,
            );
            final double height = width * coverHeight / coverWidth;
            final double titleHeight = comicListTitleAndCoverTitleHeight(
              context,
            );
            return _buildGridMode(
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: crossAxisCount,
                mainAxisExtent: height + titleHeight,
              ),
              gridPadding: const EdgeInsets.all(10.0),
              tileBuilder:
                  (BuildContext context, ComicSimple comic, Key tileKey) {
                    return _buildGridTileShell(
                      context,
                      comic,
                      tileKey,
                      contentBuilder: (context, coverHandle, deleteMenus) {
                        return Column(
                          children: [
                            SizedBox(
                              width: width,
                              height: height,
                              child: _buildCoverCard(
                                comic: comic,
                                coverHandle: coverHandle,
                                deleteMenus: deleteMenus,
                                ignoreFormat: true,
                              ),
                            ),
                            Container(
                              width: width,
                              height: titleHeight,
                              padding: const EdgeInsets.only(
                                left: 5,
                                right: 5,
                                bottom: _kTitleAndCoverBottomPadding,
                              ),
                              child: CcText(
                                comic.title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  height: _kTitleAndCoverLineHeight,
                                ),
                                strutStyle: const StrutStyle(
                                  height: _kTitleAndCoverLineHeight,
                                ),
                              ),
                            ),
                          ],
                        );
                      },
                    );
                  },
            );
        }
      },
    );
  }

  Widget _buildCoverCard({
    required ComicSimple comic,
    required ComicDetailCoverSourceHandle coverHandle,
    required List<TextMenu>? deleteMenus,
    Clip clipBehavior = Clip.antiAlias,
    bool ignoreFormat = false,
    Widget Function(
      BuildContext context,
      BoxConstraints constraints,
      Widget image,
    )?
    overlayBuilder,
  }) {
    return Card(
      clipBehavior: clipBehavior,
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final Widget image = ComicDetailCoverSource(
            handle: coverHandle,
            borderRadius: kComicDetailCoverTargetRadius,
            child: ComicImage(
              url: comic.cover,
              width: constraints.maxWidth,
              height: constraints.maxHeight,
              addLongPressMenus: deleteMenus,
              enableLongPressMenu: deleteMenus != null,
              ignoreFormat: ignoreFormat,
              resizeToDisplay: true,
              allowErrorRetry: widget.selected == null,
              cancelWhenInactive: true,
              onNetworkMetric: widget.onCoverNetworkMetric,
              onNetworkError: widget.onCoverNetworkError,
            ),
          );
          if (overlayBuilder != null) {
            return overlayBuilder(context, constraints, image);
          }
          return image;
        },
      ),
    );
  }

  Widget _buildGridTileShell(
    BuildContext context,
    ComicSimple comic,
    Key tileKey, {
    required Widget Function(
      BuildContext context,
      ComicDetailCoverSourceHandle coverHandle,
      List<TextMenu>? deleteMenus,
    )
    contentBuilder,
  }) {
    return ComicDetailCoverRegion(
      key: tileKey,
      builder:
          (BuildContext context, ComicDetailCoverSourceHandle coverHandle) {
            final deleteMenus = !_useLongPressSelect && widget.selected == null
                ? _buildDeleteMenu(comic)
                : null;
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onLongPress: deleteMenus == null
                  ? _longPressCallbackFor(comic)
                  : null,
              onTap: _tapCallbackFor(comic, coverHandle: coverHandle),
              child: Stack(
                children: [
                  contentBuilder(context, coverHandle, deleteMenus),
                  ..._coverStatusBadgeOverlay(comic),
                  ..._shelfCoverRemoveOverlay(context, comic),
                  ..._selectionOverlay(context, comic),
                ],
              ),
            );
          },
    );
  }

  Widget _buildGridMode({
    required SliverGridDelegate gridDelegate,
    required Widget Function(
      BuildContext context,
      ComicSimple comic,
      Key tileKey,
    )
    tileBuilder,
    EdgeInsetsGeometry? gridPadding,
    Size? inScrollTileSize,
  }) {
    final itemCount = widget.data.length + (widget.append != null ? 1 : 0);
    if (widget.inScroll) {
      final children = <Widget>[
        for (var index = 0; index < widget.data.length; index++)
          if (inScrollTileSize != null)
            SizedBox(
              key: _tileKeys[index],
              width: inScrollTileSize.width,
              height: inScrollTileSize.height,
              child: tileBuilder(context, widget.data[index], _tileKeys[index]),
            )
          else
            tileBuilder(context, widget.data[index], _tileKeys[index]),
        if (widget.append != null)
          if (inScrollTileSize != null)
            SizedBox(
              width: inScrollTileSize.width,
              height: inScrollTileSize.height,
              child: widget.append!,
            )
          else
            widget.append!,
      ];
      return Wrap(
        alignment: WrapAlignment.spaceAround,
        crossAxisAlignment: WrapCrossAlignment.center,
        runAlignment: WrapAlignment.spaceBetween,
        children: children,
      );
    }
    final view = GridView.builder(
      controller: widget.controller,
      physics: const AlwaysScrollableScrollPhysics(),
      padding: gridPadding,
      gridDelegate: gridDelegate,
      itemCount: itemCount,
      findChildIndexCallback: _comicIndexForKey,
      itemBuilder: (BuildContext context, int index) {
        if (index == widget.data.length) {
          return widget.append!;
        }
        return tileBuilder(context, widget.data[index], _tileKeys[index]);
      },
    );
    return _wrapScrollListener(view);
  }

  Widget _buildInfoTile(BuildContext context, ComicSimple comic, Key tileKey) {
    return ComicDetailCoverProxySource(
      key: tileKey,
      borderRadius: kComicDetailCoverTargetRadius,
      builder:
          (BuildContext context, ComicDetailCoverSourceHandle coverHandle) {
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onLongPress: _longPressCallbackFor(comic),
              onTap: _tapCallbackFor(comic, coverHandle: coverHandle),
              child: Stack(
                children: [
                  ComicInfoCard(
                    comic,
                    allowErrorRetry: widget.selected == null,
                    // info 模式统一由外层长按处理：普通卡切换稍后再看，
                    // 菜单/收藏/多选保留既有逻辑，已加载封面不再抢占为预览。
                    enableCoverLongPressMenu: false,
                    coverBadge: _buildCoverStatusBadges(comic),
                    trailing: _buildInfoShelfRemoveButton(context, comic),
                    onCoverNetworkMetric: widget.onCoverNetworkMetric,
                    onCoverNetworkError: widget.onCoverNetworkError,
                  ),
                  ..._selectionOverlay(context, comic),
                ],
              ),
            );
          },
    );
  }

  Widget _buildInfoMode({required double availableWidth}) {
    final itemCount = widget.data.length + (widget.append != null ? 1 : 0);
    final horizontalInset = availableWidth > _kInfoModeMaxReadableWidth
        ? (availableWidth - _kInfoModeMaxReadableWidth) / 2.0
        : 0.0;
    if (widget.inScroll) {
      final column = Column(
        children: [
          for (var index = 0; index < widget.data.length; index++)
            _buildInfoTile(context, widget.data[index], _tileKeys[index]),
          if (widget.append != null)
            SizedBox(height: 100, child: widget.append!),
        ],
      );
      if (horizontalInset > 0) {
        return Padding(
          padding: EdgeInsets.symmetric(horizontal: horizontalInset),
          child: column,
        );
      }
      return column;
    }
    final view = ListView.builder(
      controller: widget.controller,
      physics: const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.fromLTRB(horizontalInset, 10, horizontalInset, 10),
      itemCount: itemCount,
      findChildIndexCallback: _comicIndexForKey,
      itemBuilder: (BuildContext context, int index) {
        if (index == widget.data.length) {
          return SizedBox(height: 100, child: widget.append!);
        }
        return _buildInfoTile(context, widget.data[index], _tileKeys[index]);
      },
    );
    return _wrapScrollListener(view);
  }

  Future<void> _pushToComicInfo(
    ComicSimple data, {
    ComicDetailCoverSourceHandle? coverHandle,
  }) async {
    await pushComicDetailRoute<void>(
      context,
      source: coverHandle,
      builder: (BuildContext context) {
        return ComicInfoScreen(data);
      },
    );
    await widget.onComicInfoClosed?.call(data);
  }

  Future<void> _handleDeleteFavourite(ComicSimple data) async {
    final key = '${data.id}:${data.shelfTargetKey}';
    if (!_deletingKeys.add(key)) {
      return;
    }
    try {
      if (widget.onDeleteFavourite != null) {
        await widget.onDeleteFavourite!(data);
        return;
      }
      await methods.deleteFavourite(data.favouriteId);
      if (!mounted) return;
      defaultToast(context, "已删除收藏");
    } catch (e) {
      if (!mounted) return;
      defaultToast(context, "删除失败: $e");
    } finally {
      _deletingKeys.remove(key);
    }
  }

  GestureLongPressCallback? _buildDeleteDialog(ComicSimple cb) {
    var menus = List<PagerMenu>.from(widget.menus);
    if (cb.favouriteId > 0) {
      menus.add(PagerMenu(name: "删除收藏", callback: _handleDeleteFavourite));
    }
    if (menus.isNotEmpty) {
      return () async {
        final choose = await chooseListDialog(
          context,
          title: "操作 ${cb.title}",
          values: [...menus.map((e) => e.name)],
        );
        if (!mounted || choose == null) {
          return;
        }
        for (var menu in menus) {
          if (menu.name == choose) {
            await menu.callback(cb);
          }
        }
      };
    }
    return null;
  }

  List<TextMenu>? _buildDeleteMenu(ComicSimple data) {
    List<TextMenu> menus = widget.menus
        .map((e) => TextMenu(e.name, () => e.callback(data)))
        .toList();
    if (data.favouriteId > 0) {
      menus.add(TextMenu("删除收藏", deleteAction(data)));
    }
    if (menus.isNotEmpty) {
      return menus;
    }
    return null;
  }

  void Function() deleteAction(ComicSimple data) {
    return () {
      unawaited(_handleDeleteFavourite(data));
    };
  }
}
