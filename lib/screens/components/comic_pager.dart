import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart' show listEquals, visibleForTesting;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:wnacg/basic/bounded_batch_runner.dart';
import 'package:wnacg/basic/commons.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/basic/entities.dart';

import '../../configs/content_convert.dart';
import '../../configs/feed_network.dart';
import '../../configs/host.dart' show chooseHost;
import '../../configs/pager_controller_mode.dart';
import '../../configs/show_viewed_mark.dart';
import '../../configs/themes.dart' show appShouldReduceMotion;
import '../../lab/shelf/later_controller.dart';
import 'comic_list.dart';
import 'comic_quick_action_sheet.dart';
import 'content_error.dart';
import 'error_types.dart';
import 'feed_prefetch_controller.dart';
import 'skeleton_loader.dart' show ComicFeedSkeleton, SkeletonContentSwitcher;
import '../update_position_store.dart';

const String _historyDeleteMenuName = '删除此条历史记录';
const Key comicPagerEmptyKey = Key('COMIC_PAGER_EMPTY');
const Key comicPagerRetryKey = Key('COMIC_PAGER_RETRY');
const Key comicPagerSwitchMirrorKey = Key('COMIC_PAGER_SWITCH_MIRROR');
const Key comicPagerLoadMoreKey = Key('COMIC_PAGER_LOAD_MORE');
const Key comicPagerMoveActionKey = Key('COMIC_PAGER_MOVE_ACTION');
const Key comicPagerBatchFavoriteActionKey = Key(
  'COMIC_PAGER_BATCH_FAVORITE_ACTION',
);
const Key comicPagerBatchLaterActionKey = Key('COMIC_PAGER_BATCH_LATER_ACTION');
const Key comicPagerClearFilterButtonKey = Key(
  'COMIC_PAGER_CLEAR_FILTER_BUTTON',
);
const Key comicPagerFilterEmptyViewKey = Key('COMIC_PAGER_FILTER_EMPTY_VIEW');
const Key comicPagerFilterEmptyLoadNextButtonKey = Key(
  'COMIC_PAGER_FILTER_EMPTY_LOAD_NEXT_BUTTON',
);
const Key comicPagerFilterEmptyErrorKey = Key('COMIC_PAGER_FILTER_EMPTY_ERROR');
const double comicPagerBackToTopScrollThresholdPx = 160;

// An actual offline -> known-online edge permits one foreground attempt. A
// failed automatic attempt cannot arm itself again; only a manual action can.
@visibleForTesting
bool pagerNetworkRecoveryEdge({
  required bool armed,
  required FeedNetworkKind? before,
  required FeedNetworkKind after,
}) =>
    armed &&
    before == FeedNetworkKind.offline &&
    (after == FeedNetworkKind.wifi || after == FeedNetworkKind.mobile);

@visibleForTesting
class PagerNetworkRecovery {
  bool armed = false;
  bool pending = false;

  void failed({required bool network, bool automatic = false}) {
    clear();
    armed = network && !automatic;
  }

  void observe(
    FeedNetworkKind? before,
    FeedNetworkKind after, {
    bool foreground = true,
  }) {
    if (!foreground) {
      pending = false;
      return;
    }
    if (pagerNetworkRecoveryEdge(armed: armed, before: before, after: after)) {
      pending = true;
    }
  }

  bool take() {
    if (!armed || !pending) return false;
    clear();
    return true;
  }

  void clear() {
    armed = false;
    pending = false;
  }
}

Widget _incrementalRetry(Object error, VoidCallback retry) {
  final network = errorType('$error') == errorTypeNetwork;
  return Padding(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
    child: TextButton.icon(
      key: comicPagerRetryKey,
      onPressed: retry,
      icon: Icon(network ? Icons.wifi_off_rounded : Icons.refresh, size: 18),
      label: Text(network ? '连接中断，已保留当前位置 · 点击重试' : '加载失败 · 点击重试'),
    ),
  );
}

@visibleForTesting
bool pagerNetworkAllowsPrefetch(FeedNetworkPolicy policy) => policy.eager;

/// Supplies isolated dependencies for real pager widget tests. Production
/// callers leave this unset and use their existing queue, policy and covers.
/// Keep the same instance for the lifetime of a mounted pager; its network
/// policy is bound once to the pager's listener lifecycle.
@visibleForTesting
class ComicPagerTestDependencies {
  final Future<void> Function(List<ComicSimple>) enqueue;
  final FeedNetworkPolicy networkPolicy;

  /// Replaces cover rendering in the cover/tiled modes, not detail rows.
  final Widget Function(BuildContext, ComicSimple) coverBuilder;
  final UpdatePositionStore? updatePositionStore;

  const ComicPagerTestDependencies({
    required this.enqueue,
    required this.networkPolicy,
    required this.coverBuilder,
    this.updatePositionStore,
  });
}

class ComicPagerPositionSnapshot {
  final int page;
  final int comicId;
  final String comicTitle;
  final int indexInPage;
  final double scrollOffset;

  const ComicPagerPositionSnapshot({
    required this.page,
    required this.comicId,
    required this.comicTitle,
    required this.indexInPage,
    required this.scrollOffset,
  });
}

class ComicPagerRestoreTarget {
  final int page;
  final int? comicId;
  final int indexInPage;

  /// Updates markers must never silently resolve to a different work. Ranking
  /// bookmarks retain their existing explicit page/index fallback by default.
  final bool requireComicId;

  const ComicPagerRestoreTarget({
    required this.page,
    this.comicId,
    this.indexInPage = 0,
    this.requireComicId = false,
  });
}

abstract interface class _ComicPagerPositionDelegate {
  ComicPagerPositionSnapshot? captureCurrentPosition();
  Future<bool> restorePosition(
    ComicPagerRestoreTarget target, {
    required bool reduceMotion,
  });
  Future<void> refreshFirstPage({bool silent = false});
}

/// Optional viewport controls. Nothing is stored or fetched automatically.
class ComicPagerController {
  final ValueNotifier<bool> showBackToTop = ValueNotifier<bool>(false);
  _ComicPagerPositionDelegate? _delegate;
  bool _disposed = false;
  bool _publishing = false;
  bool _nextVisibility = false;

  void _attach(_ComicPagerPositionDelegate delegate) {
    if (_disposed) return;
    _delegate = delegate;
    _showFor(delegate, false);
  }

  void _detach(_ComicPagerPositionDelegate delegate) {
    if (_delegate != delegate) return;
    _showFor(delegate, false);
    _delegate = null;
  }

  void _showFor(_ComicPagerPositionDelegate delegate, bool visible) {
    if (_disposed || _delegate != delegate) return;
    _nextVisibility = visible;
    if (_publishing || showBackToTop.value == visible) return;
    _publishing = true;
    // Attachment and metrics can change in layout. Update only the button.
    final binding = WidgetsBinding.instance;
    binding.addPostFrameCallback((_) {
      _publishing = false;
      if (!_disposed) showBackToTop.value = _nextVisibility;
    });
    binding.ensureVisualUpdate();
  }

  ComicPagerPositionSnapshot? captureCurrentPosition() =>
      _delegate?.captureCurrentPosition();

  Future<bool> restorePosition(
    ComicPagerRestoreTarget target, {
    bool reduceMotion = false,
  }) async =>
      await _delegate?.restorePosition(target, reduceMotion: reduceMotion) ??
      false;

  Future<void> refreshFirstPage({bool silent = false}) async {
    await _delegate?.refreshFirstPage(silent: silent);
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _delegate = null;
    showBackToTop.dispose();
  }
}

/// Shared compact Material 3 back-to-top floating action button wired to
/// [ComicPagerController.showBackToTop].
class ComicPagerBackToTopButton extends StatefulWidget {
  final ComicPagerController controller;
  final Key? buttonKey;
  final String tooltip;
  final bool enabled;
  final Future<void> Function()? onPressed;

  const ComicPagerBackToTopButton({
    super.key,
    required this.controller,
    this.buttonKey,
    this.tooltip = '回到顶部',
    this.enabled = true,
    this.onPressed,
  });

  @override
  State<ComicPagerBackToTopButton> createState() =>
      _ComicPagerBackToTopButtonState();
}

class _ComicPagerBackToTopButtonState extends State<ComicPagerBackToTopButton> {
  Object? _activeReturn;

  @override
  void didUpdateWidget(covariant ComicPagerBackToTopButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      _activeReturn = null;
    }
  }

  Future<void> _handlePressed() async {
    if (!widget.enabled || _activeReturn != null) return;
    final request = Object();
    final customOnPressed = widget.onPressed;
    final controller = widget.controller;
    final reduceMotion = appShouldReduceMotion(context);
    setState(() {
      _activeReturn = request;
    });
    try {
      if (customOnPressed != null) {
        await customOnPressed();
      } else {
        await controller.restorePosition(
          const ComicPagerRestoreTarget(page: 1),
          reduceMotion: reduceMotion,
        );
      }
    } catch (_) {
      // An interrupted viewport must not leave the button disabled.
    } finally {
      if (mounted && identical(_activeReturn, request)) {
        setState(() {
          _activeReturn = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: widget.controller.showBackToTop,
      builder: (BuildContext context, bool show, Widget? _) {
        if (!show) {
          return const SizedBox.shrink();
        }
        return FloatingActionButton.small(
          key: widget.buttonKey,
          heroTag: null,
          tooltip: widget.tooltip,
          onPressed: (!widget.enabled || _activeReturn != null)
              ? null
              : () => unawaited(_handlePressed()),
          child: const Icon(Icons.vertical_align_top_rounded),
        );
      },
    );
  }
}

// Both pager modes use the existing geometry and ignore only notifications
// generated by explicit programmatic position moves, not ordinary scrolling.
class _ComicPagerViewport {
  final ScrollController scroll;
  bool moving = false;

  _ComicPagerViewport(this.scroll);

  ScrollPosition? get position =>
      scroll.positions.length == 1 && scroll.position.hasContentDimensions
      ? scroll.position
      : null;

  int visibleIndex(BuildContext context, int length) =>
      comicListIndexAtOffset(context, position?.pixels ?? 0.0, length);

  bool isPastTop(int? firstPage) =>
      firstPage != null &&
      (firstPage > 1 ||
          (position?.pixels ?? 0.0) > comicPagerBackToTopScrollThresholdPx);

  Future<bool> reveal(
    BuildContext context,
    int itemIndex, {
    required bool Function() stillCurrent,
    required bool reduceMotion,
  }) async {
    await WidgetsBinding.instance.endOfFrame;
    if (!context.mounted || !stillCurrent()) return false;
    final pos = position;
    if (pos == null) return false;
    final offset = comicListOffsetAtIndex(
      context,
      itemIndex,
    ).clamp(pos.minScrollExtent, pos.maxScrollExtent).toDouble();
    if ((pos.pixels - offset).abs() < 1) return true;
    moving = true;
    try {
      if (reduceMotion || MediaQuery.disableAnimationsOf(context)) {
        pos.jumpTo(offset);
      } else {
        await pos.animateTo(
          offset,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
        );
      }
      final pixels = position?.pixels;
      return stillCurrent() && pixels != null && (pixels - offset).abs() < 1;
    } finally {
      moving = false;
    }
  }
}

/// Result returned by [ComicPager.onDeleteItems] indicating which items were
/// removed on the backing store and which failed and must be retained in UI.
class ComicDeleteResult {
  final List<ComicSimple> removed;
  final List<ComicSimple> failed;
  final Object? lastError;
  final int missingTargetCount;
  final String? failureMessage;

  const ComicDeleteResult({
    required this.removed,
    this.failed = const <ComicSimple>[],
    this.lastError,
    this.missingTargetCount = 0,
    this.failureMessage,
  });
}

/// Result returned by [ComicPager.onMoveItems] indicating which items were
/// moved out of the current list, assigned in-place, or failed.
class ComicMoveResult {
  final List<ComicSimple> moved;
  final List<ComicSimple> assigned;
  final List<ComicSimple> failed;
  final bool cancelled;
  final String? message;
  final Object? lastError;
  final int missingTargetCount;
  final String? failureMessage;

  const ComicMoveResult({
    this.moved = const <ComicSimple>[],
    this.assigned = const <ComicSimple>[],
    this.failed = const <ComicSimple>[],
    this.cancelled = false,
    this.message,
    this.lastError,
    this.missingTargetCount = 0,
    this.failureMessage,
  });

  const ComicMoveResult.cancelled({this.message})
    : moved = const <ComicSimple>[],
      assigned = const <ComicSimple>[],
      failed = const <ComicSimple>[],
      cancelled = true,
      lastError = null,
      missingTargetCount = 0,
      failureMessage = null;
}

String _comicItemKey(ComicSimple item) => '${item.id}:${item.shelfTargetKey}';

const double _kPagerBarHeight = 44.0;
const double _kPagerBarMaxTextScaleFactor = 1.25;

Widget _buildPagerBarAction({
  required String label,
  required VoidCallback? onTap,
  Color? color,
  FontWeight? fontWeight,
  bool compact = false,
  bool tight = false,
  Key? key,
}) {
  final double minWidth = tight ? 32 : (compact ? 40 : 44);
  final double horizontalPadding = tight ? 3 : (compact ? 6 : 8);
  return InkWell(
    key: key,
    borderRadius: BorderRadius.circular(6),
    onTap: onTap,
    child: ConstrainedBox(
      constraints: BoxConstraints(
        minWidth: minWidth,
        minHeight: _kPagerBarHeight,
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
        child: Center(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: color,
              fontWeight: fontWeight,
              fontSize: tight ? 12 : 13,
            ),
          ),
        ),
      ),
    ),
  );
}

PreferredSize _buildSharedPagerBar(
  BuildContext context, {
  required List<Widget> children,
}) {
  return PreferredSize(
    preferredSize: const Size.fromHeight(_kPagerBarHeight),
    child: MediaQuery.withClampedTextScaling(
      maxScaleFactor: _kPagerBarMaxTextScaleFactor,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              width: .5,
              style: BorderStyle.solid,
              color: Theme.of(context).dividerColor,
            ),
          ),
        ),
        child: SizedBox(
          height: _kPagerBarHeight,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: children,
          ),
        ),
      ),
    ),
  );
}

Widget _buildPageCounterControl(
  BuildContext context, {
  required String label,
  required bool sequentialOnly,
  required VoidCallback onTap,
}) {
  if (sequentialOnly) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: Align(
        alignment: Alignment.centerLeft,
        widthFactor: 1.0,
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 13),
        ),
      ),
    );
  }
  final theme = Theme.of(context);
  final isDark = theme.brightness == Brightness.dark;
  final pillColor = theme.colorScheme.onSurface.withValues(
    alpha: isDark ? 0.10 : 0.06,
  );
  final chevronColor = theme.colorScheme.onSurface.withValues(alpha: 0.70);
  return InkWell(
    borderRadius: BorderRadius.circular(18),
    onTap: onTap,
    child: ConstrainedBox(
      constraints: const BoxConstraints(
        minWidth: 44,
        minHeight: _kPagerBarHeight,
      ),
      child: Center(
        widthFactor: 1.0,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: pillColor,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13),
                ),
              ),
              const SizedBox(width: 2),
              Icon(
                Icons.keyboard_arrow_down_rounded,
                size: 16,
                color: chevronColor,
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

Future<int?> _showPageJumpDialog(
  BuildContext context, {
  required int currentPage,
  required int maxPage,
}) {
  final effectiveMaxPage = math.max(1, maxPage);
  final effectiveCurrent = currentPage.clamp(1, effectiveMaxPage);
  return showDialog<int>(
    context: context,
    builder: (context) => _PageJumpDialog(
      initialPage: effectiveCurrent,
      maxPage: effectiveMaxPage,
    ),
  );
}

class _PageJumpDialog extends StatefulWidget {
  final int initialPage;
  final int maxPage;

  const _PageJumpDialog({required this.initialPage, required this.maxPage});

  @override
  State<_PageJumpDialog> createState() => _PageJumpDialogState();
}

class _PageJumpDialogState extends State<_PageJumpDialog> {
  late final TextEditingController _controller;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    final initialText = widget.initialPage.toString();
    _controller = TextEditingController(text: initialText)
      ..selection = TextSelection(
        baseOffset: 0,
        extentOffset: initialText.length,
      );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final text = _controller.text.trim();
    final page = int.tryParse(text);
    if (page == null || page < 1 || page > widget.maxPage) {
      setState(() {
        _errorText = '请输入 1 - ${widget.maxPage} 之间的页码';
      });
      return;
    }
    Navigator.of(context).pop(page);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('跳转页码'),
      content: TextField(
        controller: _controller,
        autofocus: true,
        keyboardType: TextInputType.number,
        textInputAction: TextInputAction.done,
        inputFormatters: <TextInputFormatter>[
          FilteringTextInputFormatter.digitsOnly,
        ],
        decoration: InputDecoration(
          helperText: '有效范围：1 - ${widget.maxPage} 页',
          errorText: _errorText,
        ),
        onChanged: (_) {
          if (_errorText != null) {
            setState(() {
              _errorText = null;
            });
          }
        },
        onSubmitted: (_) => _submit(),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () {
            Navigator.of(context).pop();
          },
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _submit, child: const Text('确定')),
      ],
    );
  }
}

/// Shared filter-empty recovery scaffold rendered when all loaded comics are
/// hidden by local filters, feed exclusions, or search tag exclusions.
///
/// When [filterContext] is `null`, omits the pagination button and error text
/// while preserving [AlwaysScrollableScrollPhysics] for pull-to-refresh.
class ComicFilterEmptyScaffold extends StatelessWidget {
  final ComicPagerFilterEmptyContext? filterContext;
  final String titleText;
  final String subtitleText;
  final Widget? secondaryAction;
  final double secondaryActionSpacing;
  final Key? scrollViewKey;
  final Key? errorKey;
  final Key? loadNextButtonKey;

