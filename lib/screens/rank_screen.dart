import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show RenderAbstractViewport, RenderProxyBox, RevealedOffset;

import '../basic/entities.dart';
import '../basic/methods.dart';
import '../configs/appearance.dart' show AppAppearanceTheme, appearance;
import '../configs/host.dart';
import '../configs/themes.dart' show appShouldReduceMotion;
import '../lab/discover/discover_access.dart';
import '../lab/discover/discover_models.dart';
import '../lab/discover/discover_store.dart';
import '../lab/discover/creator_watch.dart';
import 'components/comic_pager.dart';
import 'components/feed_exclusion_controller.dart';
import 'components/feed_exclusion_widgets.dart';
import 'components/feed_prefetch_controller.dart' show FeedVisibilityScope;
import 'components/main_tab_header.dart';
import 'rank_category_filter.dart';
import 'rank_category_filter_sheet.dart';
import 'rank_position_store.dart';
import 'search_screen.dart';

const Key rankFilterActionKey = Key('RANK_FILTER_ACTION');
const Key rankActiveFilterBarKey = Key('RANK_ACTIVE_FILTER_BAR');
const Key rankActiveFilterResetKey = Key('RANK_ACTIVE_FILTER_RESET');
const Key rankPositionActionKey = Key('RANK_POSITION_ACTION');
const Key rankSavedPositionBarKey = Key('RANK_SAVED_POSITION_BAR');
const Key rankRestorePositionButtonKey = Key('RANK_RESTORE_POSITION_BUTTON');
const Key rankUpdatePositionButtonKey = Key('RANK_UPDATE_POSITION_BUTTON');
const Key rankClearPositionButtonKey = Key('RANK_CLEAR_POSITION_BUTTON');
const Key rankBackToTopButtonKey = Key('RANK_BACK_TO_TOP_BUTTON');

enum _RankPositionAction { restore, update, clear }

typedef _RankSlot = ({String origin, String period});

class RankScreen extends StatefulWidget {
  final bool inMainTab;
  final RankPositionStore? positionStore;
  final RankCategoryFilterStore? filterStore;
  final ValueListenable<int>? reselectListenable;

  const RankScreen({
    this.inMainTab = false,
    this.positionStore,
    this.filterStore,
    this.reselectListenable,
    super.key,
  });

  @override
  State<RankScreen> createState() => _RankScreenState();
}

