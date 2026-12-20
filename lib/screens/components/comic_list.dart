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

/// Computes the display-matched cover decode cacheWidth for the active
/// [ComicList] view mode and column count, usable even before the first scroll.
int? estimateComicListCoverCacheWidth(BuildContext context) {
  final screenWidth = MediaQuery.sizeOf(context).width;
  final cols = pagerColumnNumber > 0 ? pagerColumnNumber : 1;
  switch (currentPagerViewMode) {
    case PagerViewMode.cover:
    case PagerViewMode.titleInCover:
      final colW = screenWidth / cols;
      final rowH = math.max(1.0, colW / (coverWidth / coverHeight));
      return computeCoverDisplayCacheWidth(
        context,
        width: math.max(1.0, colW - 8.0),
        height: math.max(1.0, rowH - 8.0),
      );
    case PagerViewMode.titleAndCover:
      final tileW = math.max(1.0, (screenWidth - 20.0) / cols);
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

int currentComicListCrossAxisCount() {
  if (currentPagerViewMode == PagerViewMode.info) {
    return 1;
  }
  return pagerColumnNumber > 0 ? pagerColumnNumber : 1;
}

/// Uses the existing list geometry for explicit pager position controls.
int comicListIndexAtOffset(BuildContext context, double offset, int itemCount) {
  if (itemCount <= 0) return 0;
  final (:crossAxisCount, :rowHeight, :topPadding, coverW: _, coverH: _) =
      _comicListScrollGeometry(context);
  final row = (math.max(0.0, offset - topPadding) / rowHeight).floor();
  return (row * crossAxisCount).clamp(0, itemCount - 1).toInt();
}

double comicListOffsetAtIndex(BuildContext context, int index) {
  if (index <= 0) return 0.0;
  final (:crossAxisCount, :rowHeight, :topPadding, coverW: _, coverH: _) =
      _comicListScrollGeometry(context);
  return topPadding + (index ~/ crossAxisCount) * rowHeight;
}

({
  int crossAxisCount,
  double rowHeight,
  double topPadding,
  double coverW,
  double coverH,
})
_comicListScrollGeometry(BuildContext context) {
  final screenWidth = MediaQuery.sizeOf(context).width;
  late final int crossAxisCount;
  late final double rowHeight;
  late final double topPadding;
  late final double coverW;
  late final double coverH;

  switch (currentPagerViewMode) {
    case PagerViewMode.cover:
    case PagerViewMode.titleInCover:
      crossAxisCount = pagerColumnNumber > 0 ? pagerColumnNumber : 1;
      final colW = screenWidth / crossAxisCount;
      rowHeight = math.max(1.0, colW / (coverWidth / coverHeight));
      topPadding = 0.0;
      coverW = math.max(1.0, colW - 8.0);
      coverH = math.max(1.0, rowHeight - 8.0);
      break;
    case PagerViewMode.titleAndCover:
      crossAxisCount = pagerColumnNumber > 0 ? pagerColumnNumber : 1;
      final tileW = math.max(1.0, (screenWidth - 20.0) / crossAxisCount);
      final tileCoverH = tileW * coverHeight / coverWidth;
      rowHeight = math.max(1.0, tileCoverH + 50.0);
      topPadding = 10.0;
      coverW = math.max(1.0, tileW - 8.0);
      coverH = math.max(1.0, tileCoverH - 8.0);
      break;
    case PagerViewMode.info:
      crossAxisCount = 1;
      rowHeight = 118.0;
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
  final List<ComicSimple>? selected;
  final bool showViewedMark;
  final Map<String, bool> viewedMap;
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
  final VoidCallback? onSelectionChanged;
  final Future<void> Function(ComicSimple comic)? onRequestRemoveFavourite;
  final bool deleting;

  const ComicList({
    Key? key,
    required this.data,
    this.selected,
    this.showViewedMark = false,
    this.viewedMap = const {},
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
    this.onSelectionChanged,
    this.onRequestRemoveFavourite,
    this.deleting = false,
  }) : super(key: key);

  @override
  State<StatefulWidget> createState() => _ComicListState();
}

class _ComicListState extends State<ComicList> {
  double? _lastScrollPixels;
  final Set<String> _deletingKeys = <String>{};
  final List<Key> _tileKeys = <Key>[];
  final Map<Key, int> _tileIndices = <Key, int>{};

  @override
  void initState() {
    currentPagerViewModeEvent.subscribe(_setState);
    pageColumnEvent.subscribe(_setState);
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
    currentPagerViewModeEvent.unsubscribe(_setState);
    pageColumnEvent.unsubscribe(_setState);
    super.dispose();
  }

  _setState(_) {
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
        crossAxisCount: currentPagerViewMode == PagerViewMode.info
            ? 1
            : pagerColumnNumber,
        coverCacheWidth: null,
      );
    }

    final maxIdx = itemCount - 1;
    final (:crossAxisCount, :rowHeight, :topPadding, :coverW, :coverH) =
        _comicListScrollGeometry(context);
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
      if (widget.selected!.contains(comic)) {
        widget.selected!.remove(comic);
      } else {
        widget.selected!.add(comic);
      }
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
      visualDensity: VisualDensity.compact,
      constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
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
        top: 6,
        right: 6,
        child: Tooltip(
          message: '移除收藏',
          child: Semantics(
            button: true,
            enabled: !widget.deleting,
            label: '移除收藏',
            child: Material(
              key: comicListShelfRemoveButtonKey(comic),
              color: Colors.black.withValues(alpha: 0.56),
              shape: const CircleBorder(),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: widget.deleting
                    ? null
                    : () => unawaited(widget.onRequestRemoveFavourite!(comic)),
                child: const SizedBox(
                  width: 28,
                  height: 28,
                  child: Icon(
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
    ];
  }

  int? _comicIndexForKey(Key key) => _tileIndices[key];

  void _updateTileKeys() {
    // Build only when the feed rebuilds, not inside lazy builders or scrolling.
    // Occurrence distinguishes repeated comics without duplicate sibling keys.
    final occurrences = <(int, String, String), int>{};
    _tileKeys.clear();
    _tileIndices.clear();
    for (var index = 0; index < widget.data.length; index++) {
      final comic = widget.data[index];
      final identity = (comic.id, comic.shelfTargetKey, comic.cover);
      final occurrence = occurrences[identity] ?? 0;
      occurrences[identity] = occurrence + 1;
      final key = ValueKey<((int, String, String), int)>((identity, occurrence));
      _tileKeys.add(key);
      _tileIndices[key] = index;
    }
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
              widget.selected!.contains(comic)
                  ? Icons.check_circle_sharp
                  : Icons.circle_outlined,
              color: Theme.of(context).colorScheme.secondary,
            ),
          ),
        ],
      ),
    ];
  }

  List<Widget> _viewedBadge(ComicSimple comic) {
    if (!widget.showViewedMark || widget.selected != null) {
      return [];
    }
    if (widget.viewedMap[comic.id.toString()] != true) {
      return [];
    }
    return [
      Positioned(
        top: 6,
        right: 6,
        child: Container(
          decoration: const BoxDecoration(
            color: Colors.orange,
            shape: BoxShape.circle,
          ),
          padding: const EdgeInsets.all(4),
          child: const Icon(Icons.visibility, color: Colors.white, size: 14),
        ),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    _updateTileKeys();
    switch (currentPagerViewMode) {
      case PagerViewMode.cover:
        return _buildCoverMode();
      case PagerViewMode.info:
        return _buildInfoMode();
      case PagerViewMode.titleInCover:
        return _buildTitleInCoverMode();
      case PagerViewMode.titleAndCover:
        return _buildTitleAndCoverMode();
    }
  }

  Widget _buildCoverTile(BuildContext context, ComicSimple comic, Key tileKey) {
    return ComicDetailCoverRegion(
      key: tileKey,
      builder:
          (BuildContext context, ComicDetailCoverSourceHandle coverHandle) {
            final deleteMenus = !_useLongPressSelect && widget.selected == null
                ? _buildDeleteMenu(comic)
                : null;
            final card = Card(
              clipBehavior: Clip.antiAlias,
              child: LayoutBuilder(
                builder: (BuildContext context, BoxConstraints constraints) {
                  return ComicDetailCoverSource(
                    handle: coverHandle,
                    borderRadius: kComicDetailCoverTargetRadius,
                    child: ComicImage(
                      url: comic.cover,
                      width: constraints.maxWidth,
                      height: constraints.maxHeight,
                      addLongPressMenus: deleteMenus,
                      enableLongPressMenu: deleteMenus != null,
                      ignoreFormat: true,
                      resizeToDisplay: true,
                      allowErrorRetry: widget.selected == null,
                      cancelWhenInactive: true,
                      onNetworkMetric: widget.onCoverNetworkMetric,
                      onNetworkError: widget.onCoverNetworkError,
                    ),
                  );
                },
              ),
            );
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onLongPress: deleteMenus == null
                  ? _longPressCallbackFor(comic)
                  : null,
              onTap: _tapCallbackFor(comic, coverHandle: coverHandle),
              child: Stack(
                children: [
                  card,
                  ..._viewedBadge(comic),
                  ..._shelfCoverRemoveOverlay(context, comic),
                  ..._selectionOverlay(context, comic),
                ],
              ),
            );
          },
    );
  }

  Widget _buildCoverMode() {
    const double childAspectRatio = coverWidth / coverHeight;
    final itemCount = widget.data.length + (widget.append != null ? 1 : 0);
    if (widget.inScroll) {
      final columnWidth = MediaQuery.sizeOf(context).width / pagerColumnNumber;
      final tileHeight = columnWidth / childAspectRatio;
      final children = <Widget>[
        for (var index = 0; index < widget.data.length; index++)
          SizedBox(
            key: _tileKeys[index],
            width: columnWidth,
            height: tileHeight,
            child: _buildCoverTile(
              context,
              widget.data[index],
              _tileKeys[index],
            ),
          ),
        if (widget.append != null)
          SizedBox(
            width: columnWidth,
            height: tileHeight,
            child: widget.append!,
          ),
      ];
      return Wrap(
        alignment: WrapAlignment.spaceAround,
        crossAxisAlignment: WrapCrossAlignment.center,
        runAlignment: WrapAlignment.spaceBetween,
        children: children,
      );
    }
    final view = GridView.builder(
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: pagerColumnNumber,
        childAspectRatio: childAspectRatio,
      ),
      controller: widget.controller,
      physics: const AlwaysScrollableScrollPhysics(),
      itemCount: itemCount,
      findChildIndexCallback: _comicIndexForKey,
      itemBuilder: (BuildContext context, int index) {
        if (index == widget.data.length) {
          return widget.append!;
        }
        return _buildCoverTile(context, widget.data[index], _tileKeys[index]);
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
                    trailing: _buildInfoShelfRemoveButton(context, comic),
                    onCoverNetworkMetric: widget.onCoverNetworkMetric,
                    onCoverNetworkError: widget.onCoverNetworkError,
                  ),
                  ..._viewedBadge(comic),
                  ..._selectionOverlay(context, comic),
                ],
              ),
            );
          },
    );
  }

  Widget _buildInfoMode() {
    final itemCount = widget.data.length + (widget.append != null ? 1 : 0);
    if (widget.inScroll) {
      return Column(
        children: [
          for (var index = 0; index < widget.data.length; index++)
            _buildInfoTile(context, widget.data[index], _tileKeys[index]),
          if (widget.append != null)
            SizedBox(height: 100, child: widget.append!),
        ],
      );
    }
    final view = ListView.builder(
      controller: widget.controller,
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.only(top: 10, bottom: 10),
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

  Widget _buildTitleInCoverTile(
    BuildContext context,
    ComicSimple comic,
    Key tileKey,
  ) {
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
                  Card(
                    child: LayoutBuilder(
                      builder:
                          (BuildContext context, BoxConstraints constraints) {
                            final Widget image = ComicDetailCoverSource(
                              handle: coverHandle,
                              borderRadius: kComicDetailCoverTargetRadius,
                              child: ComicImage(
                                url: comic.cover,
                                width: constraints.maxWidth,
                                height: constraints.maxHeight,
                                addLongPressMenus: deleteMenus,
                                enableLongPressMenu: deleteMenus != null,
                                resizeToDisplay: true,
                                allowErrorRetry: widget.selected == null,
                                cancelWhenInactive: true,
                                onNetworkMetric: widget.onCoverNetworkMetric,
                                onNetworkError: widget.onCoverNetworkError,
                              ),
                            );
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
                                      "${comic.title}\n",
                                      maxLines: 2,
                                      textAlign: TextAlign.center,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        height: 1.3,
                                      ),
                                      strutStyle: const StrutStyle(height: 1.3),
                                    ),
                                  ),
                                ),
                              ],
                            );
                          },
                    ),
                  ),
                  ..._viewedBadge(comic),
                  ..._shelfCoverRemoveOverlay(context, comic),
                  ..._selectionOverlay(context, comic),
                ],
              ),
            );
          },
    );
  }

  Widget _buildTitleInCoverMode() {
    const double childAspectRatio = coverWidth / coverHeight;
    final itemCount = widget.data.length + (widget.append != null ? 1 : 0);
    if (widget.inScroll) {
      final columnWidth = MediaQuery.sizeOf(context).width / pagerColumnNumber;
      final tileHeight = columnWidth / childAspectRatio;
      final children = <Widget>[
        for (var index = 0; index < widget.data.length; index++)
          SizedBox(
            key: _tileKeys[index],
            width: columnWidth,
            height: tileHeight,
            child: _buildTitleInCoverTile(
              context,
              widget.data[index],
              _tileKeys[index],
            ),
          ),
        if (widget.append != null)
          SizedBox(
            width: columnWidth,
            height: tileHeight,
            child: widget.append!,
          ),
      ];
      return Wrap(
        alignment: WrapAlignment.spaceAround,
        crossAxisAlignment: WrapCrossAlignment.center,
        runAlignment: WrapAlignment.spaceBetween,
        children: children,
      );
    }
    final view = GridView.builder(
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: pagerColumnNumber,
        childAspectRatio: childAspectRatio,
      ),
      controller: widget.controller,
      physics: const AlwaysScrollableScrollPhysics(),
      itemCount: itemCount,
      findChildIndexCallback: _comicIndexForKey,
      itemBuilder: (BuildContext context, int index) {
        if (index == widget.data.length) {
          return widget.append!;
        }
        return _buildTitleInCoverTile(
          context,
          widget.data[index],
          _tileKeys[index],
        );
      },
    );
    return _wrapScrollListener(view);
  }

  Widget _buildTitleAndCoverTile(
    BuildContext context,
    ComicSimple comic,
    double width,
    double height,
    Key tileKey,
  ) {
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
                  Column(
                    children: [
                      SizedBox(
                        width: width,
                        height: height,
                        child: Card(
                          child: LayoutBuilder(
                            builder:
                                (
                                  BuildContext context,
                                  BoxConstraints constraints,
                                ) {
                                  return ComicDetailCoverSource(
                                    handle: coverHandle,
                                    borderRadius: kComicDetailCoverTargetRadius,
                                    child: ComicImage(
                                      url: comic.cover,
                                      width: constraints.maxWidth,
                                      height: constraints.maxHeight,
                                      addLongPressMenus: deleteMenus,
                                      enableLongPressMenu: deleteMenus != null,
                                      ignoreFormat: true,
                                      resizeToDisplay: true,
                                      allowErrorRetry: widget.selected == null,
                                      cancelWhenInactive: true,
                                      onNetworkMetric:
                                          widget.onCoverNetworkMetric,
                                      onNetworkError:
                                          widget.onCoverNetworkError,
                                    ),
                                  );
                                },
                          ),
                        ),
                      ),
                      Container(
                        width: width,
                        height: 50,
                        padding: const EdgeInsets.only(
                          left: 5,
                          right: 5,
                          bottom: 10,
                        ),
                        child: CcText(
                          "${comic.title}\n",
                          maxLines: 2,
                          textAlign: TextAlign.center,
                          style: const TextStyle(height: 1.3),
                          strutStyle: const StrutStyle(height: 1.3),
                        ),
                      ),
                    ],
                  ),
                  ..._viewedBadge(comic),
                  ..._shelfCoverRemoveOverlay(context, comic),
                  ..._selectionOverlay(context, comic),
                ],
              ),
            );
          },
    );
  }

  Widget _buildTitleAndCoverMode() {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final width = (screenWidth - 20) / pagerColumnNumber;
    final double height = width * coverHeight / coverWidth;
    final itemCount = widget.data.length + (widget.append != null ? 1 : 0);
    if (widget.inScroll) {
      final widgets = <Widget>[
        for (var index = 0; index < widget.data.length; index++)
          _buildTitleAndCoverTile(
            context,
            widget.data[index],
            width,
            height,
            _tileKeys[index],
          ),
        if (widget.append != null) widget.append!,
      ];
      return Wrap(
        alignment: WrapAlignment.spaceAround,
        crossAxisAlignment: WrapCrossAlignment.center,
        runAlignment: WrapAlignment.spaceBetween,
        children: widgets,
      );
    }
    final view = GridView.builder(
      controller: widget.controller,
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(10.0),
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: pagerColumnNumber,
        mainAxisExtent: height + 50,
      ),
      itemCount: itemCount,
      findChildIndexCallback: _comicIndexForKey,
      itemBuilder: (BuildContext context, int index) {
        if (index == widget.data.length) {
          return widget.append!;
        }
        return _buildTitleAndCoverTile(
          context,
          widget.data[index],
          width,
          height,
          _tileKeys[index],
        );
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
          values: [...menus.map((e) => e.name), "取消"],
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