  const ComicFilterEmptyScaffold({
    super.key,
    this.filterContext,
    required this.titleText,
    required this.subtitleText,
    this.secondaryAction,
    this.secondaryActionSpacing = 12,
    this.scrollViewKey,
    this.errorKey,
    this.loadNextButtonKey,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final iconColor = colors.onSurface.withValues(alpha: 0.55);
    final pagerContext = filterContext;
    final hasMorePages = pagerContext?.hasMorePages ?? false;
    final isLoadingNextPage = pagerContext?.isLoadingNextPage ?? false;
    final hasError = pagerContext?.loadNextPageError != null;
    final action = secondaryAction;
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        return SingleChildScrollView(
          key: scrollViewKey,
          physics: const AlwaysScrollableScrollPhysics(),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: constraints.maxHeight),
            child: Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 24,
                  vertical: 28,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 64,
                      height: 64,
                      decoration: BoxDecoration(
                        color: colors.surfaceContainerLow,
                        shape: BoxShape.circle,
                      ),
                      alignment: Alignment.center,
                      child: Icon(
                        Icons.filter_alt_off_outlined,
                        size: 32,
                        color: iconColor,
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      titleText,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.titleMedium,
                    ),
                    const SizedBox(height: 6),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 280),
                      child: Text(
                        subtitleText,
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ),
                    if (hasError) ...[
                      const SizedBox(height: 10),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 280),
                        child: Text(
                          '加载下一页失败，请检查网络后重试。',
                          key: errorKey,
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.error,
                          ),
                        ),
                      ),
                    ],
                    if (hasMorePages || action != null) ...[
                      const SizedBox(height: 20),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 260),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (hasMorePages) ...[
                              SizedBox(
                                width: double.infinity,
                                child: FilledButton(
                                  key: loadNextButtonKey,
                                  style: FilledButton.styleFrom(
                                    minimumSize: const Size(
                                      double.infinity,
                                      44,
                                    ),
                                  ),
                                  onPressed: isLoadingNextPage
                                      ? null
                                      : pagerContext?.onLoadNextPage,
                                  child: isLoadingNextPage
                                      ? const Row(
                                          mainAxisSize: MainAxisSize.min,
                                          mainAxisAlignment:
                                              MainAxisAlignment.center,
                                          children: [
                                            SizedBox(
                                              width: 16,
                                              height: 16,
                                              child: CircularProgressIndicator(
                                                strokeWidth: 2,
                                              ),
                                            ),
                                            SizedBox(width: 8),
                                            Flexible(
                                              child: Text(
                                                '正在加载下一页…',
                                                textAlign: TextAlign.center,
                                              ),
                                            ),
                                          ],
                                        )
                                      : Row(
                                          mainAxisSize: MainAxisSize.min,
                                          mainAxisAlignment:
                                              MainAxisAlignment.center,
                                          children: [
                                            Flexible(
                                              child: Text(
                                                hasError ? '重试加载下一页' : '加载下一页',
                                                textAlign: TextAlign.center,
                                              ),
                                            ),
                                            const SizedBox(width: 6),
                                            Icon(
                                              hasError
                                                  ? Icons.refresh_rounded
                                                  : Icons
                                                        .arrow_downward_rounded,
                                              size: 18,
                                            ),
                                          ],
                                        ),
                                ),
                              ),
                              if (action != null)
                                SizedBox(height: secondaryActionSpacing),
                            ],
                            ?action,
                          ],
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
  }
}

Widget _buildFilterEmptyView(
  BuildContext context, {
  required String title,
  required ComicPagerFilterEmptyContext filterContext,
  VoidCallback? onClearFilter,
}) {
  final totalLoadedCount = filterContext.totalLoadedCount;
  final loadedPages = filterContext.loadedPages;
  final maxPage = filterContext.maxPage;
  final hasMorePages = filterContext.hasMorePages;
  final subtitleText = maxPage > 1
      ? (hasMorePages
            ? '已加载 $loadedPages / $maxPage 页（共 $totalLoadedCount 项），可继续加载下一页或清除筛选条件。'
            : '已加载全部 $loadedPages / $maxPage 页（共 $totalLoadedCount 项），当前筛选条件下暂无匹配内容，可清除筛选查看全部。')
      : '当前已加载 $totalLoadedCount 项，暂无匹配内容，可清除筛选查看全部。';
  return ComicFilterEmptyScaffold(
    filterContext: filterContext,
    titleText: title,
    subtitleText: subtitleText,
    scrollViewKey: comicPagerFilterEmptyViewKey,
    errorKey: comicPagerFilterEmptyErrorKey,
    loadNextButtonKey: comicPagerFilterEmptyLoadNextButtonKey,
    secondaryActionSpacing: 10,
    secondaryAction: onClearFilter == null
        ? null
        : SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              key: comicPagerClearFilterButtonKey,
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(double.infinity, 44),
              ),
              onPressed: onClearFilter,
              icon: const Icon(Icons.clear, size: 18),
              label: const Text('清除筛选'),
            ),
          ),
  );
}

Widget _buildEmptyListView(
  BuildContext context, {
  required String title,
  required Future<void> Function() onRefresh,
}) {
  final iconColor = Theme.of(
    context,
  ).colorScheme.onSurface.withValues(alpha: 0.45);
  return LayoutBuilder(
    builder: (BuildContext context, BoxConstraints constraints) {
      return SingleChildScrollView(
        key: comicPagerEmptyKey,
        physics: const AlwaysScrollableScrollPhysics(),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: constraints.maxHeight),
          child: Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 28),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.inbox_outlined, size: 52, color: iconColor),
                  const SizedBox(height: 12),
                  Text(
                    title,
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    onPressed: () => unawaited(onRefresh()),
                    icon: const Icon(Icons.refresh, size: 18),
                    label: const Text('点击刷新'),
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

Widget _buildFullErrorView(
  BuildContext context, {
  required Object? error,
  required VoidCallback onRetry,
  VoidCallback? onSwitchMirror,
}) {
  final failure = firstLoadFailureCopy(error);
  final isNetworkError = failure?.isNetwork ?? false;
  final message = failure?.message ?? '加载失败';
  final showSwitchMirror =
      onSwitchMirror != null && isMirrorSwitchableError(error);
  final iconColor = Theme.of(
    context,
  ).colorScheme.onSurface.withValues(alpha: 0.55);
  return LayoutBuilder(
    builder: (BuildContext context, BoxConstraints constraints) {
      return SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: constraints.maxHeight),
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                InkWell(
                  key: comicPagerRetryKey,
                  borderRadius: BorderRadius.circular(12),
                  onTap: onRetry,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 24,
                      vertical: 28,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          isNetworkError
                              ? Icons.wifi_off_rounded
                              : Icons.sync_problem_rounded,
                          size: 52,
                          color: iconColor,
                        ),
                        const SizedBox(height: 12),
                        Text(
                          message,
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '(点击重试)',
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                ),
                if (showSwitchMirror) ...[
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    key: comicPagerSwitchMirrorKey,
                    onPressed: onSwitchMirror,
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(48, 44),
                    ),
                    icon: const Icon(Icons.swap_horiz_rounded, size: 18),
                    label: const Text('切换分流'),
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    },
  );
}

Future<ComicDeleteResult> _runDefaultDelete({
  required List<ComicSimple> items,
  required bool isHistoryPager,
}) async {
  if (isHistoryPager) {
    if (items.isEmpty) {
      return const ComicDeleteResult(
        removed: <ComicSimple>[],
        failed: <ComicSimple>[],
      );
    }
    try {
      await methods.clearHistoryByIds(items.map((item) => item.id));
      return ComicDeleteResult(
        removed: List<ComicSimple>.of(items),
        failed: const <ComicSimple>[],
      );
    } catch (e) {
      return ComicDeleteResult(
        removed: const <ComicSimple>[],
        failed: List<ComicSimple>.of(items),
        lastError: e,
      );
    }
  }
  final removed = <ComicSimple>[];
  final failed = <ComicSimple>[];
  Object? lastError;
  final outcomes =
      await runBoundedBatchMutations<
        ComicSimple,
        ({bool removed, Object? error})
      >(
        items,
        concurrency: defaultBatchMutationConcurrency,
        task: (item) async {
          if (item.favouriteId <= 0) {
            return (removed: false, error: null);
          }
          try {
            await methods.deleteFavourite(item.favouriteId);
            return (removed: true, error: null);
          } catch (e) {
            return (removed: false, error: e);
          }
        },
      );
  for (var i = 0; i < items.length; i++) {
    final outcome = outcomes[i];
    if (outcome == null) {
      continue;
    }
    final item = items[i];
    if (outcome.removed) {
      removed.add(item);
    } else {
      if (outcome.error != null) {
        lastError = outcome.error;
      }
      failed.add(item);
    }
  }
  return ComicDeleteResult(
    removed: removed,
    failed: failed,
    lastError: lastError,
  );
}

@visibleForTesting
Future<ComicDeleteResult> runDefaultDeleteForTest({
  required List<ComicSimple> items,
  required bool isHistoryPager,
}) => _runDefaultDelete(items: items, isHistoryPager: isHistoryPager);

class _PrefetchedPageEntry {
  final int pageNumber;
  final int loadVersion;
  final int prefetchEpoch;
  final FetchComicResult response;
  final Map<String, bool>? viewedMarks;

  const _PrefetchedPageEntry({
    required this.pageNumber,
    required this.loadVersion,
    required this.prefetchEpoch,
    required this.response,
    required this.viewedMarks,
  });
}

class _InFlightPagePrefetch {
  final int pageNumber;
  final int loadVersion;
  final int prefetchEpoch;
  final Future<_PrefetchedPageEntry> future;
  int? adoptedLoadVersion;

  _InFlightPagePrefetch({
    required this.pageNumber,
    required this.loadVersion,
    required this.prefetchEpoch,
    required this.future,
  });
}

_InFlightPagePrefetch _createInFlightPagePrefetch({
  required int pageNumber,
  required int loadVersion,
  required int prefetchEpoch,
  required Future<FetchComicResult> pageFuture,
  required Stopwatch stopwatch,
  required bool Function(int? adoptedLoadVersion) isStillCurrent,
  required void Function(Duration elapsed) onPageSuccess,
  required Future<Map<String, bool>?> Function(List<ComicSimple> comics)
  fetchViewedMarks,
}) {
  late final _InFlightPagePrefetch flight;
  final entryFuture = () async {
    final response = await pageFuture;
    stopwatch.stop();
    if (!isStillCurrent(flight.adoptedLoadVersion)) {
      return _PrefetchedPageEntry(
        pageNumber: pageNumber,
        loadVersion: loadVersion,
        prefetchEpoch: prefetchEpoch,
        response: response,
        viewedMarks: null,
      );
    }
    onPageSuccess(stopwatch.elapsed);
    final viewedMarks = await fetchViewedMarks(response.comics);
    return _PrefetchedPageEntry(
      pageNumber: pageNumber,
      loadVersion: loadVersion,
      prefetchEpoch: prefetchEpoch,
      response: response,
      viewedMarks: viewedMarks,
    );
  }();
  flight = _InFlightPagePrefetch(
    pageNumber: pageNumber,
    loadVersion: loadVersion,
    prefetchEpoch: prefetchEpoch,
    future: entryFuture,
  );
  return flight;
}

List<ComicSimple>? _nextSelectionAfterDelete({
  required List<ComicSimple> selected,
  required List<ComicSimple> currentData,
  required Set<String> removedKeys,
  required Set<String> failedKeys,
  required bool stale,
}) {
  if (stale) {
    final remaining = selected
        .where((item) => !removedKeys.contains(_comicItemKey(item)))
        .toList();
    if (remaining.length == selected.length) {
      return selected;
    }
    return remaining.isEmpty ? null : remaining;
  }
  if (failedKeys.isEmpty) {
    return null;
  }
  final remaining = currentData
      .where((item) => failedKeys.contains(_comicItemKey(item)))
      .toList();
  return remaining.isEmpty ? null : remaining;
}

void _showDeleteResultToast(
  BuildContext context, {
  required int removedCount,
  required int failedCount,
  required bool isBatch,
  required bool isHistoryPager,
  bool isShelfRemove = false,
  int missingTargetCount = 0,
  String? failureMessage,
}) {
  if (missingTargetCount > 0) {
    if (removedCount == 0 && missingTargetCount == failedCount) {
      defaultToast(
        context,
        failedCount == 1
            ? '无法识别该作品的收藏移除标识，未能移除，已保留'
            : '有 $missingTargetCount 项缺少有效的收藏移除标识，未能移除，已保留',
      );
    } else if (removedCount > 0 && missingTargetCount == failedCount) {
      defaultToast(
        context,
        '已移除 $removedCount 项收藏，$missingTargetCount 项缺少有效的收藏移除标识，已保留',
      );
    } else if (removedCount > 0) {
      defaultToast(
        context,
        '已移除 $removedCount 项收藏，$failedCount 项未移除（含 $missingTargetCount 项缺少移除标识），已保留',
      );
    } else {
      defaultToast(context, '移除收藏失败，已保留所选项（含 $missingTargetCount 项缺少移除标识）');
    }
    return;
  }
  if (isShelfRemove) {
    if (removedCount > 0 && failedCount == 0) {
      defaultToast(context, isBatch ? '已移除 $removedCount 项收藏' : '已移除收藏');
    } else if (removedCount > 0 && failedCount > 0) {
      defaultToast(context, '已移除 $removedCount 项收藏，$failedCount 项失败已保留');
    } else if (failedCount > 0) {
      defaultToast(
        context,
        failureMessage ?? (isBatch ? '移除收藏失败，已保留所选项' : '移除收藏失败，已保留该项'),
      );
    }
    return;
  }
  if (removedCount > 0 && failedCount == 0) {
    defaultToast(
      context,
      isBatch ? '已删除 $removedCount 项' : (isHistoryPager ? '已删除历史记录' : '已删除收藏'),
    );
  } else if (removedCount > 0 && failedCount > 0) {
    defaultToast(context, '已删除 $removedCount 项，$failedCount 项失败已保留');
  } else if (failedCount > 0) {
    defaultToast(
      context,
      failureMessage ?? (isBatch ? '删除失败，已保留所选项' : '删除失败，已保留该项'),
    );
  }
}

void _showMoveResultToast(
  BuildContext context, {
  required int movedCount,
  required int assignedCount,
  required int failedCount,
  String? message,
  String? failureMessage,
}) {
  if (message != null && message.isNotEmpty) {
    defaultToast(context, message);
    return;
  }
  final succeededCount = movedCount + assignedCount;
  if (succeededCount > 0 && failedCount == 0) {
    defaultToast(
      context,
      movedCount > 0 ? '已移动 $movedCount 项' : '已加入目标收藏夹（$assignedCount 项）',
    );
  } else if (succeededCount > 0 && failedCount > 0) {
    defaultToast(
      context,
      movedCount > 0
          ? '已移动 $movedCount 项，$failedCount 项失败已保留'
          : '已加入 $assignedCount 项，$failedCount 项失败已保留',
    );
  } else if (failedCount > 0) {
    defaultToast(context, failureMessage ?? '移动收藏失败，已保留所选项');
  }
}

mixin _PagerSelectionActionsMixin<T extends StatefulWidget> on State<T> {
  List<ComicSimple>? _selected;
  bool _deleting = false;
  bool _moving = false;
  bool _enqueuing = false;
  bool _favoriting = false;
  bool _savingLater = false;

  int get _loadVersion;
  String? get _deleteActionLabel;
  String? get _deletingActionLabel;
  String? get _moveActionLabel;
  String? get _movingActionLabel;
  bool get _isMutating => _deleting || _moving || _favoriting || _savingLater;
  bool get _isShelfRemoveMode => _deleteActionLabel != null;
  String get _effectiveDeleteLabel => _deleteActionLabel ?? '删除';
  String get _effectiveDeletingLabel =>
      _deletingActionLabel ?? (_isShelfRemoveMode ? '移除中' : '删除中');
  String get _effectiveMoveLabel => _moveActionLabel ?? '移动';
  String get _effectiveMovingLabel => _movingActionLabel ?? '移动中';
  void _updateSelected(List<ComicSimple>? next);
  Future<void> _deleteItems(List<ComicSimple> targets, {required bool isBatch});
  Future<void> _moveItems(List<ComicSimple> targets);

  Future<bool> _confirmRemoveTargets(List<ComicSimple> targets) {
    if (!_isShelfRemoveMode) {
      return confirmDialog(
        context,
        '确认删除',
        '确定删除选中的 ${targets.length} 项吗？',
        isDestructive: true,
      );
    }
    if (targets.length == 1) {
      final title = ccConvert(targets.first.title).trim();
      final workLabel = title.isEmpty ? '该作品' : '《$title》';
      return confirmDialog(
        context,
        '确认移除收藏',
        '确定将$workLabel从书架收藏中移除吗？\n不会删除收藏夹、阅读历史或本地下载。',
        isDestructive: true,
      );
    }
    return confirmDialog(
      context,
      '确认移除收藏',
      '确定将选中的 ${targets.length} 部作品从书架收藏中移除吗？\n不会删除收藏夹、阅读历史或本地下载。',
      isDestructive: true,
    );
  }

  void _onLongPressSelectItem(ComicSimple comic) {
    if (_isMutating || _selected != null) {
      return;
    }
    _updateSelected(<ComicSimple>[comic]);
    setState(() {});
  }

  Future<void> _onTapSingleRemove(ComicSimple item) async {
    if (_isMutating) {
      return;
    }
    final loadVersion = _loadVersion;
    final targets = <ComicSimple>[item];
    final ok = await _confirmRemoveTargets(targets);
    if (!mounted || !ok || loadVersion != _loadVersion || _isMutating) {
      return;
    }
    await _deleteItems(targets, isBatch: false);
  }

  Future<void> _onTapDownloadSelected() async {
    final selected = _selected;
    if (_enqueuing || _isMutating || selected == null) {
      return;
    }
    if (selected.isEmpty) {
      defaultToast(context, "请选择要下载的漫画");
      return;
    }
    final loadVersion = _loadVersion;
    final batch = List<ComicSimple>.unmodifiable(selected);
    setState(() {
      _enqueuing = true;
    });
    try {
      await methods.pushToDownloads(batch);
    } catch (_) {
      if (mounted && loadVersion == _loadVersion) {
        defaultToast(context, "加入下载队列失败，请稍后重试");
      }
      return;
    } finally {
      if (mounted) {
        setState(() {
          _enqueuing = false;
        });
      }
    }
    if (!mounted || loadVersion != _loadVersion) {
      return;
    }
    defaultToast(context, "已经加入下载队列");
    if (identical(_selected, selected) && listEquals(selected, batch)) {
      setState(() {
        _updateSelected(null);
      });
    }
  }

  Future<void> _onTapBatchDelete() async {
    final selected = _selected;
    if (selected == null || _isMutating || _enqueuing) {
      return;
    }
    if (selected.isEmpty) {
      defaultToast(context, _isShelfRemoveMode ? '请选择要移除收藏的漫画' : '请选择要删除的漫画');
      return;
    }
    final loadVersion = _loadVersion;
    final targets = List<ComicSimple>.from(selected);
    final ok = await _confirmRemoveTargets(targets);
    if (!mounted || !ok || loadVersion != _loadVersion || _isMutating) {
      return;
    }
    await _deleteItems(targets, isBatch: true);
  }

  Future<void> _onTapBatchMove() async {
    final selected = _selected;
    if (selected == null || _isMutating || _enqueuing) {
      return;
    }
    if (selected.isEmpty) {
      defaultToast(context, '请选择要移动的漫画');
      return;
    }
    final targets = List<ComicSimple>.from(selected);
    await _moveItems(targets);
  }

  Future<void> _onTapBatchFavoriteSelected() async {
    final selected = _selected;
    if (selected == null || _isMutating || _enqueuing) {
      return;
    }
    if (selected.isEmpty) {
      defaultToast(context, '请选择要收藏的漫画');
      return;
    }
    final loadVersion = _loadVersion;
    final batch = List<ComicSimple>.unmodifiable(selected);
    setState(() {
      _favoriting = true;
    });
    OfficialFavoriteBatchResult result;
    try {
      result = await runOfficialFavoriteWithFolderPicker(
        context,
        comics: batch,
        isStillActive: () => mounted && loadVersion == _loadVersion,
      );
    } finally {
      if (mounted) {
        setState(() {
          _favoriting = false;
        });
      }
    }
    if (!mounted || loadVersion != _loadVersion) {
      return;
    }
    if (result.cancelled) {
      return;
    }
    if (identical(_selected, selected) && listEquals(selected, batch)) {
      if (result.failed.isEmpty && result.succeeded.isNotEmpty) {
        setState(() {
          _updateSelected(null);
        });
      } else if (result.failed.isNotEmpty) {
        setState(() {
          _updateSelected(List<ComicSimple>.from(result.failed));
        });
      }
    }
  }

  Future<void> _onTapBatchLaterSelected() async {
    final selected = _selected;
    if (selected == null || _isMutating || _enqueuing) {
      return;
    }
    if (selected.isEmpty) {
      defaultToast(context, '请选择要加入稍后再看的漫画');
      return;
    }
    final loadVersion = _loadVersion;
    final batch = List<ComicSimple>.unmodifiable(selected);
    setState(() {
      _savingLater = true;
    });
    var succeeded = false;
    try {
      if (!mounted || loadVersion != _loadVersion) {
        return;
      }
      final comicIds = <int>[];
      final titleSnapshots = <int, String>{};
      for (final comic in batch) {
        comicIds.add(comic.id);
        final title = comic.title.trim();
        if (title.isNotEmpty) {
          titleSnapshots[comic.id] = title;
        }
      }
      await labShelfLaterController.setLaterBatch(
        comicIds,
        true,
        titleSnapshots: titleSnapshots,
      );
      succeeded = true;
    } catch (_) {
      succeeded = false;
    } finally {
      if (mounted) {
        setState(() {
          _savingLater = false;
        });
      }
    }
    if (!mounted || loadVersion != _loadVersion) {
      return;
    }
    if (succeeded) {
      defaultToast(context, '已加入稍后再看（${batch.length} 项）');
    } else {
      defaultToast(context, '加入稍后再看失败，请稍后重试');
    }
    if (identical(_selected, selected) && listEquals(selected, batch)) {
      if (succeeded) {
        setState(() {
          _updateSelected(null);
        });
      } else {
        setState(() {
          _updateSelected(List<ComicSimple>.from(batch));
        });
      }
    }
  }
}

class ComicPagerFilterEmptyContext {
  final int totalLoadedCount;
  final int loadedPages;
  final int maxPage;
  final bool hasMorePages;
  final bool isLoadingNextPage;
  final Object? loadNextPageError;
  final VoidCallback? onLoadNextPage;

  const ComicPagerFilterEmptyContext({
    required this.totalLoadedCount,
    required this.loadedPages,
    required this.maxPage,
    required this.hasMorePages,
    required this.isLoadingNextPage,
    this.loadNextPageError,
    this.onLoadNextPage,
  });
}

class ComicPager extends StatefulWidget {
  /// Opt in only for Updates. Include origin + effective filter identity, and
  /// key the pager by the same scope. Null leaves ranking/search/shelf untouched.
  final String? updatePositionScope;
  final List<PagerMenu> menus;
  final Future<FetchComicResult> Function(int page) onPage;
  final bool showViewedMark;
  final bool showDownloadedMark;
  final Set<int> downloadedIds;
  final ValueChanged<bool>? onSelectionModeChanged;
  final FeedPrefetchConfig prefetchConfig;
  final String emptyTitle;
  final Future<ComicDeleteResult> Function(List<ComicSimple> items)?
  onDeleteItems;
  final Future<ComicMoveResult> Function(List<ComicSimple> items)? onMoveItems;
  final bool Function(ComicSimple item)? itemFilter;
  final VoidCallback? onClearFilter;
  final String? filterEmptyTitle;
  final Widget Function(
    BuildContext context,
    ComicPagerFilterEmptyContext filterContext,
  )?
  filterEmptyBuilder;
  final ValueChanged<List<ComicSimple>>? onLoadedItemsChanged;
  final VoidCallback? onManualRefresh;
  final ComicPagerController? controller;
  // Opt-in cursor lists may advance only by an explicit adjacent Next action.
  final bool sequentialOnly;
  final bool longPressToSelect;
  final bool enableDiscoveryQuickActions;
  final bool showShelfItemRemoveAction;
  final String? deleteActionLabel;
  final String? deletingActionLabel;
  final String? moveActionLabel;
  final String? movingActionLabel;
  final bool refreshOnHostChange;
  final ComicPagerTestDependencies? testDependencies;

  const ComicPager({
    required this.onPage,
    this.updatePositionScope,
    this.menus = defaultPagerMenus,
    this.showViewedMark = false,
    this.showDownloadedMark = false,
    this.downloadedIds = const <int>{},
    this.onSelectionModeChanged,
    this.prefetchConfig = const FeedPrefetchConfig(),
    this.emptyTitle = '暂无内容',
    this.onDeleteItems,
    this.onMoveItems,
    this.itemFilter,
    this.onClearFilter,
    this.filterEmptyTitle,
    this.filterEmptyBuilder,
    this.onLoadedItemsChanged,
    this.onManualRefresh,
    this.controller,
    this.sequentialOnly = false,
    this.longPressToSelect = false,
    this.enableDiscoveryQuickActions = false,
    this.showShelfItemRemoveAction = false,
    this.deleteActionLabel,
    this.deletingActionLabel,
    this.moveActionLabel,
    this.movingActionLabel,
    this.refreshOnHostChange = true,
    this.testDependencies,
    super.key,
  });

  @override
  State<StatefulWidget> createState() => _ComicPagerState();
}

class _ComicPagerState extends State<ComicPager>
    with RouteAware, WidgetsBindingObserver {
  ComicPagerController? _markerController;
  late final UpdatePositionStore _positionStore =
      widget.testDependencies?.updatePositionStore ?? UpdatePositionStore();
  UpdatePosition? _lastVisit;
  UpdatePosition? _latestPosition;
  ModalRoute<void>? _markerRoute;
  bool _tabActive = true;
  bool _covered = false;
  bool _resumed = true;
  bool _returning = false;
  int _scopeVersion = 0;

  ComicPagerController? get _control => widget.controller ?? _markerController;
  bool get _tracking => widget.updatePositionScope != null;

  @override
  void initState() {
    super.initState();
    currentPagerControllerModeEvent.addListener(_setState);
    WidgetsBinding.instance.addObserver(this);
    _loadMarker();
  }

  void _loadMarker() {
    final version = ++_scopeVersion;
    _lastVisit = null;
    _latestPosition = null;
    if (!_tracking) return;
    _markerController ??= ComicPagerController();
    final scope = widget.updatePositionScope!;
    unawaited(() async {
      final saved = await _positionStore.load(scope);
      if (mounted && version == _scopeVersion) {
        setState(() => _lastVisit = saved);
      }
    }());
  }

  void _rememberPosition() {
    if (!_tracking || !_tabActive || _covered || !_resumed || _returning)
      return;
    final snapshot = _control?.captureCurrentPosition();
    if (snapshot == null) return;
    final position = UpdatePosition(
      page: snapshot.page,
      comicId: snapshot.comicId,
      title: snapshot.comicTitle,
    );
    _latestPosition = position;
    unawaited(_positionStore.save(widget.updatePositionScope!, position));
  }

  @override
  void didUpdateWidget(covariant ComicPager oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.updatePositionScope != widget.updatePositionScope) {
      final latest = _latestPosition;
      if (oldWidget.updatePositionScope != null && latest != null) {
        unawaited(_positionStore.save(oldWidget.updatePositionScope!, latest));
      }
      _loadMarker();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final active = FeedVisibilityScope.isActiveOf(context);
    if (_tabActive && !active) _rememberPosition();
    _tabActive = active;
    final route = ModalRoute.of(context);
    if (_tracking && route != null && !identical(route, _markerRoute)) {
      routeObserver.unsubscribe(this);
      _markerRoute = route;
      routeObserver.subscribe(this, route);
    }
  }

  @override
  void didPushNext() {
    _rememberPosition();
    _covered = true;
  }

  @override
  void didPopNext() => _covered = false;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _rememberPosition();
    _resumed = state == AppLifecycleState.resumed;
  }

  Future<void> _returnToMarker() async {
    final saved = _lastVisit;
    if (saved == null || _returning || !_tabActive || _covered || !_resumed)
      return;
    _returning = true;
    final version = _scopeVersion;
    final moved =
        await _control?.restorePosition(
          ComicPagerRestoreTarget(
            page: saved.page,
            comicId: saved.comicId,
            requireComicId: true,
          ),
          reduceMotion: MediaQuery.disableAnimationsOf(context),
        ) ??
        false;
    _returning = false;
    if (mounted && version == _scopeVersion && !moved) {
      defaultToast(context, '暂未找到上次的作品，列表可能已更新；可稍后重试');
    }
  }

  List<PagerMenu> get _menus => [
    ...widget.menus,
    if (_lastVisit != null)
      PagerMenu(name: '上次看到这里 · 返回', callback: (_) => _returnToMarker()),
  ];

  @override
  void dispose() {
    _rememberPosition();
    _scopeVersion++;
    routeObserver.unsubscribe(this);
    WidgetsBinding.instance.removeObserver(this);
    currentPagerControllerModeEvent.removeListener(_setState);
    _markerController?.dispose();
    super.dispose();
  }

  void _setState() {
    if (mounted) {
      widget.onSelectionModeChanged?.call(false);
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final Widget pager;
    switch (currentPagerControllerMode) {
      case PagerControllerMode.stream:
        pager = _StreamPager(
          onPage: widget.onPage,
          menus: _menus,
          showViewedMark: widget.showViewedMark,
          showDownloadedMark: widget.showDownloadedMark,
          downloadedIds: widget.downloadedIds,
          onSelectionModeChanged: widget.onSelectionModeChanged,
          prefetchConfig: widget.prefetchConfig,
          emptyTitle: widget.emptyTitle,
          onDeleteItems: widget.onDeleteItems,
          onMoveItems: widget.onMoveItems,
          itemFilter: widget.itemFilter,
          onClearFilter: widget.onClearFilter,
          filterEmptyTitle: widget.filterEmptyTitle,
          filterEmptyBuilder: widget.filterEmptyBuilder,
          onLoadedItemsChanged: widget.onLoadedItemsChanged,
          onManualRefresh: widget.onManualRefresh,
          controller: _control,
          sequentialOnly: widget.sequentialOnly,
          longPressToSelect: widget.longPressToSelect,
          enableDiscoveryQuickActions: widget.enableDiscoveryQuickActions,
          showShelfItemRemoveAction: widget.showShelfItemRemoveAction,
          deleteActionLabel: widget.deleteActionLabel,
          deletingActionLabel: widget.deletingActionLabel,
          moveActionLabel: widget.moveActionLabel,
          movingActionLabel: widget.movingActionLabel,
          refreshOnHostChange: widget.refreshOnHostChange,
          testDependencies: widget.testDependencies,
        );
        break;
      case PagerControllerMode.pager:
        pager = _PagerPager(
          onPage: widget.onPage,
          menus: _menus,
          showViewedMark: widget.showViewedMark,
          showDownloadedMark: widget.showDownloadedMark,
          downloadedIds: widget.downloadedIds,
          onSelectionModeChanged: widget.onSelectionModeChanged,
          prefetchConfig: widget.prefetchConfig,
          emptyTitle: widget.emptyTitle,
          onDeleteItems: widget.onDeleteItems,
          onMoveItems: widget.onMoveItems,
          itemFilter: widget.itemFilter,
          onClearFilter: widget.onClearFilter,
          filterEmptyTitle: widget.filterEmptyTitle,
          filterEmptyBuilder: widget.filterEmptyBuilder,
          onLoadedItemsChanged: widget.onLoadedItemsChanged,
          onManualRefresh: widget.onManualRefresh,
          controller: _control,
          sequentialOnly: widget.sequentialOnly,
          longPressToSelect: widget.longPressToSelect,
          enableDiscoveryQuickActions: widget.enableDiscoveryQuickActions,
          showShelfItemRemoveAction: widget.showShelfItemRemoveAction,
          deleteActionLabel: widget.deleteActionLabel,
          deletingActionLabel: widget.deletingActionLabel,
          moveActionLabel: widget.moveActionLabel,
          movingActionLabel: widget.movingActionLabel,
          refreshOnHostChange: widget.refreshOnHostChange,
          testDependencies: widget.testDependencies,
        );
        break;
    }
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (notification is ScrollEndNotification && notification.depth == 0) {
          _rememberPosition();
        }
        return false;
      },
      child: Column(
        children: [
          if (_lastVisit != null)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: _returnToMarker,
                style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                child: Text(
                  '上次看到这里 · ${_lastVisit!.title}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          Expanded(child: pager),
        ],
      ),
    );
  }
}