class _RankScreenState extends State<RankScreen>
    with AutomaticKeepAliveClientMixin, SingleTickerProviderStateMixin {
  @override
  bool get wantKeepAlive => true;

  static const List<({String type, String label})> _ranks = [
    (type: 'day', label: '日榜'),
    (type: 'week', label: '周榜'),
    (type: 'month', label: '月榜'),
    (type: 'year', label: '年榜'),
  ];

  late final List<ComicPagerController> _pagers =
      List<ComicPagerController>.generate(
        _ranks.length,
        (_) => ComicPagerController(),
        growable: false,
      );
  final _saved = <_RankSlot, RankBrowsePosition?>{};
  final _pendingLoads = <_RankSlot>{};
  final _pendingWrites = <_RankSlot>{};
  final _filterByOrigin = <String, RankCategoryFilter>{};
  final _pendingFilterLoads = <String>{};
  final _partialFailuresByPeriod = <String, ({int failed, int requested})>{};
  late final FeedExclusionController _exclusionController =
      FeedExclusionController(source: DiscoverSource.rank);
  late final _store = widget.positionStore ?? const RankPositionStore();
  late final _filterStore =
      widget.filterStore ?? const RankCategoryFilterStore();
  late final _tabController = TabController(length: _ranks.length, vsync: this);
  late String _origin;
  int _index = 0;
  int _contentGeneration = 0;
  int _laidOutContentGeneration = 0;
  int _slotGeneration = 0;
  Object? _activeMove;
  bool _positionSheetOpen = false;
  bool _filterSheetOpen = false;

  _RankSlot get _slot => (origin: _origin, period: _ranks[_index].type);
  ComicPagerController get _currentPager => _pagers[_index];
  RankCategoryFilter get _filter =>
      _filterByOrigin[_origin] ?? const RankCategoryFilter.none();
  bool get _hasCurrentPager => _laidOutContentGeneration == _contentGeneration;

  void _openSearch() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const SearchScreen(keyword: '')),
    );
  }

  PreferredSizeWidget _buildAppBar(BuildContext context) {
    final saved = _saved[_slot];
    final filter = _filter;
    final busy = _pendingWrites.contains(_slot) || _activeMove != null;
    return buildMainTabAppBar(
      context: context,
      title: const Text('排行'),
      automaticallyImplyLeading: !widget.inMainTab,
      showBottomBorder: false,
      onDiscovery: () => openRecommendDiscoveryScreen(context),
      onSearch: _openSearch,
      extraPrimaryActions: [
        IconButton(
          key: rankFilterActionKey,
          tooltip: filter.isActive
              ? '分类筛选（已选 ${filter.categoryIds.length} 项）'
              : '筛选分类',
          color: filter.isActive ? Theme.of(context).colorScheme.primary : null,
          icon: Icon(
            filter.isActive
                ? Icons.filter_alt_rounded
                : Icons.filter_list_rounded,
          ),
          onPressed: () => unawaited(_onFilterActionPressed()),
        ),
        IconButton(
          key: rankPositionActionKey,
          tooltip: saved == null ? '记住当前位置' : '已存第 ${saved.page} 页位置，点击管理',
          color: saved == null ? null : Theme.of(context).colorScheme.primary,
          icon: Icon(
            saved == null
                ? Icons.bookmark_add_outlined
                : Icons.bookmark_rounded,
          ),
          onPressed: busy ? null : () => unawaited(_onPositionActionPressed()),
        ),
      ],
    );
  }

  @override
  void initState() {
    super.initState();
    _origin = host;
    _tabController.addListener(_onTabControllerChanged);
    hostEvent.addListener(_onHostChanged);
    widget.reselectListenable?.addListener(_onTabReselected);
    unawaited(_loadPosition(_slot));
    unawaited(_loadFilter(_origin));
  }

  @override
  void didUpdateWidget(covariant RankScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.reselectListenable != widget.reselectListenable) {
      oldWidget.reselectListenable?.removeListener(_onTabReselected);
      widget.reselectListenable?.addListener(_onTabReselected);
    }
  }

  @override
  void dispose() {
    widget.reselectListenable?.removeListener(_onTabReselected);
    hostEvent.removeListener(_onHostChanged);
    _tabController.removeListener(_onTabControllerChanged);
    _tabController.dispose();
    _exclusionController.dispose();
    for (final pager in _pagers) {
      pager.dispose();
    }
    super.dispose();
  }

  void _onTabReselected() {
    if (!mounted || !_hasCurrentPager) {
      return;
    }
    unawaited(
      _currentPager.restorePosition(
        const ComicPagerRestoreTarget(page: 1),
        reduceMotion: appShouldReduceMotion(context),
      ),
    );
  }

  void _onTabControllerChanged() {
    if (!mounted) return;
    final nextIndex = _tabController.index;
    if (nextIndex != _index) {
      _changeSlot(origin: _origin, index: nextIndex);
    }
  }

  void _onHostChanged() {
    if (!mounted || _origin == host) return;
    _changeSlot(origin: host, index: _index);
  }

  void _changeSlot({required String origin, required int index}) {
    if (_origin == origin && _index == index) return;
    final originChanged = _origin != origin;
    if (originChanged) {
      _exclusionController.clearAllScopes(resetShowAll: true);
    } else {
      _exclusionController.resetShowAllExcluded();
    }
    _slotGeneration++;
    final contentGeneration = originChanged
        ? ++_contentGeneration
        : _contentGeneration;
    setState(() {
      _origin = origin;
      _index = index;
      _activeMove = null;
      if (originChanged) {
        _partialFailuresByPeriod.clear();
      }
    });
    if (originChanged) {
      // Previous host panes may still be attached until this frame ends.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _contentGeneration == contentGeneration) {
          _laidOutContentGeneration = contentGeneration;
        }
      });
    }
    unawaited(_loadPosition(_slot));
    if (originChanged) {
      unawaited(_loadFilter(origin));
    }
  }

  Future<void> _loadFilter(String origin) async {
    if (_filterByOrigin.containsKey(origin) ||
        !_pendingFilterLoads.add(origin)) {
      return;
    }
    try {
      final loaded = await _filterStore.load(origin: origin);
      if (mounted && !_filterByOrigin.containsKey(origin)) {
        final shouldBump = origin == _origin && loaded.isActive;
        if (shouldBump) {
          _slotGeneration++;
          _exclusionController.clearAllScopes(resetShowAll: true);
        }
        final contentGeneration = shouldBump
            ? ++_contentGeneration
            : _contentGeneration;
        setState(() {
          _filterByOrigin[origin] = loaded;
          if (shouldBump) {
            _activeMove = null;
            _partialFailuresByPeriod.clear();
          }
        });
        if (shouldBump) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _contentGeneration == contentGeneration) {
              _laidOutContentGeneration = contentGeneration;
            }
          });
        }
      }
    } catch (_) {
      // A local storage failure does not prevent reading an ordinary rank list.
    } finally {
      _pendingFilterLoads.remove(origin);
    }
  }

  Future<void> _onFilterActionPressed() async {
    if (_filterSheetOpen) return;
    final origin = _origin;
    final initial = _filter;
    final reduceMotion = _shouldReduceMotion(context);
    _filterSheetOpen = true;
    RankCategoryFilter? chosen;
    try {
      chosen = await showRankCategoryFilterSheet(
        context: context,
        initial: initial,
        reduceMotion: reduceMotion,
      );
    } finally {
      _filterSheetOpen = false;
    }
    if (!mounted || origin != _origin || chosen == null) return;
    await _applyFilter(origin: origin, next: chosen);
  }

  Future<void> _applyFilter({
    required String origin,
    required RankCategoryFilter next,
  }) async {
    final current = _filterByOrigin[origin] ?? const RankCategoryFilter.none();
    final changed = origin == _origin && current != next;
    if (changed) {
      _slotGeneration++;
      _exclusionController.clearAllScopes(resetShowAll: true);
    }
    final contentGeneration = changed
        ? ++_contentGeneration
        : _contentGeneration;
    setState(() {
      _filterByOrigin[origin] = next;
      if (changed) {
        _activeMove = null;
        _partialFailuresByPeriod.clear();
      }
    });
    if (changed) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _contentGeneration == contentGeneration) {
          _laidOutContentGeneration = contentGeneration;
        }
      });
    }
    try {
      await _filterStore.save(origin: origin, filter: next);
    } catch (_) {
      // Keep the in-memory filter active even if persistence fails.
    }
  }

  Future<void> _loadPosition(_RankSlot slot) async {
    if (_saved.containsKey(slot) || !_pendingLoads.add(slot)) return;
    try {
      final loaded = await _store.load(
        period: slot.period,
        category: slot.origin,
      );
      if (mounted && !_saved.containsKey(slot)) {
        // An explicit save or clear that finished after this read wins.
        setState(() => _saved[slot] = loaded);
      }
    } catch (_) {
      // A local storage failure does not prevent reading an ordinary rank list.
    } finally {
      _pendingLoads.remove(slot);
    }
  }

  bool _shouldReduceMotion(BuildContext context) {
    final themeMotion = Theme.of(context).extension<AppAppearanceTheme>();
    return MediaQuery.disableAnimationsOf(context) ||
        MediaQuery.accessibleNavigationOf(context) ||
        (themeMotion?.reduceAnimations ?? appearance.reduceAnimations);
  }

  void _feedback(String message) {
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(message), duration: const Duration(seconds: 2)),
      );
  }

  Future<void> _onPositionActionPressed() async {
    if (_positionSheetOpen ||
        _activeMove != null ||
        _pendingWrites.contains(_slot)) {
      return;
    }
    final slot = _slot;
    final saved = _saved[slot];
    if (saved == null) {
      await _saveCurrentPosition();
      return;
    }
    final slotGeneration = _slotGeneration;
    final reduceMotion = _shouldReduceMotion(context);
    _positionSheetOpen = true;
    _RankPositionAction? action;
    try {
      action = await showModalBottomSheet<_RankPositionAction>(
        context: context,
        showDragHandle: true,
        sheetAnimationStyle: reduceMotion ? AnimationStyle.noAnimation : null,
        builder: (sheetContext) =>
            _buildPositionActionSheet(sheetContext, saved: saved),
      );
    } finally {
      _positionSheetOpen = false;
    }
    if (!mounted ||
        slot != _slot ||
        slotGeneration != _slotGeneration ||
        action == null) {
      return;
    }
    switch (action) {
      case _RankPositionAction.restore:
        final currentSaved = _saved[slot];
        if (currentSaved == null) return;
        await _moveTo(
          ComicPagerRestoreTarget(
            page: currentSaved.page,
            comicId: currentSaved.comicId,
            indexInPage: currentSaved.indexInPage,
          ),
          bookmark: true,
        );
      case _RankPositionAction.update:
        await _saveCurrentPosition();
      case _RankPositionAction.clear:
        await _writePosition(slot, null);
    }
  }

  Future<void> _saveCurrentPosition() async {
    if (!_hasCurrentPager || _activeMove != null) return;
    final slot = _slot;
    final snapshot = _currentPager.captureCurrentPosition();
    if (snapshot == null) {
      _feedback('当前暂无可记住的浏览位置');
      return;
    }
    await _writePosition(
      slot,
      RankBrowsePosition(
        period: slot.period,
        category: slot.origin,
        page: snapshot.page,
        comicId: snapshot.comicId,
        comicTitle: snapshot.comicTitle,
        indexInPage: snapshot.indexInPage,
        savedAtMillis: DateTime.now().millisecondsSinceEpoch,
      ),
    );
  }

  Future<void> _writePosition(
    _RankSlot slot,
    RankBrowsePosition? position,
  ) async {
    if (_activeMove != null || !_pendingWrites.add(slot)) return;
    final label = _ranks[_index].label;
    setState(() {});
    bool written = false;
    try {
      if (position == null) {
        await _store.clear(period: slot.period, category: slot.origin);
      } else {
        await _store.save(position);
      }
      written = true;
    } catch (_) {
      // Keep the previous bookmark on a storage failure.
    } finally {
      _pendingWrites.remove(slot);
      if (mounted) {
        setState(() {
          if (written) _saved[slot] = position;
        });
      }
    }
    if (!mounted || slot != _slot) return;
    if (!written) {
      _feedback(position == null ? '清除位置失败，请稍后重试' : '保存位置失败，请稍后重试');
    } else {
      _feedback(
        position == null ? '已清除$label保存的位置' : '已记住$label第 ${position.page} 页位置',
      );
    }
  }

  Future<void> _moveTo(
    ComicPagerRestoreTarget target, {
    bool bookmark = false,
  }) async {
    if (!_hasCurrentPager || _activeMove != null) return;
    final request = Object();
    final pager = _currentPager;
    final slotGeneration = _slotGeneration;
    setState(() => _activeMove = request);
    bool moved = false;
    try {
      moved = await pager.restorePosition(
        target,
        reduceMotion: _shouldReduceMotion(context),
      );
    } catch (_) {
      // An interrupted viewport must not leave these controls busy.
    } finally {
      if (mounted && identical(_activeMove, request)) {
        setState(() => _activeMove = null);
      }
    }
    if (!mounted || slotGeneration != _slotGeneration) return;
    if (!moved) {
      _feedback(bookmark ? '恢复位置失败，请稍后重试' : '回到顶部失败，请稍后重试');
    }
  }

  Widget _buildPositionActionSheet(
    BuildContext sheetContext, {
    required RankBrowsePosition saved,
  }) {
    final theme = Theme.of(sheetContext);
    final trimmedTitle = saved.comicTitle.trim();
    final summary = trimmedTitle.isEmpty
        ? '已存第 ${saved.page} 页'
        : '已存第 ${saved.page} 页 · $trimmedTitle';
    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text(
              summary,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          const Divider(height: 1),
          ListTile(
            key: rankRestorePositionButtonKey,
            leading: const Icon(Icons.restore_rounded),
            title: const Text('恢复到已存位置'),
            onTap: () =>
                Navigator.of(sheetContext).pop(_RankPositionAction.restore),
          ),
          ListTile(
            key: rankUpdatePositionButtonKey,
            leading: const Icon(Icons.bookmark_add_outlined),
            title: const Text('更新为当前位置'),
            onTap: () =>
                Navigator.of(sheetContext).pop(_RankPositionAction.update),
          ),
          ListTile(
            key: rankClearPositionButtonKey,
            leading: const Icon(Icons.bookmark_remove_outlined),
            title: const Text('清除已存位置'),
            onTap: () =>
                Navigator.of(sheetContext).pop(_RankPositionAction.clear),
          ),
        ],
      ),
    );
  }

  Future<FetchComicResult> _fetchRankPage({
    required _RankSlot slot,
    required RankCategoryFilter filter,
    required String label,
    required int contentGeneration,
    required int page,
  }) async {
    final shouldCapture = !filter.isActive && discoverEnabled.value;
    final captureEpoch = shouldCapture ? discoverCaptureEpoch : -1;
    final activeOrigin = shouldCapture ? currentDiscoverOrigin() : '';
    final filtered = await fetchFilteredRankPage(
      filter: filter,
      page: page,
      fetchStream: (p, category) =>
          methods.rankComic(slot.period, p, category: category),
    );
    final result = filtered.page;
    final sameContent =
        mounted &&
        contentGeneration == _contentGeneration &&
        slot.origin == _origin;
    if (sameContent) {
      final nextPartial = (
        failed: filtered.failedStreams,
        requested: filtered.requestedStreams,
      );
      if (_partialFailuresByPeriod[slot.period] != nextPartial) {
        setState(() {
          _partialFailuresByPeriod[slot.period] = nextPartial;
        });
      }
    }
    if (shouldCapture &&
        discoverEnabled.value &&
        discoverCaptureEpoch == captureEpoch &&
        sameContent &&
        activeOrigin == normalizeDiscoverOrigin(slot.origin) &&
        activeOrigin == currentDiscoverOrigin()) {
      discoverStore.recordLoadedPage(
        origin: activeOrigin,
        source: DiscoverSource.rank,
        channelKey: slot.period,
        channelLabel: label,
        page: page,
        result: result,
      );
    }
    if (sameContent) {
      unawaited(
        observeLoadedCreatorPage(result.comics).catchError((Object _) {}),
      );
    }
    await _exclusionController.preparePage(
      origin: slot.origin,
      scopeKey: slot.period,
      comics: result.comics,
      channelKey: slot.period,
      channelLabel: label,
      page: page,
      isStillCurrent: () =>
          mounted &&
          contentGeneration == _contentGeneration &&
          slot.origin == _origin,
    );
    return result;
  }

  Widget _buildActiveFilterBar(
    BuildContext context,
    RankCategoryFilter filter,
  ) {
    final theme = Theme.of(context);
    final partial = _partialFailuresByPeriod[_slot.period];
    final failedCount = partial?.failed ?? 0;
    final requestCount = partial?.requested ?? 0;
    final hasPartial = failedCount > 0 && failedCount < requestCount;
    return Material(
      key: rankActiveFilterBarKey,
      color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.6),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 4,
          children: [
            Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  filter.summaryText,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                if (hasPartial)
                  Text(
                    '部分分类加载失败（$failedCount/$requestCount），当前仅展示已加载结果',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.error,
                    ),
                  ),
              ],
            ),
            TextButton(
              key: rankActiveFilterResetKey,
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                minimumSize: const Size(0, 32),
              ),
              onPressed: () => unawaited(
                _applyFilter(
                  origin: _origin,
                  next: const RankCategoryFilter.none(),
                ),
              ),
              child: const Text('重置'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final filter = _filter;
    final origin = _origin;
    final contentGeneration = _contentGeneration;
    final parentActive = FeedVisibilityScope.isActiveOf(context);
    final theme = Theme.of(context);
    return Scaffold(
      appBar: _buildAppBar(context),
      floatingActionButton: ComicPagerBackToTopButton(
        controller: _currentPager,
        buttonKey: rankBackToTopButtonKey,
        tooltip: '回到榜单顶部',
        enabled: _activeMove == null,
        onPressed: () => _moveTo(const ComicPagerRestoreTarget(page: 1)),
      ),
      body: ListenableBuilder(
        listenable: _exclusionController,
        builder: (context, _) {
          final activePeriod = _ranks[_index].type;
          final activeHiddenCount = _exclusionController.hiddenCountFor(
            activePeriod,
          );
          final showAllExcluded = _exclusionController.showAllExcluded;
          return Column(
            children: [
              TabBar(
                controller: _tabController,
                labelColor:
                    theme.textTheme.bodyLarge?.color ??
                    theme.colorScheme.onSurface,
                unselectedLabelColor:
                    theme.textTheme.bodyMedium?.color ??
                    theme.colorScheme.onSurface.withValues(alpha: 0.6),
                tabs: [for (final rank in _ranks) Tab(text: rank.label)],
                onTap: (index) => _changeSlot(origin: _origin, index: index),
              ),
              if (filter.isActive) _buildActiveFilterBar(context, filter),
              FeedExclusionStatusStrip(
                hiddenCount: activeHiddenCount,
                showAllExcluded: showAllExcluded,
                onToggleShowAll: _exclusionController.toggleShowAllExcluded,
                onOpenPreferences: () => openReadingPreferencesScreen(context),
              ),
              Expanded(
                child: TabBarView(
                  controller: _tabController,
                  children: [
                    for (var i = 0; i < _ranks.length; i++)
                      Builder(
                        builder: (context) {
                          final period = _ranks[i].type;
                          final label = _ranks[i].label;
                          final itemFilter = _exclusionController.itemFilterFor(
                            period,
                          );
                          return _RankPeriodPane(
                            key: ValueKey((origin, period, filter.cacheKey)),
                            isActive: parentActive && _index == i,
                            controller: _pagers[i],
                            onPage: (page) => _fetchRankPage(
                              slot: (origin: origin, period: period),
                              filter: filter,
                              label: label,
                              contentGeneration: contentGeneration,
                              page: page,
                            ),
                            itemFilter: itemFilter,
                            filterEmptyBuilder: itemFilter != null
                                ? (context, filterContext) =>
                                      FeedExclusionEmptyView(
                                        filterContext: filterContext,
                                        onShowAll: () => _exclusionController
                                            .setShowAllExcluded(true),
                                        onOpenPreferences: () =>
                                            openReadingPreferencesScreen(
                                              context,
                                            ),
                                      )
                                : null,
                            onLoadedItemsChanged: (items) =>
                                _exclusionController.syncLoadedItems(
                                  period,
                                  items,
                                  origin: origin,
                                  channelKey: period,
                                  channelLabel: label,
                                ),
                            onManualRefresh:
                                _exclusionController.resetShowAllExcluded,
                            emptyTitle: '暂无排行数据',
                            refreshOnHostChange: false,
                          );
                        },
                      ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _RankPeriodPane extends StatefulWidget {
  final bool isActive;
  final ComicPagerController controller;
  final Future<FetchComicResult> Function(int page) onPage;
  final bool Function(ComicSimple item)? itemFilter;
  final Widget Function(
    BuildContext context,
    ComicPagerFilterEmptyContext filterContext,
  )?
  filterEmptyBuilder;
  final ValueChanged<List<ComicSimple>>? onLoadedItemsChanged;
  final VoidCallback? onManualRefresh;
  final String emptyTitle;
  final bool refreshOnHostChange;

  const _RankPeriodPane({
    required this.isActive,
    required this.controller,
    required this.onPage,
    this.itemFilter,
    this.filterEmptyBuilder,
    this.onLoadedItemsChanged,
    this.onManualRefresh,
    this.emptyTitle = '暂无排行数据',
    this.refreshOnHostChange = false,
    super.key,
  });

  @override
  State<_RankPeriodPane> createState() => _RankPeriodPaneState();
}

class _RankPeriodPaneState extends State<_RankPeriodPane>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final outerPosition = Scrollable.maybeOf(context)?.position;
    return _TabEnsureVisibleBoundary(
      outerPosition: outerPosition,
      child: FeedVisibilityScope(
        isActive: widget.isActive,
        child: ComicPager(
          controller: widget.controller,
          showViewedMark: true,
          enableDiscoveryQuickActions: true,
          onPage: widget.onPage,
          itemFilter: widget.itemFilter,
          filterEmptyBuilder: widget.filterEmptyBuilder,
          onLoadedItemsChanged: widget.onLoadedItemsChanged,
          onManualRefresh: widget.onManualRefresh,
          emptyTitle: widget.emptyTitle,
          refreshOnHostChange: widget.refreshOnHostChange,
        ),
      ),
    );
  }
}

/// Prevents inner [Scrollable.ensureVisible] calls (for example scrolling to a
/// control near the right edge of a ranking pane) from horizontally shifting
/// the outer [TabBarView] onto an adjacent period tab.
class _TabEnsureVisibleBoundary extends SingleChildRenderObjectWidget {
  final ScrollPosition? outerPosition;

  const _TabEnsureVisibleBoundary({
    required this.outerPosition,
    required super.child,
  });

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderTabEnsureVisibleBoundary(outerPosition: outerPosition);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderTabEnsureVisibleBoundary renderObject,
  ) {
    renderObject.outerPosition = outerPosition;
  }
}

class _RenderTabEnsureVisibleBoundary extends RenderProxyBox
    implements RenderAbstractViewport {
  ScrollPosition? outerPosition;

  _RenderTabEnsureVisibleBoundary({required this.outerPosition});

  @override
  RevealedOffset getOffsetToReveal(
    RenderObject target,
    double alignment, {
    Rect? rect,
    Axis? axis,
  }) {
    final currentOffset = (outerPosition?.hasPixels ?? false)
        ? outerPosition!.pixels
        : 0.0;
    return RevealedOffset(
      offset: currentOffset,
      rect: rect ?? target.paintBounds,
    );
  }
}