abstract class _ComicPagerModeWidget extends StatefulWidget {
  final List<PagerMenu> menus;
  final Future<FetchComicResult> Function(int page) onPage;
  final bool showViewedMark;
  final bool showDownloadedMark;
  final Set<int> downloadedIds;
  final ValueChanged<bool>? onSelectionModeChanged;
  final FeedPrefetchConfig prefetchConfig;
  final String emptyTitle;
  final Future<ComicDeleteResult> Function(List<ComicSimple> items)?
  onDeleteItems;
  final Future<ComicMoveResult> Function(List<ComicSimple> items)? onMoveItems;
  final bool Function(ComicSimple item)? itemFilter;
  final VoidCallback? onClearFilter;
  final String? filterEmptyTitle;
  final Widget Function(
    BuildContext context,
    ComicPagerFilterEmptyContext filterContext,
  )?
  filterEmptyBuilder;
  final ValueChanged<List<ComicSimple>>? onLoadedItemsChanged;
  final VoidCallback? onManualRefresh;
  final ComicPagerController? controller;
  // Opt-in cursor lists may advance only by an explicit adjacent Next action.
  final bool sequentialOnly;
  final bool longPressToSelect;
  final bool enableDiscoveryQuickActions;
  final bool showShelfItemRemoveAction;
  final String? deleteActionLabel;
  final String? deletingActionLabel;
  final String? moveActionLabel;
  final String? movingActionLabel;
  final bool refreshOnHostChange;
  final ComicPagerTestDependencies? testDependencies;

  const _ComicPagerModeWidget({
    required this.onPage,
    required this.menus,
    required this.showViewedMark,
    this.showDownloadedMark = false,
    this.downloadedIds = const <int>{},
    this.onSelectionModeChanged,
    this.prefetchConfig = const FeedPrefetchConfig(),
    this.emptyTitle = '暂无内容',
    this.onDeleteItems,
    this.onMoveItems,
    this.itemFilter,
    this.onClearFilter,
    this.filterEmptyTitle,
    this.filterEmptyBuilder,
    this.onLoadedItemsChanged,
    this.onManualRefresh,
    this.controller,
    this.sequentialOnly = false,
    this.longPressToSelect = false,
    this.enableDiscoveryQuickActions = false,
    this.showShelfItemRemoveAction = false,
    this.deleteActionLabel,
    this.deletingActionLabel,
    this.moveActionLabel,
    this.movingActionLabel,
    this.refreshOnHostChange = true,
    this.testDependencies,
  });
}

abstract class _ComicPagerBaseState<T extends _ComicPagerModeWidget>
    extends State<T>
    with RouteAware, WidgetsBindingObserver, _PagerSelectionActionsMixin<T>
    implements _ComicPagerPositionDelegate {
  int _maxPage = 1;
  @override
  int _loadVersion = 0;
  int _prefetchEpoch = 0;

  bool _refreshing = false;
  bool _pendingSilentRefresh = false;

  final List<ComicSimple> _data = [];
  int _dataVersion = 0;
  int _visibleDataVersion = 0;
  int _cachedVisibleDataVersion = -1;
  bool Function(ComicSimple item)? _cachedItemFilter;
  List<ComicSimple>? _cachedVisibleData;
  final Set<int> _selectedIds = <int>{};
  final Map<int, int> _selectedIdCounts = <int, int>{};
  final Map<(int, String), int> _selectedIdentityCounts =
      <(int, String), int>{};
  List<ComicSimple>? _syncedSelectedList;
  int _syncedSelectedLength = -1;
  final Map<(int, String), int> _visibleIdentityCounts = <(int, String), int>{};
  int _cachedVisibleSelectedCount = 0;
  int _cachedVisibleSelectedCountVersion = -1;
  List<ComicSimple>? _cachedVisibleIdentityList;
  int _cachedVisibleIdentityLength = -1;
  final Set<String> _removedDuringLoad = <String>{};
  final Map<String, bool> _viewedMap = {};

  late final FeedNetworkPolicy _networkPolicy =
      widget.testDependencies?.networkPolicy ?? feedNetwork;
  FeedNetworkKind? _lastNetworkKind;
  bool? _lastNetworkEager;

  late final FeedNetworkEstimator _networkEstimator = FeedNetworkEstimator(
    clock: widget.prefetchConfig.clock,
  );
  late final FeedCoverPrefetcher _coverPrefetcher = FeedCoverPrefetcher(
    estimator: _networkEstimator,
    config: widget.prefetchConfig,
  );

  ModalRoute<void>? _subscribedRoute;
  bool _tabActive = true;
  bool _routeCovered = false;
  bool _appResumed = true;
  final ValueNotifier<bool> _feedVisibleNotifier = ValueNotifier<bool>(true);

  _InFlightPagePrefetch? _inFlightPagePrefetch;
  final Map<int, int> _autoPrefetchAttempts = <int, int>{};

  @override
  String? get _deleteActionLabel => widget.deleteActionLabel;

  @override
  String? get _deletingActionLabel => widget.deletingActionLabel;

  @override
  String? get _moveActionLabel => widget.moveActionLabel;

  @override
  String? get _movingActionLabel => widget.movingActionLabel;

  bool get _canMoveItems => widget.onMoveItems != null;

  void _markDataChanged() {
    _dataVersion++;
    _cachedVisibleData = null;
    final listener = widget.onLoadedItemsChanged;
    if (listener != null) {
      listener(List<ComicSimple>.unmodifiable(_data));
    }
  }

  List<ComicSimple> get _visibleData {
    final filter = widget.itemFilter;
    final cached = _cachedVisibleData;
    if (cached != null &&
        _cachedVisibleDataVersion == _dataVersion &&
        identical(_cachedItemFilter, filter)) {
      return cached;
    }
    final computed = filter == null
        ? _data
        : _data.where(filter).toList(growable: false);
    _cachedVisibleData = computed;
    _cachedVisibleDataVersion = _dataVersion;
    _cachedItemFilter = filter;
    _visibleDataVersion++;
    return computed;
  }

  bool get _isHistoryPager =>
      widget.menus.any((m) => m.name == _historyDeleteMenuName);

  bool get _canDeleteItems =>
      widget.onDeleteItems != null ||
      _isHistoryPager ||
      _data.any((item) => item.favouriteId > 0);

  List<PagerMenu> get _effectiveMenus {
    if (!_isHistoryPager || widget.onDeleteItems != null) {
      return widget.menus;
    }
    return widget.menus
        .map((menu) {
          if (menu.name == _historyDeleteMenuName) {
            return PagerMenu(
              name: menu.name,
              callback: (item) =>
                  _deleteItems(<ComicSimple>[item], isBatch: false),
            );
          }
          return menu;
        })
        .toList(growable: false);
  }

  bool get _isFeedVisible => _tabActive && !_routeCovered && _appResumed;

  bool get _isPrefetchActive =>
      mounted &&
      !widget.sequentialOnly &&
      widget.prefetchConfig.enabled &&
      _isFeedVisible &&
      pagerNetworkAllowsPrefetch(_networkPolicy) &&
      !_refreshing &&
      !_deleting &&
      !_moving;

  bool get _enableViewedMark => widget.showViewedMark && showViewedMark;

  bool get _isPageLoadOrRefreshInFlight;

  void _onPagerInit();

  void _onFeedNetworkPolicyChanged();

  void _onPrefetchBecameActive() {}

  void _clearPrefetchedPage();

  void _clearActiveRequest();

  void _disposeModeControllers();

  void _syncBackToTop();

  void _startPendingSilentRefresh();

  void _onBeforeRemoveItemsFromData(Set<String> removedKeys) {}

  bool _reconcileAfterItemsRemoved({
    required bool removedAnyFromCurrent,
    required bool stale,
  });

  void _triggerPostMutationReload();

  void _syncPrefetchActivity({bool triggerRebuild = false}) {
    final feedVisible = _isFeedVisible;
    if (_feedVisibleNotifier.value != feedVisible) {
      _feedVisibleNotifier.value = feedVisible;
    }
    final active = _isPrefetchActive;
    _coverPrefetcher.setActive(active);
    if (!active) {
      _cancelPendingPrefetch(resetFailures: false);
    } else {
      _onPrefetchBecameActive();
    }
    if (triggerRebuild && mounted) {
      setState(() {});
    }
  }

  void _cancelPendingPrefetch({required bool resetFailures}) {
    _prefetchEpoch++;
    _clearPrefetchedPage();
    _inFlightPagePrefetch = null;
    _coverPrefetcher.cancelQueued(resetFailures: resetFailures);
    if (resetFailures) {
      _autoPrefetchAttempts.clear();
    }
  }

  void _flushPendingSilentRefreshIfReady() {
    if (!mounted ||
        !_pendingSilentRefresh ||
        _deleting ||
        _moving ||
        _selected != null ||
        _refreshing) {
      return;
    }
    _pendingSilentRefresh = false;
    _startPendingSilentRefresh();
  }

  void _syncSelectedIndexFromList(List<ComicSimple>? selected) {
    _selectedIds.clear();
    _selectedIdCounts.clear();
    _selectedIdentityCounts.clear();
    _cachedVisibleSelectedCount = 0;
    _cachedVisibleSelectedCountVersion = -1;
    if (selected == null) {
      _syncedSelectedList = null;
      _syncedSelectedLength = -1;
      _visibleIdentityCounts.clear();
      _cachedVisibleIdentityList = null;
      _cachedVisibleIdentityLength = -1;
      return;
    }
    for (final item in selected) {
      _selectedIds.add(item.id);
      _selectedIdCounts[item.id] = (_selectedIdCounts[item.id] ?? 0) + 1;
      final identity = (item.id, item.shelfTargetKey);
      _selectedIdentityCounts[identity] =
          (_selectedIdentityCounts[identity] ?? 0) + 1;
    }
    _syncedSelectedList = selected;
    _syncedSelectedLength = selected.length;
  }

  void _onSelectionItemToggled(ComicSimple comic, bool selected) {
    final current = _selected;
    if (current == null) {
      return;
    }
    final expectedPrevLength = current.length + (selected ? -1 : 1);
    if (!identical(_syncedSelectedList, current) ||
        _syncedSelectedLength != expectedPrevLength) {
      _syncedSelectedList = null;
      _cachedVisibleSelectedCountVersion = -1;
      return;
    }
    _syncedSelectedLength = current.length;
    final identity = (comic.id, comic.shelfTargetKey);
    if (selected) {
      _selectedIds.add(comic.id);
      _selectedIdCounts[comic.id] = (_selectedIdCounts[comic.id] ?? 0) + 1;
      final prevCount = _selectedIdentityCounts[identity] ?? 0;
      _selectedIdentityCounts[identity] = prevCount + 1;
      if (prevCount == 0 &&
          _cachedVisibleSelectedCountVersion == _visibleDataVersion) {
        _cachedVisibleSelectedCount += _visibleIdentityCounts[identity] ?? 0;
      }
    } else {
      final prevIdCount = _selectedIdCounts[comic.id] ?? 0;
      if (prevIdCount <= 1) {
        _selectedIdCounts.remove(comic.id);
        _selectedIds.remove(comic.id);
      } else {
        _selectedIdCounts[comic.id] = prevIdCount - 1;
      }
      final prevCount = _selectedIdentityCounts[identity] ?? 0;
      if (prevCount <= 1) {
        _selectedIdentityCounts.remove(identity);
        if (prevCount == 1 &&
            _cachedVisibleSelectedCountVersion == _visibleDataVersion) {
          _cachedVisibleSelectedCount -= _visibleIdentityCounts[identity] ?? 0;
        }
      } else {
        _selectedIdentityCounts[identity] = prevCount - 1;
      }
    }
  }

  int _visibleSelectedCountFor(List<ComicSimple> visibleData) {
    final selected = _selected;
    if (selected == null || selected.isEmpty || visibleData.isEmpty) {
      return 0;
    }
    if (!identical(_syncedSelectedList, selected) ||
        _syncedSelectedLength != selected.length) {
      _syncSelectedIndexFromList(selected);
    }
    if (_cachedVisibleSelectedCountVersion == _visibleDataVersion &&
        identical(_cachedVisibleIdentityList, visibleData) &&
        _cachedVisibleIdentityLength == visibleData.length) {
      return _cachedVisibleSelectedCount;
    }
    _visibleIdentityCounts.clear();
    var selectedCount = 0;
    for (final item in visibleData) {
      final identity = (item.id, item.shelfTargetKey);
      _visibleIdentityCounts[identity] =
          (_visibleIdentityCounts[identity] ?? 0) + 1;
      if (_selectedIds.contains(item.id) &&
          _selectedIdentityCounts.containsKey(identity)) {
        selectedCount++;
      }
    }
    _cachedVisibleSelectedCount = selectedCount;
    _cachedVisibleSelectedCountVersion = _visibleDataVersion;
    _cachedVisibleIdentityList = visibleData;
    _cachedVisibleIdentityLength = visibleData.length;
    return selectedCount;
  }

  @override
  void _updateSelected(List<ComicSimple>? next) {
    final wasSelecting = _selected != null;
    _selected = next;
    _syncSelectedIndexFromList(next);
    final nowSelecting = _selected != null;
    if (wasSelecting != nowSelecting) {
      widget.onSelectionModeChanged?.call(nowSelecting);
      _syncBackToTop();
    }
  }

  void _onItemQuickActions(ComicSimple comic) {
    if (_isMutating || _selected != null) {
      return;
    }
    unawaited(
      showComicQuickActionSheet(
        context,
        comic: comic,
        onEnterMultiSelect: () => _onLongPressSelectItem(comic),
        enqueueDownload: widget.testDependencies?.enqueue,
      ),
    );
  }

  void _onShowViewedMarkChanged() {
    if (!mounted || !widget.showViewedMark) {
      return;
    }
    if (showViewedMark) {
      setState(() {});
      unawaited(_backfillViewedMarks());
    } else {
      setState(() {
        _viewedMap.clear();
      });
    }
  }

  Future<void> _backfillViewedMarks() async {
    if (!_enableViewedMark || _data.isEmpty) {
      return;
    }
    final ids = _data
        .map((e) => e.id)
        .where((id) => !_viewedMap.containsKey(id.toString()))
        .toSet()
        .toList(growable: false);
    if (ids.isEmpty) {
      return;
    }
    try {
      final marks = await methods.hasViewLogs(ids);
      if (!mounted || !_enableViewedMark || marks.isEmpty) {
        return;
      }
      setState(() {
        _viewedMap.addAll(marks);
      });
    } catch (_) {}
  }

  Future<void> _refreshViewedMarkFor(ComicSimple comic) async {
    if (!_enableViewedMark) {
      return;
    }
    try {
      final viewed = await methods.hasViewLog(comic.id);
      if (!mounted) {
        return;
      }
      setState(() {
        _viewedMap[comic.id.toString()] = viewed;
      });
    } catch (_) {}
  }

  @override
  Future<void> _moveItems(List<ComicSimple> targets) async {
    final onMoveItems = widget.onMoveItems;
    if (onMoveItems == null || _isMutating || targets.isEmpty) {
      return;
    }
    final loadVersion = _loadVersion;
    setState(() {
      _moving = true;
    });
    _syncPrefetchActivity();
    ComicMoveResult result;
    try {
      result = await onMoveItems(targets);
    } catch (e) {
      result = ComicMoveResult(
        moved: const <ComicSimple>[],
        failed: targets,
        lastError: e,
      );
    }
    if (!mounted) {
      return;
    }

    final stale = loadVersion != _loadVersion;
    if (result.cancelled) {
      setState(() {
        _moving = false;
      });
      _syncPrefetchActivity();
      _flushPendingSilentRefreshIfReady();
      if (!stale && result.message != null && result.message!.isNotEmpty) {
        defaultToast(context, result.message!);
      }
      return;
    }

    final movedKeys = result.moved.map(_comicItemKey).toSet();
    final assignedKeys = result.assigned.map(_comicItemKey).toSet();
    final failedKeys = result.failed.map(_comicItemKey).toSet();
    final succeededKeys = <String>{...movedKeys, ...assignedKeys};
    var shouldReload = false;

    if (movedKeys.isNotEmpty) {
      _cancelPendingPrefetch(resetFailures: false);
      if (_isPageLoadOrRefreshInFlight) {
        _removedDuringLoad.addAll(movedKeys);
      }
    }

    setState(() {
      _moving = false;
      if (movedKeys.isNotEmpty) {
        final oldLength = _data.length;
        _onBeforeRemoveItemsFromData(movedKeys);
        _data.removeWhere((item) => movedKeys.contains(_comicItemKey(item)));
        final removedAnyFromCurrent = _data.length != oldLength;
        if (removedAnyFromCurrent) {
          _markDataChanged();
        }
        shouldReload = _reconcileAfterItemsRemoved(
          removedAnyFromCurrent: removedAnyFromCurrent,
          stale: stale,
        );
      }
      if (_selected != null &&
          (succeededKeys.isNotEmpty || failedKeys.isNotEmpty)) {
        _updateSelected(
          _nextSelectionAfterDelete(
            selected: _selected!,
            currentData: _data,
            removedKeys: succeededKeys,
            failedKeys: failedKeys,
            stale: stale,
          ),
        );
      }
    });
    _syncBackToTop();
    _syncPrefetchActivity();

    if (shouldReload) {
      _pendingSilentRefresh = false;
      _triggerPostMutationReload();
    } else {
      _flushPendingSilentRefreshIfReady();
    }
    if (stale) {
      return;
    }

    _showMoveResultToast(
      context,
      movedCount: movedKeys.length,
      assignedCount: assignedKeys.length,
      failedCount: failedKeys.length,
      message: result.message,
      failureMessage: result.failureMessage,
    );
  }

  @override
  Future<void> _deleteItems(
    List<ComicSimple> targets, {
    required bool isBatch,
  }) async {
    if (_isMutating || targets.isEmpty) {
      return;
    }
    final loadVersion = _loadVersion;
    setState(() {
      _deleting = true;
    });
    _syncPrefetchActivity();
    ComicDeleteResult result;
    try {
      if (widget.onDeleteItems != null) {
        result = await widget.onDeleteItems!(targets);
      } else {
        result = await _runDefaultDelete(
          items: targets,
          isHistoryPager: _isHistoryPager,
        );
      }
    } catch (e) {
      result = ComicDeleteResult(
        removed: const <ComicSimple>[],
        failed: targets,
        lastError: e,
      );
    }
    if (!mounted) {
      return;
    }

    final stale = loadVersion != _loadVersion;
    final removedKeys = result.removed.map(_comicItemKey).toSet();
    final failedKeys = result.failed.map(_comicItemKey).toSet();
    var shouldReload = false;

    if (removedKeys.isNotEmpty) {
      _cancelPendingPrefetch(resetFailures: false);
      if (_isPageLoadOrRefreshInFlight) {
        _removedDuringLoad.addAll(removedKeys);
      }
    }

    setState(() {
      _deleting = false;
      if (removedKeys.isNotEmpty) {
        final oldLength = _data.length;
        _onBeforeRemoveItemsFromData(removedKeys);
        _data.removeWhere((item) => removedKeys.contains(_comicItemKey(item)));
        final removedAnyFromCurrent = _data.length != oldLength;
        if (removedAnyFromCurrent) {
          _markDataChanged();
        }
        if (_selected != null) {
          _updateSelected(
            _nextSelectionAfterDelete(
              selected: _selected!,
              currentData: _data,
              removedKeys: removedKeys,
              failedKeys: failedKeys,
              stale: stale,
            ),
          );
        }
        shouldReload = _reconcileAfterItemsRemoved(
          removedAnyFromCurrent: removedAnyFromCurrent,
          stale: stale,
        );
      }
    });
    _syncBackToTop();
    _syncPrefetchActivity();

    if (shouldReload) {
      _pendingSilentRefresh = false;
      _triggerPostMutationReload();
    } else {
      _flushPendingSilentRefreshIfReady();
    }
    if (stale) {
      return;
    }

    _showDeleteResultToast(
      context,
      removedCount: removedKeys.length,
      failedCount: failedKeys.length,
      isBatch: isBatch,
      isHistoryPager: _isHistoryPager,
      isShelfRemove: _isShelfRemoveMode,
      missingTargetCount: result.missingTargetCount,
      failureMessage: result.failureMessage,
    );
  }

  List<Widget> _buildSelectionBarActions(
    BuildContext context, {
    required List<ComicSimple> visibleData,
  }) {
    final allSelected =
        visibleData.isNotEmpty &&
        _visibleSelectedCountFor(visibleData) == visibleData.length;
    final errorColor = Theme.of(context).colorScheme.error;
    final showDiscoveryBatchActions =
        widget.enableDiscoveryQuickActions &&
        !_canMoveItems &&
        !_canDeleteItems;
    final compactActions = _isShelfRemoveMode || showDiscoveryBatchActions;
    final tightActions = _isShelfRemoveMode && _canMoveItems;
    return [
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Text(
          "已选 ${_selected!.length}",
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
        ),
      ),
      Expanded(
        child: Align(
          alignment: Alignment.centerRight,
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _buildPagerBarAction(
                  label: allSelected ? '全不选' : '全选',
                  compact: compactActions,
                  tight: tightActions,
                  onTap: visibleData.isEmpty
                      ? null
                      : () {
                          _updateSelected(
                            allSelected
                                ? <ComicSimple>[]
                                : List<ComicSimple>.from(visibleData),
                          );
                          setState(() {});
                        },
                  color: visibleData.isEmpty ? Colors.grey : null,
                ),
                _buildPagerBarAction(
                  label: '下载',
                  compact: compactActions,
                  tight: tightActions,
                  onTap: (_enqueuing || _isMutating)
                      ? null
                      : _onTapDownloadSelected,
                  color: (_enqueuing || _isMutating) ? Colors.grey : null,
                ),
                if (showDiscoveryBatchActions)
                  _buildPagerBarAction(
                    key: comicPagerBatchFavoriteActionKey,
                    label: _favoriting ? '收藏中' : '收藏',
                    compact: compactActions,
                    tight: tightActions,
                    onTap: (_enqueuing || _isMutating)
                        ? null
                        : _onTapBatchFavoriteSelected,
                    color: (_enqueuing || _isMutating) ? Colors.grey : null,
                  ),
                if (showDiscoveryBatchActions)
                  _buildPagerBarAction(
                    key: comicPagerBatchLaterActionKey,
                    label: _savingLater ? '保存中' : '稍后再看',
                    compact: compactActions,
                    tight: tightActions,
                    onTap: (_enqueuing || _isMutating)
                        ? null
                        : _onTapBatchLaterSelected,
                    color: (_enqueuing || _isMutating) ? Colors.grey : null,
                  ),
                if (_canMoveItems)
                  _buildPagerBarAction(
                    key: comicPagerMoveActionKey,
                    label: _moving
                        ? _effectiveMovingLabel
                        : _effectiveMoveLabel,
                    compact: compactActions,
                    tight: tightActions,
                    onTap: (_isMutating || _enqueuing) ? null : _onTapBatchMove,
                    color: (_isMutating || _enqueuing) ? Colors.grey : null,
                  ),
                if (_canDeleteItems)
                  _buildPagerBarAction(
                    label: _deleting
                        ? _effectiveDeletingLabel
                        : _effectiveDeleteLabel,
                    compact: compactActions,
                    tight: tightActions,
                    onTap: (_isMutating || _enqueuing)
                        ? null
                        : _onTapBatchDelete,
                    color: (_isMutating || _enqueuing)
                        ? Colors.grey
                        : errorColor,
                  ),
                _buildPagerBarAction(
                  label: '取消',
                  compact: compactActions,
                  tight: tightActions,
                  onTap: _isMutating
                      ? null
                      : () {
                          _updateSelected(null);
                          setState(() {});
                          _flushPendingSilentRefreshIfReady();
                        },
                  color: _isMutating ? Colors.grey : null,
                ),
              ],
            ),
          ),
        ),
      ),
    ];
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    showViewedMarkEvent.addListener(_onShowViewedMarkChanged);
    _networkPolicy.addListener(_onFeedNetworkPolicyChanged);
    unawaited(_networkPolicy.ensureInitialized());
    _lastNetworkKind = _networkPolicy.kind;
    _lastNetworkEager = _networkPolicy.eager;
    _coverPrefetcher.setActive(_isPrefetchActive);
    widget.controller?._attach(this);
    _onPagerInit();
  }

  @override
  void didUpdateWidget(covariant T oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?._detach(this);
      widget.controller?._attach(this);
      _syncBackToTop();
    }
    if (oldWidget.sequentialOnly != widget.sequentialOnly) {
      _syncPrefetchActivity();
    }
  }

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
    final nextTabActive = FeedVisibilityScope.isActiveOf(context);
    if (_tabActive != nextTabActive) {
      _tabActive = nextTabActive;
      _syncPrefetchActivity();
    }
  }

  @override
  void didPushNext() {
    if (_routeCovered) {
      return;
    }
    _routeCovered = true;
    _syncPrefetchActivity(triggerRebuild: true);
  }

  @override
  void didPopNext() {
    if (!_routeCovered) {
      return;
    }
    _routeCovered = false;
    _syncPrefetchActivity(triggerRebuild: true);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final resumed = state == AppLifecycleState.resumed;
    if (_appResumed != resumed) {
      _appResumed = resumed;
      _syncPrefetchActivity(triggerRebuild: true);
    }
  }

  @override
  void dispose() {
    _loadVersion++;
    _clearActiveRequest();
    widget.controller?._detach(this);
    _networkPolicy.removeListener(_onFeedNetworkPolicyChanged);
    showViewedMarkEvent.removeListener(_onShowViewedMarkChanged);
    _cancelPendingPrefetch(resetFailures: true);
    _coverPrefetcher.dispose();
    _feedVisibleNotifier.dispose();
    WidgetsBinding.instance.removeObserver(this);
    if (_subscribedRoute != null) {
      routeObserver.unsubscribe(this);
      _subscribedRoute = null;
    }
    _disposeModeControllers();
    super.dispose();
  }
}

class _StreamPager extends _ComicPagerModeWidget {
  const _StreamPager({
    required super.onPage,
    required super.menus,
    required super.showViewedMark,
    super.showDownloadedMark,
    super.downloadedIds,
    super.onSelectionModeChanged,
    super.prefetchConfig,
    super.emptyTitle,
    super.onDeleteItems,
    super.onMoveItems,
    super.itemFilter,
    super.onClearFilter,
    super.filterEmptyTitle,
    super.filterEmptyBuilder,
    super.onLoadedItemsChanged,
    super.onManualRefresh,
    super.controller,
    super.sequentialOnly,
    super.longPressToSelect,
    super.enableDiscoveryQuickActions,
    super.showShelfItemRemoveAction,
    super.deleteActionLabel,
    super.deletingActionLabel,
    super.moveActionLabel,
    super.movingActionLabel,
    super.refreshOnHostChange,
    super.testDependencies,
  });

  @override
  State<StatefulWidget> createState() => _StreamPagerState();
}

class _StreamPagerState extends _ComicPagerBaseState<_StreamPager> {
  int _nextPage = 1;

  var _joining = false;
  var _hasLoadedOnce = false;
  var _joinSuccess = true;
  var _retryOnNetworkReturn = false;
  final PagerNetworkRecovery _recovery = PagerNetworkRecovery();
  var _refetchPrevPageForShift = false;
  Object? _joinError;

  bool _hasUserScrolledForward = false;
  bool _shortFirstPagePrefetchTriggered = false;
  bool _awaitingAppendLayout = false;
  int _loadedPagesInStream = 0;
  int _lastReprioritizedFirstVisible = -1;
  int _lastReprioritizedLastVisible = -1;
  int? _lastKnownCoverCacheWidth;

  _PrefetchedPageEntry? _prefetchedPage;
  Completer<void>? _activeJoinCompleter;
  int? _joiningPage;

  final Set<int> _seenComicIds = <int>{};
  final ScrollController _controller = ScrollController();
  late final _ComicPagerViewport _viewport = _ComicPagerViewport(_controller);
  final _positionByComic = Map<ComicSimple, ({int page, int index})>.identity();
  var _key = UniqueKey();

  int get _effectiveNextPageToFetch =>
      _refetchPrevPageForShift ? math.max(1, _nextPage - 1) : _nextPage;

  @override
  bool get _isPageLoadOrRefreshInFlight => _refreshing || _joining;

  @override
  void _onPagerInit() {
    _join();
  }

  @override
  void _clearPrefetchedPage() {
    _prefetchedPage = null;
  }

  @override
  void _clearActiveRequest() {
    _clearActiveJoin();
  }

  @override
  void _disposeModeControllers() {
    _controller.dispose();
  }

  @override
  void _startPendingSilentRefresh() {
    unawaited(_runRefresh(silent: true));
  }

  @override
  void _onBeforeRemoveItemsFromData(Set<String> removedKeys) {
    _positionByComic.removeWhere(
      (item, _) => removedKeys.contains(_comicItemKey(item)),
    );
  }

  @override
  bool _reconcileAfterItemsRemoved({
    required bool removedAnyFromCurrent,
    required bool stale,
  }) {
    final hadMoreUnloadedPages = _nextPage <= _maxPage;
    var shouldBackfill = false;
    if (removedAnyFromCurrent) {
      _seenComicIds
        ..clear()
        ..addAll(_data.where((e) => e.id > 0).map((e) => e.id));
    }
    if (removedAnyFromCurrent && _data.isEmpty) {
      _updateSelected(null);
      _loadedPagesInStream = 0;
      _shortFirstPagePrefetchTriggered = false;
      if (!_joining && !_refreshing) {
        if (hadMoreUnloadedPages) {
          _nextPage = 1;
          _refetchPrevPageForShift = false;
          _joinSuccess = true;
          _joinError = null;
          shouldBackfill = true;
        } else if (!stale) {
          _maxPage = 1;
          _nextPage = 2;
          _refetchPrevPageForShift = false;
          _joinSuccess = true;
          _joinError = null;
        }
      }
    } else if (removedAnyFromCurrent &&
        hadMoreUnloadedPages &&
        !_joining &&
        !_refreshing) {
      _refetchPrevPageForShift = true;
    }
    return shouldBackfill;
  }

  @override
  void _triggerPostMutationReload() {
    unawaited(_join());
  }

  double? _estimatedPageHeight(
    double maxScrollExtent,
    double viewportDimension,
  ) {
    if (_loadedPagesInStream <= 0 || viewportDimension <= 0) {
      return null;
    }
    final totalExtent = maxScrollExtent + viewportDimension;
    if (totalExtent <= 0) {
      return null;
    }
    return totalExtent / _loadedPagesInStream;
  }

  @override
  void _onPrefetchBecameActive() {
    if (_hasLoadedOnce &&
        !_shortFirstPagePrefetchTriggered &&
        !_hasUserScrolledForward &&
        _nextPage == 2 &&
        _maxPage >= 2) {
      _scheduleShortFirstPagePrefetchIfNeeded(
        expectedLoadVersion: _loadVersion,
      );
      _scheduleIdleNextPagePrefetch();
    } else {
      _scheduleIdleNextPagePrefetch();
    }
  }

  @override
  void _onFeedNetworkPolicyChanged() {
    if (!mounted) return;
    // wifi -> mobile(opted in) is still a new network generation, even when
    // eager stays true. Never let a response from the old network drive a loop.
    final previousKind = _lastNetworkKind;
    final policyChanged =
        previousKind != _networkPolicy.kind ||
        _lastNetworkEager != _networkPolicy.eager;
    _recovery.observe(
      previousKind,
      _networkPolicy.kind,
      foreground: _isFeedVisible,
    );
    if (_isFeedVisible &&
        !_joining &&
        !_refreshing &&
        !_joinSuccess &&
        !_retryOnNetworkReturn &&
        _recovery.take()) {
      _retryOnNetworkReturn = true;
      unawaited(_join());
    }
    if (policyChanged) {
      _lastNetworkKind = _networkPolicy.kind;
      _lastNetworkEager = _networkPolicy.eager;
      _cancelPendingPrefetch(resetFailures: false);
    }
    _syncPrefetchActivity(triggerRebuild: policyChanged);
  }

  /// Bounded automatic forward preload for the next page once the first page
  /// is ready. Only the adjacent second page is warmed while idle; later pages
  /// keep using the existing scroll-driven prefetch thresholds.
  void _scheduleIdleNextPagePrefetch() {
    if (!_isPrefetchActive ||
        !_hasLoadedOnce ||
        _joining ||
        _refreshing ||
        _deleting ||
        _moving ||
        !_joinSuccess ||
        _refetchPrevPageForShift ||
        _nextPage != 2 ||
        _maxPage < 2) {
      return;
    }
    if (_prefetchedPage != null || _inFlightPagePrefetch != null) {
      return;
    }
    final loadVersion = _loadVersion;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !_isPrefetchActive ||
          _loadVersion != loadVersion ||
          _joining ||
          _refreshing ||
          _deleting ||
          _moving ||
          !_joinSuccess ||
          _refetchPrevPageForShift ||
          _nextPage != 2 ||
          _maxPage < 2 ||
          !_hasLoadedOnce) {
        return;
      }
      if (_prefetchedPage != null || _inFlightPagePrefetch != null) {
        return;
      }
      _startBackgroundPagePrefetch(
        2,
        coverCacheWidth:
            _lastKnownCoverCacheWidth ??
            estimateComicListCoverCacheWidth(context),
      );
    });
  }

  void _scheduleShortFirstPagePrefetchIfNeeded({
    required int expectedLoadVersion,
  }) {
    if (!_isPrefetchActive ||
        _shortFirstPagePrefetchTriggered ||
        _hasUserScrolledForward ||
        _nextPage != 2 ||
        _maxPage < 2) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !_isPrefetchActive ||
          _loadVersion != expectedLoadVersion ||
          _shortFirstPagePrefetchTriggered ||
          _hasUserScrolledForward ||
          _nextPage != 2 ||
          _maxPage < 2 ||
          _joining ||
          _refreshing ||
          !_joinSuccess ||
          !_controller.hasClients) {
        return;
      }
      final pos = _controller.position;
      if (pos.viewportDimension <= 0) {
        return;
      }
      // Only trigger one-shot page 2 prefetch when the first screen is unfilled
      // or leaves at most half a viewport of scroll margin (e.g., 4-column high
      // screens where 20 items barely exceed the viewport).
      if (pos.maxScrollExtent > pos.viewportDimension * 0.5) {
        return;
      }
      _shortFirstPagePrefetchTriggered = true;
      _startBackgroundPagePrefetch(
        2,
        coverCacheWidth:
            _lastKnownCoverCacheWidth ??
            estimateComicListCoverCacheWidth(context),
      );
    });
  }

  void _clearActiveJoin() {
    final completer = _activeJoinCompleter;
    _activeJoinCompleter = null;
    _joiningPage = null;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
  }

  List<ComicSimple> _dedupOfficialOrder(List<ComicSimple> incoming) {
    final unique = <ComicSimple>[];
    for (final comic in incoming) {
      if (_removedDuringLoad.isNotEmpty &&
          _removedDuringLoad.contains(_comicItemKey(comic))) {
        continue;
      }
      if (comic.id <= 0 || _seenComicIds.add(comic.id)) {
        unique.add(comic);
      }
    }
    _removedDuringLoad.clear();
    return unique;
  }

  void _recordPositionPage(
    int page,
    FetchComicResult response,
    List<ComicSimple> displayed,
  ) {
    // Only the committed, verified response can supply a bookmark.
    if (widget.controller == null || response.currentPage != page) return;
    final displayedSet = Set<ComicSimple>.identity()..addAll(displayed);
    for (var index = 0; index < response.comics.length; index++) {
      final comic = response.comics[index];
      if (displayedSet.remove(comic)) {
        _positionByComic[comic] = (page: page, index: index);
      }
    }
  }

  @override
  void _syncBackToTop() {
    final control = widget.controller;
    if (control == null) return;
    if (_selected != null) {
      control._showFor(this, false);
      return;
    }
    final page = _data.isEmpty ? null : _positionByComic[_data.first]?.page;
    if (widget.sequentialOnly && page != 1) {
      control._showFor(this, false);
      return;
    }
    control._showFor(this, _viewport.isPastTop(page));
  }

  @override
  ComicPagerPositionSnapshot? captureCurrentPosition() {
    final pos = _viewport.position;
    if (!_isFeedVisible || _refreshing || _data.isEmpty || pos == null) {
      return null;
    }
    final comic = _data[_viewport.visibleIndex(context, _data.length)];
    final anchor = _positionByComic[comic];
    if (anchor == null || comic.id <= 0) return null;
    return ComicPagerPositionSnapshot(
      page: anchor.page,
      comicId: comic.id,
      comicTitle: comic.title,
      indexInPage: anchor.index,
      scrollOffset: pos.pixels,
    );
  }

  int? _indexForTarget(ComicPagerRestoreTarget target) {
    int? closest;
    var bestDistance = 0;
    if (target.requireComicId) {
      final exact = _data.indexWhere((item) => item.id == target.comicId);
      return exact < 0 ? null : exact;
    }
    for (var i = 0; i < _data.length; i++) {
      final anchor = _positionByComic[_data[i]];
      if (anchor == null || anchor.page != target.page) continue;
      if (_data[i].id == target.comicId) return i;
      final distance = (anchor.index - target.indexInPage).abs();
      if (closest == null || distance < bestDistance) {
        closest = i;
        bestDistance = distance;
      }
    }
    return closest;
  }

  @override
  Future<bool> restorePosition(
    ComicPagerRestoreTarget target, {
    required bool reduceMotion,
  }) async {
    if (!_isFeedVisible ||
        _refreshing ||
        _deleting ||
        _moving ||
        target.page < 1) {
      return false;
    }
    if (widget.sequentialOnly) {
      if (!_hasLoadedOnce || _data.isEmpty) {
        return false;
      }
      final index = _indexForTarget(target);
      if (index == null) {
        return false;
      }
      final loadVersion = _loadVersion;
      final moved = await _viewport.reveal(
        context,
        index,
        stillCurrent: () =>
            mounted && _isFeedVisible && loadVersion == _loadVersion,
        reduceMotion: reduceMotion,
      );
      if (mounted && loadVersion == _loadVersion) {
        _syncBackToTop();
      }
      return moved;
    }
    if (!_hasLoadedOnce) {
      final pending = _activeJoinCompleter?.future;
      if (!_joining || pending == null) {
        return false;
      }
      final expectedVersion = _loadVersion;
      await pending;
      if (!mounted ||
          !_isFeedVisible ||
          !_hasLoadedOnce ||
          !_joinSuccess ||
          expectedVersion != _loadVersion) {
        return false;
      }
    }
    if (target.page > _maxPage) {
      return false;
    }
    var index = _indexForTarget(target);
    if (index == null) {
      if (_joining &&
          _joiningPage == target.page &&
          _activeJoinCompleter != null) {
        final expectedVersion = _loadVersion;
        await _activeJoinCompleter!.future;
        if (!mounted ||
            !_isFeedVisible ||
            !_joinSuccess ||
            expectedVersion != _loadVersion) {
          return false;
        }
      } else {
        final adjacent = !_joining && target.page == _effectiveNextPageToFetch;
        final expectedVersion = _loadVersion + (adjacent ? 0 : 1);
        if (adjacent) {
          // Reuse a normal pending page flight if this exact page was queued.
          await _join();
        } else {
          await _jumpToPage(target.page, prefetchShortFirstPage: false);
        }
        if (!mounted ||
            !_isFeedVisible ||
            !_joinSuccess ||
            expectedVersion != _loadVersion) {
          return false;
        }
      }
      index = _indexForTarget(target);
    }
    if (index == null) return false;
    final loadVersion = _loadVersion;
    final moved = await _viewport.reveal(
      context,
      index,
      stillCurrent: () =>
          mounted && _isFeedVisible && loadVersion == _loadVersion,
      reduceMotion: reduceMotion,
    );
    if (mounted && loadVersion == _loadVersion) {
      _syncBackToTop();
    }
    return moved;
  }

  void _applyPageResult({
    required int pageLoaded,
    required FetchComicResult response,
    required Map<String, bool>? viewedMarks,
    bool isShiftRefetch = false,
  }) {
    final maxPage = response.maxPage < 1 ? 1 : response.maxPage;
    final uniqueComics = _dedupOfficialOrder(response.comics);
    _recordPositionPage(pageLoaded, response, uniqueComics);
    if (uniqueComics.isNotEmpty) {
      _awaitingAppendLayout = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) {
          return;
        }
        _awaitingAppendLayout = false;
        if (_hasUserScrolledForward &&
            _lastReprioritizedFirstVisible > 0 &&
            _lastReprioritizedLastVisible >= _lastReprioritizedFirstVisible) {
          _reprioritizeVisibleCoverQueue(
            firstVisible: _lastReprioritizedFirstVisible,
            lastVisible: math.min(
              _data.length - 1,
              _lastReprioritizedLastVisible + currentComicListCrossAxisCount(),
            ),
            force: true,
          );
        }
      });
    }
    setState(() {
      _hasLoadedOnce = true;
      _refetchPrevPageForShift = false;
      _nextPage = pageLoaded + 1;
      if (!isShiftRefetch) {
        _loadedPagesInStream++;
      }
      _data.addAll(uniqueComics);
      if (uniqueComics.isNotEmpty) {
        _markDataChanged();
      }
      if (viewedMarks != null && viewedMarks.isNotEmpty) {
        _viewedMap.addAll(viewedMarks);
      }
      _maxPage = maxPage;
      _joinSuccess = true;
      _joinError = null;
      _joining = false;
    });
    _syncBackToTop();
    if (pageLoaded == 1 &&
        _nextPage == 2 &&
        maxPage >= 2 &&
        !_shortFirstPagePrefetchTriggered) {
      _scheduleShortFirstPagePrefetchIfNeeded(
        expectedLoadVersion: _loadVersion,
      );
    }
    _scheduleIdleNextPagePrefetch();
  }

  bool _commitPrefetchedPageIfReady() {
    final expectedPage = _effectiveNextPageToFetch;
    final entry = _prefetchedPage;
    if (entry == null ||
        entry.pageNumber != expectedPage ||
        entry.loadVersion != _loadVersion ||
        entry.prefetchEpoch != _prefetchEpoch) {
      return false;
    }
    final wasShiftRefetch = _refetchPrevPageForShift;
    _prefetchedPage = null;
    _inFlightPagePrefetch = null;
    _autoPrefetchAttempts.remove(entry.pageNumber);
    // Never skip pre-warming the committed page's first row of covers even when
    // committing directly at the bottom threshold.
    _warmCrossPageCovers(
      entry.response.comics,
      coverCacheWidth:
          _lastKnownCoverCacheWidth ??
          estimateComicListCoverCacheWidth(context),
    );
    _applyPageResult(
      pageLoaded: entry.pageNumber,
      response: entry.response,
      viewedMarks: entry.viewedMarks,
      isShiftRefetch: wasShiftRefetch,
    );
    return true;
  }

  Future<void> _join() async {
    if (_joining || _refreshing || _nextPage > _maxPage) {
      return;
    }
    _removedDuringLoad.clear();
    if (_commitPrefetchedPageIfReady()) {
      return;
    }

    final loadVersion = _loadVersion;
    final wasShiftRefetch = _refetchPrevPageForShift;
    final pageToLoad = _effectiveNextPageToFetch;

    // Deduplicate against an already-in-flight background prefetch for the
    // exact same page, load version, and prefetch epoch so we never send a
    // duplicate page or viewed-mark request.
    final reusableFlight =
        _inFlightPagePrefetch != null &&
            _inFlightPagePrefetch!.pageNumber == pageToLoad &&
            _inFlightPagePrefetch!.loadVersion == loadVersion &&
            _inFlightPagePrefetch!.prefetchEpoch == _prefetchEpoch
        ? _inFlightPagePrefetch
        : null;

    final completer = Completer<void>();
    _activeJoinCompleter = completer;
    _joiningPage = pageToLoad;

    final sw = Stopwatch()..start();
    try {
      setState(() {
        _joining = true;
        _joinError = null;
      });
      final FetchComicResult response;
      final Map<String, bool>? viewedMarks;
      if (reusableFlight != null) {
        reusableFlight.adoptedLoadVersion = loadVersion;
        _inFlightPagePrefetch = null;
        final entry = await reusableFlight.future;
        sw.stop();
        if (!mounted || loadVersion != _loadVersion) {
          return;
        }
        response = entry.response;
        viewedMarks = entry.viewedMarks;
      } else {
        response = await widget.onPage(pageToLoad);
        sw.stop();
        if (!mounted || loadVersion != _loadVersion) {
          return;
        }
        _networkEstimator.recordPageSuccess(sw.elapsed);
        viewedMarks = await _fetchViewedMarksFor(response.comics);
        if (!mounted || loadVersion != _loadVersion) {
          return;
        }
      }
      _autoPrefetchAttempts.remove(pageToLoad);
      _retryOnNetworkReturn = false;
      _recovery.clear();
      _applyPageResult(
        pageLoaded: pageToLoad,
        response: response,
        viewedMarks: viewedMarks,
        isShiftRefetch: wasShiftRefetch,
      );
    } catch (e) {
      sw.stop();
      if (!mounted || loadVersion != _loadVersion) {
        return;
      }
      _removedDuringLoad.clear();
      _networkEstimator.recordPageFailure();
      final wasAutomaticRecovery = _retryOnNetworkReturn;
      _retryOnNetworkReturn = false;
      _recovery.failed(
        network:
            errorType('$e') == errorTypeNetwork &&
            _networkPolicy.kind == FeedNetworkKind.offline,
        automatic: wasAutomaticRecovery,
      );
      setState(() {
        _joinSuccess = false;
        _joinError = e;
        _joining = false;
      });
    } finally {
      if (identical(_activeJoinCompleter, completer)) {
        _activeJoinCompleter = null;
        _joiningPage = null;
      }
      if (!completer.isCompleted) {
        completer.complete();
      }
    }
  }

  @override
  Future<void> refreshFirstPage({bool silent = false}) async {
    if (!mounted) {
      return;
    }
    if (_deleting || _moving || _selected != null) {
      if (silent) {
        _pendingSilentRefresh = true;
      }
      return;
    }
    if (_refreshing) {
      if (silent) {
        _pendingSilentRefresh = true;
      }
      return;
    }
    await _runRefresh(silent: silent);
  }

  Future<void> _onRefresh() async {
    if (_refreshing || (_joining && _data.isEmpty)) {
      return;
    }
    widget.onManualRefresh?.call();
    await _runRefresh(silent: false);
  }

  Future<void> _runRefresh({required bool silent}) async {
    if (_refreshing) {
      if (silent) {
        _pendingSilentRefresh = true;
      }
      return;
    }
    _pendingSilentRefresh = false;
    final loadVersion = ++_loadVersion;
    _removedDuringLoad.clear();
    _clearActiveJoin();
    _cancelPendingPrefetch(resetFailures: true);
    if (!silent) {
      _networkEstimator.resetBackoffOnManualAction();
    }
    setState(() {
      _refreshing = true;
      _joining = false;
    });
    _syncPrefetchActivity();
    final sw = Stopwatch()..start();
    try {
      final response = await widget.onPage(1);
      sw.stop();
      if (!mounted || loadVersion != _loadVersion) {
        return;
      }
      _networkEstimator.recordPageSuccess(sw.elapsed);
      final viewedMarks = await _fetchViewedMarksFor(
        response.comics,
        forceRefresh: true,
      );
      if (!mounted || loadVersion != _loadVersion) {
        return;
      }
      final maxPage = response.maxPage < 1 ? 1 : response.maxPage;
      _seenComicIds.clear();
      final uniqueComics = _dedupOfficialOrder(response.comics);
      _positionByComic.clear();
      _recordPositionPage(1, response, uniqueComics);
      setState(() {
        _data
          ..clear()
          ..addAll(uniqueComics);
        _markDataChanged();
        if (viewedMarks != null) {
          _viewedMap
            ..clear()
            ..addAll(viewedMarks);
        } else if (!_enableViewedMark || response.comics.isEmpty) {
          _viewedMap.clear();
        }
        _maxPage = maxPage;
        _nextPage = 2;
        _loadedPagesInStream = 1;
        _hasLoadedOnce = true;
        _refetchPrevPageForShift = false;
        _hasUserScrolledForward = false;
        _shortFirstPagePrefetchTriggered = false;
        _lastReprioritizedFirstVisible = -1;
        _lastReprioritizedLastVisible = -1;
        _joinSuccess = true;
        _joinError = null;
        _joining = false;
        _refreshing = false;
        _updateSelected(null);
      });
      if (silent && _controller.hasClients && _controller.position.pixels > 0) {
        _controller.jumpTo(0.0);
      }
      _syncBackToTop();
      _syncPrefetchActivity();
      if (maxPage >= 2) {
        _scheduleShortFirstPagePrefetchIfNeeded(
          expectedLoadVersion: loadVersion,
        );
      }
    } catch (e) {
      sw.stop();
      if (!mounted || loadVersion != _loadVersion) {
        return;
      }
      _removedDuringLoad.clear();
      _networkEstimator.recordPageFailure();
      final isNetwork = errorType('$e') == errorTypeNetwork;
      if (_data.isNotEmpty) {
        setState(() {
          _refreshing = false;
        });
        _syncPrefetchActivity();
        if (!silent) {
          defaultToast(context, isNetwork ? '连接不上啦, 请检查网络' : '刷新失败，请稍后重试');
        }
        return;
      }
      setState(() {
        _refreshing = false;
        _joinSuccess = false;
        _joinError = e;
      });
      _syncPrefetchActivity();
    } finally {
      _flushPendingSilentRefreshIfReady();
    }
  }

  void _startBackgroundPagePrefetch(
    int targetPage, {
    required int? coverCacheWidth,
  }) {
    if (!_isPrefetchActive ||
        _joining ||
        !_joinSuccess ||
        targetPage > _maxPage ||
        targetPage < 1) {
      return;
    }
    if (_prefetchedPage != null &&
        _prefetchedPage!.pageNumber == targetPage &&
        _prefetchedPage!.loadVersion == _loadVersion &&
        _prefetchedPage!.prefetchEpoch == _prefetchEpoch) {
      return;
    }
    if (_inFlightPagePrefetch != null &&
        _inFlightPagePrefetch!.pageNumber == targetPage &&
        _inFlightPagePrefetch!.loadVersion == _loadVersion &&
        _inFlightPagePrefetch!.prefetchEpoch == _prefetchEpoch) {
      return;
    }
    if (_networkEstimator.isPageInBackoff) {
      return;
    }
    final attempts = _autoPrefetchAttempts[targetPage] ?? 0;
    if (attempts >= widget.prefetchConfig.maxAutoPrefetchAttemptsPerPage) {
      return;
    }
    _autoPrefetchAttempts[targetPage] = attempts + 1;

    final loadVersion = _loadVersion;
    final prefetchEpoch = _prefetchEpoch;
    final sw = Stopwatch()..start();
    final Future<FetchComicResult> pageFuture;
    try {
      pageFuture = widget.onPage(targetPage);
    } catch (_) {
      _networkEstimator.recordPageFailure();
      return;
    }
    final flight = _createInFlightPagePrefetch(
      pageNumber: targetPage,
      loadVersion: loadVersion,
      prefetchEpoch: prefetchEpoch,
      pageFuture: pageFuture,
      stopwatch: sw,
      isStillCurrent: (adoptedLoadVersion) =>
          mounted &&
          (adoptedLoadVersion != null
              ? adoptedLoadVersion == _loadVersion
              : loadVersion == _loadVersion &&
                    prefetchEpoch == _prefetchEpoch &&
                    _isPrefetchActive &&
                    targetPage == _effectiveNextPageToFetch),
      onPageSuccess: _networkEstimator.recordPageSuccess,
      fetchViewedMarks: _fetchViewedMarksFor,
    );
    _inFlightPagePrefetch = flight;

    unawaited(() async {
      try {
        final entry = await flight.future;
        if (identical(_inFlightPagePrefetch, flight)) {
          _inFlightPagePrefetch = null;
        }
        if (flight.adoptedLoadVersion != null ||
            !mounted ||
            loadVersion != _loadVersion ||
            prefetchEpoch != _prefetchEpoch ||
            !_isPrefetchActive ||
            targetPage != _effectiveNextPageToFetch) {
          return;
        }
        _prefetchedPage = entry;

        // Always pre-warm the first row of covers from the prefetched next
        // page within the strict adaptive cover budget (even if we commit
        // directly below, so page boundaries never skip cover warming).
        _warmCrossPageCovers(
          entry.response.comics,
          coverCacheWidth:
              coverCacheWidth ??
              _lastKnownCoverCacheWidth ??
              estimateComicListCoverCacheWidth(context),
        );

        // If the user has already started scrolling forward and is now inside
        // the seamless commit threshold, commit immediately with zero waiting
        // spinner. Do not auto-commit before the user scrolls (short first
        // screen stays buffered until the user scrolls down).
        if (_hasUserScrolledForward &&
            _controller.hasClients &&
            !_joining &&
            _joinSuccess) {
          final pos = _controller.position;
          final remaining = math.max(0.0, pos.maxScrollExtent - pos.pixels);
          final estPageH = _estimatedPageHeight(
            pos.maxScrollExtent,
            pos.viewportDimension,
          );
          if (remaining <=
              _networkEstimator.seamlessCommitLeadPx(
                pos.viewportDimension,
                loadedPages: _loadedPagesInStream,
                estimatedPageHeight: estPageH,
              )) {
            _commitPrefetchedPageIfReady();
          }
        }
      } catch (_) {
        sw.stop();
        if (identical(_inFlightPagePrefetch, flight)) {
          _inFlightPagePrefetch = null;
        }
        if (flight.adoptedLoadVersion != null ||
            !mounted ||
            loadVersion != _loadVersion ||
            prefetchEpoch != _prefetchEpoch) {
          return;
        }
        _networkEstimator.recordPageFailure();
      }
    }());
  }

  void _warmCrossPageCovers(
    List<ComicSimple> nextPageComics, {
    required int? coverCacheWidth,
  }) {
    if (!_isPrefetchActive || nextPageComics.isEmpty) {
      return;
    }
    final warmTarget = _networkEstimator.crossPageCoverWarmCountForColumns(
      currentComicListCrossAxisCount(),
    );
    final count = math.min(nextPageComics.length, warmTarget);
    final urls = <String>[
      for (var i = 0; i < count; i++) nextPageComics[i].cover,
    ];
    _coverPrefetcher.scheduleCovers(urls, cacheWidth: coverCacheWidth);
  }

  Future<Map<String, bool>?> _fetchViewedMarksFor(
    List<ComicSimple> comics, {
    bool forceRefresh = false,
  }) async {
    if (!_enableViewedMark) {
      return null;
    }
    final ids =
        (forceRefresh
                ? comics.map((e) => e.id)
                : comics
                      .map((e) => e.id)
                      .where((id) => !_viewedMap.containsKey(id.toString())))
            .toSet()
            .toList(growable: false);
    if (ids.isEmpty) {
      return forceRefresh ? const <String, bool>{} : null;
    }
    try {
      return await methods.hasViewLogs(ids);
    } catch (_) {
      return null;
    }
  }

  void _onScrollMetrics(FeedScrollSnapshot snapshot) {
    _syncBackToTop();
    if (widget.sequentialOnly ||
        (widget.controller != null && _viewport.moving)) {
      return;
    }
    if (!_controller.hasClients || _refreshing) {
      return;
    }
    _lastKnownCoverCacheWidth = snapshot.coverCacheWidth;

    if (!widget.prefetchConfig.enabled) {
      if (_joining || !_joinSuccess || _nextPage > _maxPage) {
        return;
      }
      if (snapshot.pixels + 100 > snapshot.maxScrollExtent) {
        _join();
      }
      return;
    }

    final velocity = _coverPrefetcher.updateScrollVelocity(snapshot.delta);
    final direction = snapshot.direction;

    if (direction == FeedScrollDirection.forward) {
      _hasUserScrolledForward = true;
      _reprioritizeVisibleCoverQueue(
        firstVisible: snapshot.firstVisibleIndex,
        lastVisible: snapshot.lastVisibleIndex,
      );
      _scheduleDirectionalCovers(snapshot, forward: true);
      _maybePrefetchOrCommitNextPage(snapshot, velocity: velocity);
      return;
    }

    if (direction == FeedScrollDirection.reverse) {
      _reprioritizeVisibleCoverQueue(
        firstVisible: snapshot.firstVisibleIndex,
        lastVisible: snapshot.lastVisibleIndex,
      );
      _scheduleDirectionalCovers(snapshot, forward: false);
      return;
    }

    // ScrollEndNotification (idle after gesture): only act if user already
    // scrolled forward and landed near the bottom.
    if (_hasUserScrolledForward &&
        !_awaitingAppendLayout &&
        snapshot.pixels > 0 &&
        !_joining &&
        _joinSuccess &&
        _nextPage <= _maxPage) {
      final estPageH = _estimatedPageHeight(
        snapshot.maxScrollExtent,
        snapshot.viewportDimension,
      );
      if (snapshot.remainingExtent <=
          _networkEstimator.seamlessCommitLeadPx(
            snapshot.viewportDimension,
            loadedPages: _loadedPagesInStream,
            estimatedPageHeight: estPageH,
          )) {
        if (_commitPrefetchedPageIfReady()) {
          return;
        }
      }
      if (snapshot.remainingExtent <= 100) {
        _join();
      }
    }
  }

  void _reprioritizeVisibleCoverQueue({
    required int firstVisible,
    required int lastVisible,
    bool force = false,
  }) {
    if (!_isFeedVisible || _data.isEmpty || lastVisible < firstVisible) {
      return;
    }
    final clampedFirst = firstVisible.clamp(0, _data.length - 1);
    final clampedLast = lastVisible.clamp(clampedFirst, _data.length - 1);
    if (!force &&
        clampedFirst == _lastReprioritizedFirstVisible &&
        clampedLast == _lastReprioritizedLastVisible) {
      return;
    }
    _lastReprioritizedFirstVisible = clampedFirst;
    _lastReprioritizedLastVisible = clampedLast;
    // Never reorder while still at the top of the first screen.
    if (clampedFirst <= 0) {
      return;
    }
    final offscreenUrls = <String>[];
    final aboveStart = math.max(0, clampedFirst - 16);
    for (var i = aboveStart; i < clampedFirst; i++) {
      offscreenUrls.add(_data[i].cover);
    }
    final belowEnd = math.min(_data.length - 1, clampedLast + 8);
    for (var i = clampedLast + 1; i <= belowEnd; i++) {
      offscreenUrls.add(_data[i].cover);
    }
    if (offscreenUrls.isEmpty) {
      return;
    }
    final onscreenUrls = <String>[
      for (var i = clampedFirst; i <= clampedLast; i++) _data[i].cover,
    ];
    methods.deprioritizeOffscreenVisibleImages(
      offscreenUrls: offscreenUrls,
      onscreenUrls: onscreenUrls,
    );
  }

  void _scheduleDirectionalCovers(
    FeedScrollSnapshot snapshot, {
    required bool forward,
  }) {
    if (!_isPrefetchActive || _data.isEmpty) {
      return;
    }
    final urls = <String>[];
    if (forward) {
      final lookahead = _networkEstimator.forwardCoverLookahead;
      final start = snapshot.lastVisibleIndex + 1;
      final end = math.min(_data.length - 1, start + lookahead - 1);
      for (var i = start; i <= end; i++) {
        urls.add(_data[i].cover);
      }
      // If next page is already prefetched and remaining items on current page
      // are fewer than the lookahead window, fill the remainder with the first
      // covers of the prefetched page so page boundaries have zero blank cover.
      final prefetched = _prefetchedPage;
      if (prefetched != null &&
          prefetched.pageNumber == _effectiveNextPageToFetch &&
          prefetched.loadVersion == _loadVersion &&
          prefetched.prefetchEpoch == _prefetchEpoch &&
          urls.length < lookahead) {
        final room = math.min(
          lookahead - urls.length,
          _networkEstimator.crossPageCoverWarmCountForColumns(
            currentComicListCrossAxisCount(),
          ),
        );
        final nextComics = prefetched.response.comics;
        for (var i = 0; i < nextComics.length && i < room; i++) {
          urls.add(nextComics[i].cover);
        }
      }
    } else {
      final lookahead = _networkEstimator.reverseCoverLookahead;
      final start = snapshot.firstVisibleIndex - 1;
      final end = math.max(0, start - lookahead + 1);
      for (var i = start; i >= end; i--) {
        urls.add(_data[i].cover);
      }
    }
    _coverPrefetcher.scheduleCovers(urls, cacheWidth: snapshot.coverCacheWidth);
  }

  void _maybePrefetchOrCommitNextPage(
    FeedScrollSnapshot snapshot, {
    required double velocity,
  }) {
    if (_joining ||
        _refreshing ||
        _awaitingAppendLayout ||
        !_joinSuccess ||
        _nextPage > _maxPage) {
      return;
    }
    final remaining = snapshot.remainingExtent;
    final estPageH = _estimatedPageHeight(
      snapshot.maxScrollExtent,
      snapshot.viewportDimension,
    );
    final commitLead = _networkEstimator.seamlessCommitLeadPx(
      snapshot.viewportDimension,
      loadedPages: _loadedPagesInStream,
      estimatedPageHeight: estPageH,
    );
    final prefetchLead = _networkEstimator.pagePrefetchLeadPx(
      viewportDimension: snapshot.viewportDimension,
      velocityPxPerSec: velocity,
      loadedPages: _loadedPagesInStream,
      estimatedPageHeight: estPageH,
    );

    if (remaining <= commitLead && _commitPrefetchedPageIfReady()) {
      return;
    }
    if (remaining <= prefetchLead) {
      _startBackgroundPagePrefetch(
        _effectiveNextPageToFetch,
        coverCacheWidth: snapshot.coverCacheWidth,
      );
    }
    final joinLead = _networkEstimator.foregroundJoinLeadPx(
      snapshot.viewportDimension,
    );
    if (remaining <= joinLead || snapshot.isOverscrollForward) {
      _join();
    }
  }

  Future<void> _onJump() async {
    if (widget.sequentialOnly) return;
    if (_joining || _refreshing) {
      defaultToast(context, "尚有页面数据正在加载中，请稍后");
      return;
    }
    final effectiveMaxPage = math.max(1, _maxPage);
    final currentLoaded = (_nextPage - 1).clamp(1, effectiveMaxPage);
    final page = await _showPageJumpDialog(
      context,
      currentPage: currentLoaded,
      maxPage: effectiveMaxPage,
    );
    if (page == null || !mounted || widget.sequentialOnly) {
      return;
    }
    await _jumpToPage(page);
  }

  Future<void> _jumpToPage(
    int page, {
    bool prefetchShortFirstPage = true,
  }) async {
    if (widget.sequentialOnly) return;
    _loadVersion++;
    _removedDuringLoad.clear();
    _clearActiveJoin();
    _cancelPendingPrefetch(resetFailures: true);
    _networkEstimator.resetBackoffOnManualAction();
    _hasUserScrolledForward = false;
    _shortFirstPagePrefetchTriggered = !prefetchShortFirstPage;
    _loadedPagesInStream = 0;
    _lastReprioritizedFirstVisible = -1;
    _lastReprioritizedLastVisible = -1;
    _refetchPrevPageForShift = false;
    _hasLoadedOnce = false;
    _data.clear();
    _markDataChanged();
    _seenComicIds.clear();
    _positionByComic.clear();
    _nextPage = page;
    _refreshing = false;
    _joining = false;
    _joinSuccess = true;
    _joinError = null;
    _updateSelected(null);
    _viewedMap.clear();
    _key = UniqueKey();
    setState(() {});
    _syncBackToTop();
    _syncPrefetchActivity();
    await _join();
  }

  Widget? _buildLoadingCard() {
    if (_joining) {
      return Card(
        child: Column(
          children: [
            Container(
              padding: const EdgeInsets.only(top: 10, bottom: 10),
              child: const CupertinoActivityIndicator(radius: 14),
            ),
            const Text('加载中'),
          ],
        ),
      );
    }
    if (!_joinSuccess) {
      return _incrementalRetry(_joinError ?? '加载失败', () {
        _recovery.clear();
        _retryOnNetworkReturn = false;
        _networkEstimator.resetBackoffOnManualAction();
        _autoPrefetchAttempts.remove(_nextPage);
        unawaited(_join());
      });
    }
    if (_hasLoadedOnce &&
        _nextPage <= _maxPage &&
        !widget.sequentialOnly &&
        !pagerNetworkAllowsPrefetch(_networkPolicy)) {
      return _buildLoadMoreCard();
    }
    return null;
  }

  Widget _buildLoadMoreCard() {
    return Card(
      key: comicPagerLoadMoreKey,
      child: InkWell(
        onTap: () {
          if (_joining || _refreshing || !_joinSuccess) {
            return;
          }
          _networkEstimator.resetBackoffOnManualAction();
          _autoPrefetchAttempts.remove(_effectiveNextPageToFetch);
          unawaited(_join());
        },
        child: const Center(
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: 8, vertical: 8),
            child: Text('加载下一页', textAlign: TextAlign.center),
          ),
        ),
      ),
    );
  }

  void _loadNextPageManually() {
    if (_joining || _refreshing || _nextPage > _maxPage) {
      return;
    }
    _recovery.clear();
    _retryOnNetworkReturn = false;
    _networkEstimator.resetBackoffOnManualAction();
    _autoPrefetchAttempts.remove(_effectiveNextPageToFetch);
    unawaited(_join());
  }

  Future<void> _handleSwitchMirror() async {
    final changed = await chooseHost(context);
    if (!changed || !widget.refreshOnHostChange || !mounted) {
      return;
    }
    _recovery.clear();
    _retryOnNetworkReturn = false;
    _networkEstimator.resetBackoffOnManualAction();
    _autoPrefetchAttempts.remove(_effectiveNextPageToFetch);
    _join();
  }

  Widget _buildStreamBody(BuildContext context) {
    if (_data.isEmpty) {
      if (_joining && !_hasLoadedOnce) {
        return const ComicFeedSkeleton();
      }
      if (!_joining && !_joinSuccess) {
        return RefreshIndicator(
          key: const ValueKey<String>('stream_pager_error'),
          onRefresh: _onRefresh,
          child: _buildFullErrorView(
            context,
            error: _joinError,
            onRetry: () {
              _recovery.clear();
              _retryOnNetworkReturn = false;
              _networkEstimator.resetBackoffOnManualAction();
              _autoPrefetchAttempts.remove(_effectiveNextPageToFetch);
              _join();
            },
            onSwitchMirror: () => unawaited(_handleSwitchMirror()),
          ),
        );
      }
      if (_hasLoadedOnce && !_joining && _joinSuccess) {
        return RefreshIndicator(
          key: const ValueKey<String>('stream_pager_empty'),
          onRefresh: _onRefresh,
          child: _buildEmptyListView(
            context,
            title: widget.emptyTitle,
            onRefresh: _onRefresh,
          ),
        );
      }
    }
    final visibleData = _visibleData;
    if (visibleData.isEmpty && widget.itemFilter != null) {
      final hasMorePages = _hasLoadedOnce && _nextPage <= _maxPage;
      final filterContext = ComicPagerFilterEmptyContext(
        totalLoadedCount: _data.length,
        loadedPages: (_nextPage - 1).clamp(0, _maxPage),
        maxPage: _maxPage,
        hasMorePages: hasMorePages,
        isLoadingNextPage: _joining,
        loadNextPageError: !_joining && !_joinSuccess ? _joinError : null,
        onLoadNextPage: hasMorePages ? _loadNextPageManually : null,
      );
      return RefreshIndicator(
        onRefresh: _onRefresh,
        child:
            widget.filterEmptyBuilder?.call(context, filterContext) ??
            _buildFilterEmptyView(
              context,
              title: widget.filterEmptyTitle ?? '没有匹配的已加载作品',
              filterContext: filterContext,
              onClearFilter: widget.onClearFilter,
            ),
      );
    }
    return FeedVisibilityScope(
      isActive: _isFeedVisible,
      activeListenable: _feedVisibleNotifier,
      child: RefreshIndicator(
        onRefresh: _onRefresh,
        child: ComicList(
          key: _key,
          controller: _controller,
          onScrollMetrics: _onScrollMetrics,
          onCoverNetworkMetric: _networkEstimator.recordCoverMetric,
          onCoverNetworkError: _networkEstimator.recordCoverFailure,
          data: visibleData,
          dataVersion: _visibleDataVersion,
          selected: _selected,
          showViewedMark: _enableViewedMark,
          viewedMap: _viewedMap,
          showDownloadedMark: widget.showDownloadedMark,
          downloadedIds: widget.downloadedIds,
          append: _buildLoadingCard(),
          menus: _effectiveMenus,
          onComicInfoClosed: _refreshViewedMarkFor,
          onDeleteFavourite: (comic) =>
              _deleteItems(<ComicSimple>[comic], isBatch: false),
          onItemLongPressSelect: widget.longPressToSelect
              ? _onLongPressSelectItem
              : null,
          onItemQuickActions:
              widget.enableDiscoveryQuickActions && !widget.longPressToSelect
              ? _onItemQuickActions
              : null,
          onSelectionItemToggled: _onSelectionItemToggled,
          onSelectionChanged: () {
            if (mounted) {
              setState(() {});
            }
          },
          onRequestRemoveFavourite: widget.showShelfItemRemoveAction
              ? _onTapSingleRemove
              : null,
          deleting: _isMutating,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        _buildPagerBar(),
        Expanded(
          child: SkeletonContentSwitcher(child: _buildStreamBody(context)),
        ),
      ],
    );
  }

  PreferredSize _buildPagerBar() {
    final visibleData = _visibleData;
    final selecting = _selected != null;
    final disabledColor = Theme.of(context).disabledColor;
    final pageLabel = widget.sequentialOnly
        ? '已加载 ${_nextPage - 1} 页'
        : '已加载 ${(_nextPage - 1).clamp(0, _maxPage)} / $_maxPage 页';
    return _buildSharedPagerBar(
      context,
      children: [
        if (!selecting) ...[
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: _buildPageCounterControl(
                context,
                label: pageLabel,
                sequentialOnly: widget.sequentialOnly,
                onTap: _onJump,
              ),
            ),
          ),
          if ((widget.sequentialOnly ||
                  (_data.isNotEmpty &&
                      visibleData.isEmpty &&
                      widget.itemFilter != null)) &&
              _hasLoadedOnce &&
              _nextPage <= _maxPage)
            _buildPagerBarAction(
              key: comicPagerLoadMoreKey,
              label: '下一页',
              onTap:
                  _joining ||
                      _refreshing ||
                      (widget.sequentialOnly && !_joinSuccess)
                  ? null
                  : _loadNextPageManually,
              color:
                  _joining ||
                      _refreshing ||
                      (widget.sequentialOnly && !_joinSuccess)
                  ? disabledColor
                  : null,
            ),
          _buildPagerBarAction(
            label: '选择',
            onTap: visibleData.isEmpty
                ? null
                : () {
                    _updateSelected([]);
                    setState(() {});
                  },
            color: visibleData.isEmpty ? disabledColor : null,
          ),
        ] else
          ..._buildSelectionBarActions(context, visibleData: visibleData),
      ],
    );
  }
}

class _PagerPager extends _ComicPagerModeWidget {
  const _PagerPager({
    required super.onPage,
    required super.menus,
    required super.showViewedMark,
    super.showDownloadedMark,
    super.downloadedIds,
    super.onSelectionModeChanged,
    super.prefetchConfig,
    super.emptyTitle,
    super.onDeleteItems,
    super.onMoveItems,
    super.itemFilter,
    super.onClearFilter,
    super.filterEmptyTitle,
    super.filterEmptyBuilder,
    super.onLoadedItemsChanged,
    super.onManualRefresh,
    super.controller,
    super.sequentialOnly,
    super.longPressToSelect,
    super.enableDiscoveryQuickActions,
    super.showShelfItemRemoveAction,
    super.deleteActionLabel,
    super.deletingActionLabel,
    super.moveActionLabel,
    super.movingActionLabel,
    super.refreshOnHostChange,
    super.testDependencies,
  });

  @override
  State<StatefulWidget> createState() => _PagerPagerState();
}

class _PagerPagerState extends _ComicPagerBaseState<_PagerPager> {
  final _viewport = _ComicPagerViewport(ScrollController());
  int? _verifiedPage;
  int? _appliedPage;
  int _currentPage = 1;
  bool _loading = true;
  bool _loadingNextPageInline = false;
  Object? _inlineNextPageError;
  Object? _error;
  StackTrace? _stackTrace;

  _PrefetchedPageEntry? _prefetchedNextPage;
  Completer<void>? _activeLoadCompleter;
  int? _loadingPage;

  @override
  bool get _isPageLoadOrRefreshInFlight =>
      _loading || _loadingNextPageInline || _refreshing;

  @override
  void _onPagerInit() {
    _load(fromInitState: true);
  }

  @override
  void _clearPrefetchedPage() {
    _prefetchedNextPage = null;
  }

  @override
  void _clearActiveRequest() {
    _clearActiveLoad();
  }

  @override
  void _disposeModeControllers() {
    _viewport.scroll.dispose();
  }

  @override
  void _startPendingSilentRefresh() {
    unawaited(_runPullRefresh(targetPage: 1, silent: true));
  }

  @override
  bool _reconcileAfterItemsRemoved({
    required bool removedAnyFromCurrent,
    required bool stale,
  }) {
    var shouldReloadPage = false;
    if (removedAnyFromCurrent && _data.isEmpty && !_loading && !_refreshing) {
      _updateSelected(null);
      if (_currentPage < _maxPage) {
        shouldReloadPage = true;
      } else if (_currentPage > 1) {
        _currentPage = _currentPage - 1;
        _maxPage = math.max(1, _currentPage);
        shouldReloadPage = true;
      } else {
        _maxPage = 1;
      }
    }
    return shouldReloadPage;
  }

  @override
  void _triggerPostMutationReload() {
    unawaited(_load());
  }

  @override
  void _syncBackToTop() {
    final control = widget.controller;
    if (control == null) return;
    if (_selected != null) {
      control._showFor(this, false);
      return;
    }
    final page = _data.isEmpty ? null : _verifiedPage;
    if (widget.sequentialOnly && page != null && page > 1) {
      control._showFor(this, false);
      return;
    }
    control._showFor(this, _viewport.isPastTop(page));
  }

  @override
  ComicPagerPositionSnapshot? captureCurrentPosition() {
    final pos = _viewport.position;
    final page = _verifiedPage;
    if (!_isFeedVisible ||
        _loading ||
        _refreshing ||
        _error != null ||
        _data.isEmpty ||
        pos == null ||
        page == null) {
      return null;
    }
    final index = _viewport.visibleIndex(context, _data.length);
    final item = _data[index];
    if (item.id <= 0) return null;
    return ComicPagerPositionSnapshot(
      page: page,
      comicId: item.id,
      comicTitle: item.title,
      indexInPage: index,
      scrollOffset: pos.pixels,
    );
  }

  @override
  Future<bool> restorePosition(
    ComicPagerRestoreTarget target, {
    required bool reduceMotion,
  }) async {
    if (!_isFeedVisible ||
        _refreshing ||
        _deleting ||
        _moving ||
        target.page < 1) {
      return false;
    }
    if (widget.sequentialOnly) {
      if (_loading ||
          _error != null ||
          _data.isEmpty ||
          _verifiedPage != target.page) {
        return false;
      }
      final indexed = target.comicId == null
          ? -1
          : _data.indexWhere((item) => item.id == target.comicId);
      if (target.requireComicId && indexed < 0) return false;
      final index = indexed >= 0
          ? indexed
          : target.indexInPage.clamp(0, _data.length - 1).toInt();
      final loadVersion = _loadVersion;
      final moved = await _viewport.reveal(
        context,
        index,
        stillCurrent: () =>
            mounted && _isFeedVisible && loadVersion == _loadVersion,
        reduceMotion: reduceMotion,
      );
      if (mounted && loadVersion == _loadVersion) {
        _syncBackToTop();
      }
      return moved;
    }
    if (_loading && _verifiedPage == null && _data.isEmpty) {
      final pending = _activeLoadCompleter?.future;
      if (pending == null) return false;
      final expectedVersion = _loadVersion;
      await pending;
      if (!mounted ||
          !_isFeedVisible ||
          _error != null ||
          expectedVersion != _loadVersion) {
        return false;
      }
    }
    if (target.page > _maxPage) {
      return false;
    }
    if (_loading &&
        _loadingPage == target.page &&
        _activeLoadCompleter != null) {
      final expectedVersion = _loadVersion;
      await _activeLoadCompleter!.future;
      if (!mounted || expectedVersion != _loadVersion) return false;
    } else if (_loading || target.page != _currentPage || _error != null) {
      final reuseNextPage = !_loading && target.page == _currentPage + 1;
      final expectedVersion = _loadVersion + 1;
      _currentPage = target.page;
      await _load(allowPrefetchReuse: reuseNextPage);
      if (!mounted || expectedVersion != _loadVersion) return false;
    }
    if (!_isFeedVisible ||
        _error != null ||
        _data.isEmpty ||
        _verifiedPage != target.page) {
      return false;
    }
    final indexed = target.comicId == null
        ? -1
        : _data.indexWhere((item) => item.id == target.comicId);
    if (target.requireComicId && indexed < 0) return false;
    final index = indexed >= 0
        ? indexed
        : target.indexInPage.clamp(0, _data.length - 1).toInt();
    final loadVersion = _loadVersion;
    final moved = await _viewport.reveal(
      context,
      index,
      stillCurrent: () =>
          mounted && _isFeedVisible && loadVersion == _loadVersion,
      reduceMotion: reduceMotion,
    );
    if (mounted && loadVersion == _loadVersion) {
      _syncBackToTop();
    }
    return moved;
  }

  @override
  void _onFeedNetworkPolicyChanged() {
    if (!mounted) return;
    final policyChanged =
        _lastNetworkKind != _networkPolicy.kind ||
        _lastNetworkEager != _networkPolicy.eager;
    if (policyChanged) {
      _lastNetworkKind = _networkPolicy.kind;
      _lastNetworkEager = _networkPolicy.eager;
      _cancelPendingPrefetch(resetFailures: false);
    }
    _syncPrefetchActivity();
  }

  void _clearActiveLoad() {
    final completer = _activeLoadCompleter;
    _activeLoadCompleter = null;
    _loadingPage = null;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
  }

  void _applyState(VoidCallback fn, {required bool useSetState}) {
    if (useSetState) {
      if (!mounted) {
        return;
      }
      setState(fn);
    } else {
      fn();
    }
  }

  Future<Map<String, bool>?> _fetchViewedMarksFor(
    List<ComicSimple> comics,
  ) async {
    if (!_enableViewedMark) {
      return null;
    }
    final ids = comics.map((e) => e.id).toList();
    if (ids.isEmpty) {
      return const {};
    }
    try {
      return await methods.hasViewLogs(ids);
    } catch (_) {
      return null;
    }
  }

  void _resetScrollToTopForPageChange(int page) {
    final scroll = _viewport.scroll;
    void apply() {
      if (!mounted ||
          _loading ||
          _error != null ||
          _appliedPage != page ||
          !scroll.hasClients) {
        return;
      }
      final position = _viewport.position;
      if (position == null || position.pixels == 0.0) {
        return;
      }
      position.jumpTo(0.0);
    }

    if (scroll.hasClients) {
      apply();
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) => apply());
    }
  }

  void _applyLoadedPage(
    FetchComicResult response,
    Map<String, bool>? viewedMarks,
  ) {
    final previousPage = _appliedPage;
    final maxPage = response.maxPage < 1 ? 1 : response.maxPage;
    final comics = _removedDuringLoad.isEmpty
        ? response.comics
        : response.comics
              .where(
                (item) => !_removedDuringLoad.contains(_comicItemKey(item)),
              )
              .toList(growable: false);
    _removedDuringLoad.clear();
    setState(() {
      _data
        ..clear()
        ..addAll(comics);
      _markDataChanged();
      if (viewedMarks != null) {
        _viewedMap
          ..clear()
          ..addAll(viewedMarks);
      }
      _maxPage = maxPage;
      if (_currentPage > _maxPage) {
        _currentPage = _maxPage;
      }
      _verifiedPage = response.currentPage == _currentPage
          ? _currentPage
          : null;
      _appliedPage = _currentPage;
      _loading = false;
      _loadingNextPageInline = false;
      _inlineNextPageError = null;
      _error = null;
      _stackTrace = null;
    });
    if (previousPage != null && previousPage != _appliedPage) {
      _resetScrollToTopForPageChange(_appliedPage!);
    }
    _syncBackToTop();
  }

  Future<void> _load({
    bool fromInitState = false,
    bool allowPrefetchReuse = false,
  }) async {
    final targetPage = _currentPage;
    if (allowPrefetchReuse) {
      final cached = _prefetchedNextPage;
      if (cached != null &&
          cached.pageNumber == targetPage &&
          cached.loadVersion == _loadVersion &&
          cached.prefetchEpoch == _prefetchEpoch) {
        _loadVersion++;
        _removedDuringLoad.clear();
        _clearActiveLoad();
        _cancelPendingPrefetch(resetFailures: false);
        _refreshing = false;
        _updateSelected(null);
        _applyLoadedPage(cached.response, cached.viewedMarks);
        _syncPrefetchActivity();
        return;
      }
    }

    final reusableFlight =
        allowPrefetchReuse &&
            _inFlightPagePrefetch != null &&
            _inFlightPagePrefetch!.pageNumber == targetPage &&
            _inFlightPagePrefetch!.loadVersion == _loadVersion &&
            _inFlightPagePrefetch!.prefetchEpoch == _prefetchEpoch
        ? _inFlightPagePrefetch
        : null;

    final loadVersion = ++_loadVersion;
    _removedDuringLoad.clear();
    if (reusableFlight != null) {
      reusableFlight.adoptedLoadVersion = loadVersion;
    }
    _clearActiveLoad();
    _cancelPendingPrefetch(resetFailures: !allowPrefetchReuse);
    final completer = Completer<void>();
    _activeLoadCompleter = completer;
    _loadingPage = targetPage;
    var isSynchronous = fromInitState;
    _applyState(() {
      _updateSelected(null);
      _refreshing = false;
      _loading = true;
      _loadingNextPageInline = false;
      _inlineNextPageError = null;
      _error = null;
      _stackTrace = null;
    }, useSetState: !fromInitState);
    if (!fromInitState) {
      _syncPrefetchActivity();
    }
    final sw = Stopwatch()..start();
    try {
      final FetchComicResult response;
      final Map<String, bool>? viewedMarks;
      if (reusableFlight != null) {
        isSynchronous = false;
        final entry = await reusableFlight.future;
        sw.stop();
        if (!mounted || loadVersion != _loadVersion) {
          return;
        }
        response = entry.response;
        viewedMarks = entry.viewedMarks;
      } else {
        final future = widget.onPage(targetPage);
        isSynchronous = false;
        response = await future;
        sw.stop();
        if (!mounted || loadVersion != _loadVersion) {
          return;
        }
        _networkEstimator.recordPageSuccess(sw.elapsed);
        viewedMarks = await _fetchViewedMarksFor(response.comics);
        if (!mounted || loadVersion != _loadVersion) {
          return;
        }
      }
      _autoPrefetchAttempts.remove(targetPage);
      _applyLoadedPage(response, viewedMarks);
    } catch (e, st) {
      sw.stop();
      if (!mounted || loadVersion != _loadVersion) {
        return;
      }
      _removedDuringLoad.clear();
      _networkEstimator.recordPageFailure();
      _applyState(() {
        _loading = false;
        _error = e;
        _stackTrace = st;
      }, useSetState: !isSynchronous);
    } finally {
      if (identical(_activeLoadCompleter, completer)) {
        _activeLoadCompleter = null;
        _loadingPage = null;
      }
      if (!completer.isCompleted) {
        completer.complete();
      }
    }
  }

  void _onScrollMetrics(FeedScrollSnapshot snapshot) {
    _syncBackToTop();
    if (widget.controller != null && _viewport.moving) return;
    if (!_isPrefetchActive || _loading || _data.isEmpty) {
      return;
    }
    final velocity = _coverPrefetcher.updateScrollVelocity(snapshot.delta);
    final direction = snapshot.direction;
    if (direction == FeedScrollDirection.idle) {
      return;
    }

    final urls = <String>[];
    if (direction == FeedScrollDirection.forward) {
      final lookahead = _networkEstimator.forwardCoverLookahead;
      final start = snapshot.lastVisibleIndex + 1;
      final end = math.min(_data.length - 1, start + lookahead - 1);
      for (var i = start; i <= end; i++) {
        urls.add(_data[i].cover);
      }
      final prefetched = _prefetchedNextPage;
      if (prefetched != null &&
          prefetched.pageNumber == _currentPage + 1 &&
          prefetched.loadVersion == _loadVersion &&
          prefetched.prefetchEpoch == _prefetchEpoch &&
          urls.length < lookahead) {
        final room = math.min(
          lookahead - urls.length,
          _networkEstimator.crossPageCoverWarmCount,
        );
        for (
          var i = 0;
          i < prefetched.response.comics.length && i < room;
          i++
        ) {
          urls.add(prefetched.response.comics[i].cover);
        }
      }
      _coverPrefetcher.scheduleCovers(
        urls,
        cacheWidth: snapshot.coverCacheWidth,
      );

      final nextPage = _currentPage + 1;
      final prefetchLead = _networkEstimator.pagePrefetchLeadPx(
        viewportDimension: snapshot.viewportDimension,
        velocityPxPerSec: velocity,
      );
      if (nextPage <= _maxPage && snapshot.remainingExtent <= prefetchLead) {
        _startBackgroundNextPagePrefetch(
          nextPage,
          coverCacheWidth: snapshot.coverCacheWidth,
        );
      }
    } else {
      final lookahead = _networkEstimator.reverseCoverLookahead;
      final start = snapshot.firstVisibleIndex - 1;
      final end = math.max(0, start - lookahead + 1);
      for (var i = start; i >= end; i--) {
        urls.add(_data[i].cover);
      }
      _coverPrefetcher.scheduleCovers(
        urls,
        cacheWidth: snapshot.coverCacheWidth,
      );
    }
  }

  void _startBackgroundNextPagePrefetch(
    int targetPage, {
    required int? coverCacheWidth,
  }) {
    if (!_isPrefetchActive || _loading || targetPage > _maxPage) {
      return;
    }
    if (_prefetchedNextPage != null &&
        _prefetchedNextPage!.pageNumber == targetPage &&
        _prefetchedNextPage!.loadVersion == _loadVersion &&
        _prefetchedNextPage!.prefetchEpoch == _prefetchEpoch) {
      return;
    }
    if (_inFlightPagePrefetch != null &&
        _inFlightPagePrefetch!.pageNumber == targetPage &&
        _inFlightPagePrefetch!.loadVersion == _loadVersion &&
        _inFlightPagePrefetch!.prefetchEpoch == _prefetchEpoch) {
      return;
    }
    if (_networkEstimator.isPageInBackoff) {
      return;
    }
    final attempts = _autoPrefetchAttempts[targetPage] ?? 0;
    if (attempts >= widget.prefetchConfig.maxAutoPrefetchAttemptsPerPage) {
      return;
    }
    _autoPrefetchAttempts[targetPage] = attempts + 1;

    final loadVersion = _loadVersion;
    final prefetchEpoch = _prefetchEpoch;
    final sw = Stopwatch()..start();
    final Future<FetchComicResult> pageFuture;
    try {
      pageFuture = widget.onPage(targetPage);
    } catch (_) {
      _networkEstimator.recordPageFailure();
      return;
    }
    final flight = _createInFlightPagePrefetch(
      pageNumber: targetPage,
      loadVersion: loadVersion,
      prefetchEpoch: prefetchEpoch,
      pageFuture: pageFuture,
      stopwatch: sw,
      isStillCurrent: (adoptedLoadVersion) =>
          mounted &&
          (adoptedLoadVersion != null
              ? adoptedLoadVersion == _loadVersion
              : loadVersion == _loadVersion &&
                    prefetchEpoch == _prefetchEpoch &&
                    _isPrefetchActive &&
                    targetPage == _currentPage + 1),
      onPageSuccess: _networkEstimator.recordPageSuccess,
      fetchViewedMarks: _fetchViewedMarksFor,
    );
    _inFlightPagePrefetch = flight;

    unawaited(() async {
      try {
        final entry = await flight.future;
        if (identical(_inFlightPagePrefetch, flight)) {
          _inFlightPagePrefetch = null;
        }
        if (flight.adoptedLoadVersion != null ||
            !mounted ||
            loadVersion != _loadVersion ||
            prefetchEpoch != _prefetchEpoch ||
            !_isPrefetchActive ||
            targetPage != _currentPage + 1) {
          return;
        }
        _prefetchedNextPage = entry;
        final warmCount = math.min(
          entry.response.comics.length,
          _networkEstimator.crossPageCoverWarmCount,
        );
        if (warmCount > 0) {
          _coverPrefetcher.scheduleCovers([
            for (var i = 0; i < warmCount; i++) entry.response.comics[i].cover,
          ], cacheWidth: coverCacheWidth);
        }
      } catch (_) {
        sw.stop();
        if (identical(_inFlightPagePrefetch, flight)) {
          _inFlightPagePrefetch = null;
        }
        if (flight.adoptedLoadVersion != null ||
            !mounted ||
            loadVersion != _loadVersion ||
            prefetchEpoch != _prefetchEpoch) {
          return;
        }
        _networkEstimator.recordPageFailure();
      }
    }());
  }

  Future<void> _onRefresh() async {
    if (_loading || _refreshing) {
      return;
    }
    _networkEstimator.resetBackoffOnManualAction();
    await _load();
  }

  @override
  Future<void> refreshFirstPage({bool silent = false}) async {
    if (!mounted) {
      return;
    }
    if (_deleting || _moving || _selected != null) {
      if (silent) {
        _pendingSilentRefresh = true;
      }
      return;
    }
    if (_refreshing || (!silent && _loading)) {
      if (silent) {
        _pendingSilentRefresh = true;
      }
      return;
    }
    await _runPullRefresh(targetPage: 1, silent: silent);
  }

  Future<void> _onPullRefresh() async {
    if (_loading || _refreshing) {
      return;
    }
    widget.onManualRefresh?.call();
    await _runPullRefresh(targetPage: _currentPage, silent: false);
  }

  Future<void> _runPullRefresh({
    required int targetPage,
    required bool silent,
  }) async {
    if (_refreshing || (!silent && _loading)) {
      if (silent) {
        _pendingSilentRefresh = true;
      }
      return;
    }
    _pendingSilentRefresh = false;
    final loadVersion = ++_loadVersion;
    _removedDuringLoad.clear();
    _clearActiveLoad();
    _cancelPendingPrefetch(resetFailures: true);
    if (!silent) {
      _networkEstimator.resetBackoffOnManualAction();
    }
    setState(() {
      _refreshing = true;
    });
    _syncPrefetchActivity();
    final sw = Stopwatch()..start();
    try {
      final response = await widget.onPage(targetPage);
      sw.stop();
      if (!mounted || loadVersion != _loadVersion) {
        return;
      }
      _networkEstimator.recordPageSuccess(sw.elapsed);
      final viewedMarks = await _fetchViewedMarksFor(response.comics);
      if (!mounted || loadVersion != _loadVersion) {
        return;
      }
      _refreshing = false;
      _currentPage = targetPage;
      _updateSelected(null);
      _applyLoadedPage(response, viewedMarks);
      if (silent &&
          _viewport.scroll.hasClients &&
          _viewport.scroll.position.pixels > 0) {
        _viewport.scroll.jumpTo(0.0);
      }
      _syncPrefetchActivity();
    } catch (e, st) {
      sw.stop();
      if (!mounted || loadVersion != _loadVersion) {
        return;
      }
      _removedDuringLoad.clear();
      _networkEstimator.recordPageFailure();
      if (_data.isEmpty && _loading) {
        setState(() {
          _refreshing = false;
          _loading = false;
          _error = e;
          _stackTrace = st;
        });
      } else {
        setState(() {
          _refreshing = false;
        });
      }
      _syncPrefetchActivity();
      if (!silent) {
        final isNetwork = errorType('$e') == errorTypeNetwork;
        defaultToast(context, isNetwork ? '连接不上啦, 请检查网络' : '刷新失败，请稍后重试');
      }
    } finally {
      _flushPendingSilentRefreshIfReady();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) {
      return ContentError(
        error: _error,
        stackTrace: _stackTrace,
        onRefresh: _onRefresh,
        showDetail: false,
        refreshOnHostChange: widget.refreshOnHostChange,
      );
    }
    final visibleData = _visibleData;
    return Scaffold(
      appBar: _buildPagerBar(),
      body: SkeletonContentSwitcher(
        child: _loading
            ? const ComicFeedSkeleton()
            : FeedVisibilityScope(
                key: const ValueKey<String>('pager_body_content'),
                isActive: _isFeedVisible,
                activeListenable: _feedVisibleNotifier,
                child: RefreshIndicator(
                  onRefresh: _onPullRefresh,
                  child: _data.isEmpty
                      ? _buildEmptyListView(
                          context,
                          title: widget.emptyTitle,
                          onRefresh: _onPullRefresh,
                        )
                      : (visibleData.isEmpty && widget.itemFilter != null)
                      ? (() {
                          final filterContext = ComicPagerFilterEmptyContext(
                            totalLoadedCount: _data.length,
                            loadedPages: _currentPage,
                            maxPage: _maxPage,
                            hasMorePages: _currentPage < _maxPage,
                            isLoadingNextPage:
                                _loading || _loadingNextPageInline,
                            loadNextPageError: _inlineNextPageError ?? _error,
                            onLoadNextPage: _currentPage < _maxPage
                                ? _loadNextPageManually
                                : null,
                          );
                          return widget.filterEmptyBuilder?.call(
                                context,
                                filterContext,
                              ) ??
                              _buildFilterEmptyView(
                                context,
                                title: widget.filterEmptyTitle ?? '没有匹配的已加载作品',
                                filterContext: filterContext,
                                onClearFilter: widget.onClearFilter,
                              );
                        })()
                      : ComicList(
                          controller: _viewport.scroll,
                          data: visibleData,
                          dataVersion: _visibleDataVersion,
                          selected: _selected,
                          showViewedMark: _enableViewedMark,
                          viewedMap: _viewedMap,
                          showDownloadedMark: widget.showDownloadedMark,
                          downloadedIds: widget.downloadedIds,
                          menus: _effectiveMenus,
                          onScrollMetrics: _onScrollMetrics,
                          onCoverNetworkMetric:
                              _networkEstimator.recordCoverMetric,
                          onCoverNetworkError:
                              _networkEstimator.recordCoverFailure,
                          onComicInfoClosed: _refreshViewedMarkFor,
                          onDeleteFavourite: (comic) => _deleteItems(
                            <ComicSimple>[comic],
                            isBatch: false,
                          ),
                          onItemLongPressSelect: widget.longPressToSelect
                              ? _onLongPressSelectItem
                              : null,
                          onItemQuickActions:
                              widget.enableDiscoveryQuickActions &&
                                  !widget.longPressToSelect
                              ? _onItemQuickActions
                              : null,
                          onSelectionItemToggled: _onSelectionItemToggled,
                          onSelectionChanged: () {
                            if (mounted) {
                              setState(() {});
                            }
                          },
                          onRequestRemoveFavourite:
                              widget.showShelfItemRemoveAction
                              ? _onTapSingleRemove
                              : null,
                          deleting: _isMutating,
                        ),
                ),
              ),
      ),
    );
  }

  void _loadNextPageManually() {
    if (_loading ||
        _loadingNextPageInline ||
        _refreshing ||
        _currentPage >= _maxPage) {
      return;
    }
    unawaited(_loadNextPageInline());
  }

  Future<void> _loadNextPageInline() async {
    final targetPage = _currentPage + 1;
    if (targetPage > _maxPage) {
      return;
    }
    final cached = _prefetchedNextPage;
    if (cached != null &&
        cached.pageNumber == targetPage &&
        cached.loadVersion == _loadVersion &&
        cached.prefetchEpoch == _prefetchEpoch) {
      _loadVersion++;
      _removedDuringLoad.clear();
      _clearActiveLoad();
      _cancelPendingPrefetch(resetFailures: false);
      _refreshing = false;
      _currentPage = targetPage;
      _updateSelected(null);
      _applyLoadedPage(cached.response, cached.viewedMarks);
      _syncPrefetchActivity();
      return;
    }

    final reusableFlight =
        _inFlightPagePrefetch != null &&
            _inFlightPagePrefetch!.pageNumber == targetPage &&
            _inFlightPagePrefetch!.loadVersion == _loadVersion &&
            _inFlightPagePrefetch!.prefetchEpoch == _prefetchEpoch
        ? _inFlightPagePrefetch
        : null;

    final loadVersion = ++_loadVersion;
    _removedDuringLoad.clear();
    if (reusableFlight != null) {
      reusableFlight.adoptedLoadVersion = loadVersion;
    }
    _clearActiveLoad();
    _cancelPendingPrefetch(resetFailures: false);
    final completer = Completer<void>();
    _activeLoadCompleter = completer;
    _loadingPage = targetPage;
    setState(() {
      _updateSelected(null);
      _loadingNextPageInline = true;
      _inlineNextPageError = null;
    });
    _syncPrefetchActivity();
    final sw = Stopwatch()..start();
    try {
      final FetchComicResult response;
      final Map<String, bool>? viewedMarks;
      if (reusableFlight != null) {
        final entry = await reusableFlight.future;
        sw.stop();
        if (!mounted || loadVersion != _loadVersion) {
          return;
        }
        response = entry.response;
        viewedMarks = entry.viewedMarks;
      } else {
        response = await widget.onPage(targetPage);
        sw.stop();
        if (!mounted || loadVersion != _loadVersion) {
          return;
        }
        _networkEstimator.recordPageSuccess(sw.elapsed);
        viewedMarks = await _fetchViewedMarksFor(response.comics);
        if (!mounted || loadVersion != _loadVersion) {
          return;
        }
      }
      _autoPrefetchAttempts.remove(targetPage);
      _currentPage = targetPage;
      _applyLoadedPage(response, viewedMarks);
      _syncPrefetchActivity();
    } catch (e) {
      sw.stop();
      if (!mounted || loadVersion != _loadVersion) {
        return;
      }
      _removedDuringLoad.clear();
      _networkEstimator.recordPageFailure();
      setState(() {
        _loadingNextPageInline = false;
        _inlineNextPageError = e;
      });
      _syncPrefetchActivity();
    } finally {
      if (identical(_activeLoadCompleter, completer)) {
        _activeLoadCompleter = null;
        _loadingPage = null;
      }
      if (!completer.isCompleted) {
        completer.complete();
      }
    }
  }

  Future<void> _onJump() async {
    if (widget.sequentialOnly) return;
    final page = await _showPageJumpDialog(
      context,
      currentPage: _currentPage,
      maxPage: _maxPage,
    );
    if (page == null || !mounted || widget.sequentialOnly) {
      return;
    }
    _currentPage = page;
    _load();
  }

  PreferredSize _buildPagerBar() {
    final visibleData = _visibleData;
    final selecting = _selected != null;
    final disabledColor = Theme.of(context).disabledColor;
    final pageLabel = widget.sequentialOnly
        ? '第 $_currentPage 页'
        : '第 $_currentPage / $_maxPage 页';
    final canGoPrev = _currentPage > 1;
    final canGoNext = _currentPage < _maxPage;
    return _buildSharedPagerBar(
      context,
      children: [
        if (!selecting) ...[
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: _buildPageCounterControl(
                context,
                label: pageLabel,
                sequentialOnly: widget.sequentialOnly,
                onTap: _onJump,
              ),
            ),
          ),
          _buildPagerBarAction(
            label: '选择',
            onTap: visibleData.isEmpty
                ? null
                : () {
                    _updateSelected([]);
                    setState(() {});
                  },
            color: visibleData.isEmpty ? disabledColor : null,
          ),
          _buildPagerBarAction(
            label: '上一页',
            onTap: canGoPrev
                ? () {
                    if (_loading || _currentPage <= 1) {
                      return;
                    }
                    _currentPage = _currentPage - 1;
                    _load();
                  }
                : null,
            color: canGoPrev ? null : disabledColor,
          ),
          _buildPagerBarAction(
            key: widget.sequentialOnly ? comicPagerLoadMoreKey : null,
            label: '下一页',
            onTap: canGoNext
                ? () {
                    if (_loading || _currentPage >= _maxPage) {
                      return;
                    }
                    _currentPage = _currentPage + 1;
                    _load(allowPrefetchReuse: true);
                  }
                : null,
            color: canGoNext ? null : disabledColor,
          ),
        ] else
          ..._buildSelectionBarActions(context, visibleData: visibleData),
      ],
    );
  }
}
