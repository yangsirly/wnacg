import 'dart:async';

import 'package:flutter/material.dart';
import 'package:wnacg/backend/history.dart' show HistoryEntrySnapshot;
import 'package:wnacg/basic/commons.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/feed_network.dart' show FeedNetworkPolicy;
import 'package:wnacg/configs/themes.dart' show appShouldReduceMotion;
import 'package:wnacg/screens/comic_info_screen.dart';
import 'package:wnacg/screens/components/batch_download_helper.dart'
    show BatchDownloadStatusLookup, confirmAndEnqueueBatchDownload;
import 'package:wnacg/screens/components/quick_resume.dart'
    show
        QuickResumeHistoryEntry,
        buildQuickResumeReaderScreen,
        resolveComicResume;
import 'package:wnacg/screens/components/skeleton_loader.dart'
    show ShelfListSkeleton, SkeletonContentSwitcher;
import 'package:wnacg/screens/components/unified_comic_cover.dart'
    show UnifiedComicCover, UnifiedCoverHydrator;
import 'package:wnacg/screens/download_info_screen.dart';

import '../share/reading_list_codec.dart';
import '../share/reading_lists_screen.dart';
import 'later_controller.dart' show labShelfLaterController;
import 'shelf_models.dart';
import 'shelf_note_sheet.dart';
import 'shelf_repository.dart';
import 'shelf_store.dart';

const Key shelfSearchButtonKey = Key('LAB_SHELF_SEARCH_BUTTON');
const Key shelfSearchFieldKey = Key('LAB_SHELF_SEARCH_FIELD');
const Key shelfRefreshButtonKey = Key('LAB_SHELF_REFRESH_BUTTON');
const Key shelfClearHistoryButtonKey = Key('LAB_SHELF_CLEAR_HISTORY_BUTTON');
const Key shelfClearRange24HoursKey = Key('LAB_SHELF_CLEAR_RANGE_24H');
const Key shelfClearRange7DaysKey = Key('LAB_SHELF_CLEAR_RANGE_7D');
const Key shelfClearRangeOlder30DaysKey = Key(
  'LAB_SHELF_CLEAR_RANGE_OLDER_30D',
);
const Key shelfClearRangeAllKey = Key('LAB_SHELF_CLEAR_RANGE_ALL');
const Key shelfLoadMoreHistoryButtonKey = Key(
  'LAB_SHELF_LOAD_MORE_HISTORY_BUTTON',
);
const Key shelfRetryHistoryButtonKey = Key('LAB_SHELF_RETRY_HISTORY_BUTTON');
const Key shelfRecommendEntryKey = Key('LAB_SHELF_RECOMMEND_ENTRY');
const Key shelfMoreMenuButtonKey = Key('LAB_SHELF_MORE_MENU_BUTTON');
const Key shelfClearAllMarkersMenuKey = Key('LAB_SHELF_CLEAR_ALL_MARKERS');
const Key shelfEmptyStateKey = Key('LAB_SHELF_EMPTY_STATE');
const Key shelfResetFiltersButtonKey = Key('LAB_SHELF_RESET_FILTERS');
const Key shelfStorageIssueBannerKey = Key('LAB_SHELF_STORAGE_ISSUE_BANNER');
const Key shelfCopyShareMenuKey = Key('LAB_SHELF_COPY_SHARE_MENU');
const Key shelfReadingListsMenuKey = Key('LAB_SHELF_READING_LISTS_MENU');
const Key shelfMultiSelectMenuKey = Key('LAB_SHELF_MULTI_SELECT_MENU');
const Key shelfSelectionCloseButtonKey = Key('LAB_SHELF_SELECTION_CLOSE');
const Key shelfSelectionSelectAllButtonKey = Key(
  'LAB_SHELF_SELECTION_SELECT_ALL',
);
const Key shelfSelectionInvertButtonKey = Key('LAB_SHELF_SELECTION_INVERT');
const Key shelfSelectionBottomBarKey = Key('LAB_SHELF_SELECTION_BOTTOM_BAR');
const Key shelfBatchReadLaterButtonKey = Key('LAB_SHELF_BATCH_READ_LATER');
const Key shelfBatchEditTagsButtonKey = Key('LAB_SHELF_BATCH_EDIT_TAGS');
const Key shelfBatchDownloadButtonKey = Key('LAB_SHELF_BATCH_DOWNLOAD');
const Key shelfBatchRemoveMarkersButtonKey = Key(
  'LAB_SHELF_BATCH_REMOVE_MARKERS',
);
const Key shelfBatchDeleteHistoryButtonKey = Key(
  'LAB_SHELF_BATCH_DELETE_HISTORY',
);
const Key shelfManageTagsButtonKey = Key('LAB_SHELF_MANAGE_TAGS_BUTTON');
const Key shelfManageTagsSheetKey = Key('LAB_SHELF_MANAGE_TAGS_SHEET');
const Key shelfManageTagConfirmDeleteKey = Key(
  'LAB_SHELF_MANAGE_TAG_CONFIRM_DELETE',
);

Key shelfManageTagRenameKey(String tag) =>
    Key('LAB_SHELF_MANAGE_TAG_RENAME_$tag');

Key shelfManageTagMergeKey(String tag) =>
    Key('LAB_SHELF_MANAGE_TAG_MERGE_$tag');

Key shelfManageTagDeleteKey(String tag) =>
    Key('LAB_SHELF_MANAGE_TAG_DELETE_$tag');

enum _ShelfViewMode { all, laterOnly, historyOnly, collectionOnly }

enum _HistoryClearRange { last24Hours, last7Days, olderThan30Days, all }

const List<ShelfFilter> _historyModeFilters = <ShelfFilter>[
  ShelfFilter.all,
  ShelfFilter.reading,
  ShelfFilter.finished,
  ShelfFilter.unknown,
  ShelfFilter.readLater,
  ShelfFilter.downloaded,
];

const List<ShelfFilter> _collectionModeFilters = <ShelfFilter>[
  ShelfFilter.all,
  ShelfFilter.readLater,
  ShelfFilter.reading,
  ShelfFilter.finished,
  ShelfFilter.downloadedUnread,
  ShelfFilter.downloaded,
  ShelfFilter.unknown,
];

enum _ShelfAppBarAction {
  multiSelect,
  refresh,
  clearHistory,
  copyShare,
  openReadingLists,
  clearAllMarkers,
  aboutRules,
}

enum _ShelfCardAction {
  toggleReadLater,
  editTags,
  editNote,
  inspectBasis,
  openOfflineDetail,
  openOnlineDetail,
  deleteHistory,
  deleteMarker,
}

/// Smart local shelf / reading history / tag organization screen.
///
/// Loads local reading history and local downloads on demand, combines them
/// with minimal KV-stored markers (`readLater` and custom tags), classifies
/// reading status strictly by objective local signals without guessing, makes
/// zero automatic network requests, and never touches official website
/// favorites.
class ShelfScreen extends StatefulWidget {
  final bool laterOnly;
  final bool historyOnly;
  final bool collectionOnly;

  /// 可选的 AppBar 额外操作入口；默认不显示，仅在完整模式且未搜索时由宿主提供。
  final WidgetBuilder? extraAppBarActionBuilder;
  final ShelfRepository? _repositoryForTest;
  final void Function(BuildContext context, ShelfItem item, {bool forceOnline})?
  _onOpenItemForTest;
  final Future<void> Function(int comicId)? _onDeleteHistoryByIdForTest;
  final Future<void> Function(Iterable<int> comicIds)?
  _onDeleteHistoryByIdsForTest;
  final Future<void> Function()? _onClearAllHistoryForTest;
  final Future<void> Function({int? newerThanMs, int? olderThanMs})?
  _onClearHistoryInRangeForTest;
  final Future<bool> Function(HistoryEntrySnapshot snapshot)?
  _onRestoreHistorySnapshotForTest;
  final Future<void> Function(List<ComicSimple> comics)?
  _onPushToDownloadsForTest;
  final BatchDownloadStatusLookup? _batchDownloadStatusLookupForTest;
  final FeedNetworkPolicy? _networkPolicyForTest;
  final DateTime Function()? _nowForTest;
  final UnifiedCoverHydrator? _coverHydratorForTest;

  const ShelfScreen({
    super.key,
    this.laterOnly = false,
    this.historyOnly = false,
    this.collectionOnly = false,
    this.extraAppBarActionBuilder,
    @visibleForTesting ShelfRepository? repositoryForTest,
    @visibleForTesting
    void Function(BuildContext context, ShelfItem item, {bool forceOnline})?
    onOpenItemForTest,
    @visibleForTesting
    Future<void> Function(int comicId)? onDeleteHistoryByIdForTest,
    @visibleForTesting
    Future<void> Function(Iterable<int> comicIds)? onDeleteHistoryByIdsForTest,
    @visibleForTesting Future<void> Function()? onClearAllHistoryForTest,
    @visibleForTesting
    Future<void> Function({int? newerThanMs, int? olderThanMs})?
    onClearHistoryInRangeForTest,
    @visibleForTesting
    Future<bool> Function(HistoryEntrySnapshot snapshot)?
    onRestoreHistorySnapshotForTest,
    @visibleForTesting
    Future<void> Function(List<ComicSimple> comics)? onPushToDownloadsForTest,
    @visibleForTesting
    BatchDownloadStatusLookup? batchDownloadStatusLookupForTest,
    @visibleForTesting FeedNetworkPolicy? networkPolicyForTest,
    @visibleForTesting DateTime Function()? nowForTest,
    @visibleForTesting UnifiedCoverHydrator? coverHydratorForTest,
  }) : assert(
         (laterOnly ? 1 : 0) +
                 (historyOnly ? 1 : 0) +
                 (collectionOnly ? 1 : 0) <=
             1,
         'At most one of laterOnly, historyOnly, or collectionOnly may be true.',
       ),
       _repositoryForTest = repositoryForTest,
       _onOpenItemForTest = onOpenItemForTest,
       _onDeleteHistoryByIdForTest = onDeleteHistoryByIdForTest,
       _onDeleteHistoryByIdsForTest = onDeleteHistoryByIdsForTest,
       _onClearAllHistoryForTest = onClearAllHistoryForTest,
       _onClearHistoryInRangeForTest = onClearHistoryInRangeForTest,
       _onRestoreHistorySnapshotForTest = onRestoreHistorySnapshotForTest,
       _onPushToDownloadsForTest = onPushToDownloadsForTest,
       _batchDownloadStatusLookupForTest = batchDownloadStatusLookupForTest,
       _networkPolicyForTest = networkPolicyForTest,
       _nowForTest = nowForTest,
       _coverHydratorForTest = coverHydratorForTest;

  @override
  State<ShelfScreen> createState() => _ShelfScreenState();
}

class _ShelfScreenState extends State<ShelfScreen> with RouteAware {
  late ShelfRepository _repository;
  ModalRoute<void>? _subscribedRoute;

  final TextEditingController _searchController = TextEditingController();

  int _loadSeq = 0;
  bool _loading = true;
  bool _loadingMore = false;
  bool _loadMoreFailed = false;
  int? _failedHistoryPageSize;
  Object? _loadError;
  ShelfSnapshot? _snapshot;

  ShelfFilter _selectedFilter = ShelfFilter.all;
  String? _selectedTag;
  static const Duration _historySearchDebounceDuration = Duration(
    milliseconds: 220,
  );

  bool _searchOpen = false;
  String _searchQuery = '';
  Timer? _historySearchDebounce;
  int _historySearchSeq = 0;
  String? _historySearchActiveQuery;
  List<ShelfItem>? _historySearchItems;
  int _historyLimit = defaultShelfHistoryLimit;

  // Memoized derived state so rebuilds (scroll/keyboard/theme) avoid
  // repeating full filter/sort/tag aggregation work.
  ShelfSnapshot? _cachedBaseSnapshot;
  _ShelfViewMode? _cachedBaseMode;
  List<ShelfItem>? _cachedHistorySearchItems;
  List<ShelfItem> _baseItems = const <ShelfItem>[];
  List<ShelfFilter> _availableFilters = const <ShelfFilter>[];
  Map<ShelfFilter, int> _filterCounts = const <ShelfFilter, int>{};
  List<({String tag, bool isCustom, int count})> _tags =
      const <({String tag, bool isCustom, int count})>[];
  int _clearableMarkerCount = 0;

  ShelfFilter? _cachedFilter;
  String? _cachedTag;
  String? _cachedQuery;
  List<ShelfItem> _visibleItems = const <ShelfItem>[];
  DateTime? _cachedHistoryLocalDay;
  List<ShelfHistoryListEntry> _historyEntries = const <ShelfHistoryListEntry>[];
  int? _resumingComicId;

  bool _selectionMode = false;
  final Set<int> _selectedIds = <int>{};
  bool _batchMutating = false;

  _ShelfViewMode get _mode {
    if (widget.laterOnly) return _ShelfViewMode.laterOnly;
    if (widget.historyOnly) return _ShelfViewMode.historyOnly;
    if (widget.collectionOnly) return _ShelfViewMode.collectionOnly;
    return _ShelfViewMode.all;
  }

  String get _screenTitle {
    switch (_mode) {
      case _ShelfViewMode.laterOnly:
        return '稍后再看';
      case _ShelfViewMode.historyOnly:
        return '阅读历史';
      case _ShelfViewMode.collectionOnly:
        return '标签整理';
      case _ShelfViewMode.all:
        return '本地数据';
    }
  }

  List<ShelfItem> _selectBaseItems(
    ShelfSnapshot snapshot,
    _ShelfViewMode mode,
  ) {
    switch (mode) {
      case _ShelfViewMode.laterOnly:
        return snapshot.items
            .where((item) => item.isReadLater)
            .toList(growable: false);
      case _ShelfViewMode.historyOnly:
        return snapshot.items
            .where((item) => item.hasViewRecord)
            .toList(growable: false);
      case _ShelfViewMode.collectionOnly:
        return snapshot.items
            .where((item) => item.hasLocalMarker || item.hasDownload)
            .toList(growable: false);
      case _ShelfViewMode.all:
        return snapshot.items;
    }
  }

  void _ensureDerivedView() {
    final snapshot = _snapshot;
    final mode = _mode;
    if (snapshot == null) {
      if (_cachedBaseSnapshot != null ||
          _cachedBaseMode != mode ||
          _cachedHistorySearchItems != null) {
        _cachedBaseSnapshot = null;
        _cachedBaseMode = mode;
        _cachedHistorySearchItems = null;
        _baseItems = const <ShelfItem>[];
        _availableFilters = const <ShelfFilter>[];
        _filterCounts = const <ShelfFilter, int>{};
        _tags = const <({String tag, bool isCustom, int count})>[];
        _clearableMarkerCount = 0;
        _visibleItems = const <ShelfItem>[];
        _historyEntries = const <ShelfHistoryListEntry>[];
        _cachedHistoryLocalDay = null;
        _cachedFilter = null;
        _cachedTag = null;
        _cachedQuery = null;
      }
      return;
    }

    final trimmedQuery = _searchQuery.trim();
    final List<ShelfItem>? activeHistorySearchItems =
        mode == _ShelfViewMode.historyOnly &&
            trimmedQuery.isNotEmpty &&
            _historySearchItems != null &&
            _historySearchActiveQuery == trimmedQuery
        ? _historySearchItems
        : null;

    final baseChanged =
        !identical(_cachedBaseSnapshot, snapshot) ||
        _cachedBaseMode != mode ||
        !identical(_cachedHistorySearchItems, activeHistorySearchItems);
    if (baseChanged) {
      _cachedBaseSnapshot = snapshot;
      _cachedBaseMode = mode;
      _cachedHistorySearchItems = activeHistorySearchItems;
      _baseItems = activeHistorySearchItems ?? _selectBaseItems(snapshot, mode);
      switch (mode) {
        case _ShelfViewMode.laterOnly:
          _availableFilters = const <ShelfFilter>[];
          _clearableMarkerCount = snapshot.markers.values
              .where((m) => m.readLater)
              .length;
        case _ShelfViewMode.historyOnly:
          _availableFilters = _historyModeFilters;
          _clearableMarkerCount = snapshot.markers.length;
        case _ShelfViewMode.collectionOnly:
          _availableFilters = _collectionModeFilters;
          _clearableMarkerCount = snapshot.markers.length;
        case _ShelfViewMode.all:
          _availableFilters = ShelfFilter.values;
          _clearableMarkerCount = snapshot.markers.length;
      }
      _filterCounts = <ShelfFilter, int>{
        for (final filter in _availableFilters)
          filter: _baseItems.where((item) => item.matchesFilter(filter)).length,
      };
      _tags = collectShelfTags(_baseItems);
      _cachedFilter = null;
    }

    final activeFilter = mode == _ShelfViewMode.laterOnly
        ? ShelfFilter.readLater
        : _selectedFilter;
    final now = (widget._nowForTest ?? DateTime.now)().toLocal();
    final localDay = DateTime(now.year, now.month, now.day);
    final historyDayChanged =
        mode == _ShelfViewMode.historyOnly &&
        _cachedHistoryLocalDay != localDay;
    if (_cachedFilter != activeFilter ||
        _cachedTag != _selectedTag ||
        _cachedQuery != _searchQuery ||
        historyDayChanged) {
      _cachedFilter = activeFilter;
      _cachedTag = _selectedTag;
      _cachedQuery = _searchQuery;
      if (mode == _ShelfViewMode.historyOnly) {
        final filtered = _baseItems
            .where((item) {
              if (!item.matchesFilter(activeFilter)) return false;
              if (_selectedTag != null &&
                  _selectedTag!.trim().isNotEmpty &&
                  !item.hasTagIgnoreCase(_selectedTag!)) {
                return false;
              }
              if (!item.matchesQuery(_searchQuery)) return false;
              return true;
            })
            .toList(growable: false);
        filtered.sort((a, b) {
          final cmp = (b.viewedAtMs ?? 0).compareTo(a.viewedAtMs ?? 0);
          if (cmp != 0) return cmp;
          return b.comicId.compareTo(a.comicId);
        });
        _visibleItems = filtered;
        _cachedHistoryLocalDay = localDay;
        _historyEntries = groupHistoryItemsByDate(filtered, now: now);
      } else {
        _visibleItems = filterAndSortShelfItems(
          _baseItems,
          filter: activeFilter,
          selectedTag: _selectedTag,
          query: _searchQuery,
        );
        _cachedHistoryLocalDay = null;
        _historyEntries = const <ShelfHistoryListEntry>[];
      }
      if (_selectionMode && _selectedIds.isNotEmpty) {
        final visibleIdSet = _visibleItems.map((e) => e.comicId).toSet();
        _selectedIds.retainAll(visibleIdSet);
      }
    }
  }

  @override
  void initState() {
    super.initState();
    _selectedFilter = widget.laterOnly
        ? ShelfFilter.readLater
        : ShelfFilter.all;
    _repository = widget._repositoryForTest ?? SqliteShelfRepository();
    unawaited(_load());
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
  }

  @override
  void didUpdateWidget(covariant ShelfScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    final modeChanged =
        widget.laterOnly != oldWidget.laterOnly ||
        widget.historyOnly != oldWidget.historyOnly ||
        widget.collectionOnly != oldWidget.collectionOnly;
    if (modeChanged) {
      _selectedFilter = widget.laterOnly
          ? ShelfFilter.readLater
          : ShelfFilter.all;
      _selectedTag = null;
      _selectionMode = false;
      _selectedIds.clear();
      _clearHistorySearchState();
    }
    if (!identical(widget._repositoryForTest, oldWidget._repositoryForTest)) {
      _repository = widget._repositoryForTest ?? SqliteShelfRepository();
      unawaited(_load());
    }
  }

  @override
  void didPopNext() {
    unawaited(_load(silent: true));
  }

  @override
  void dispose() {
    _loadSeq++;
    _clearHistorySearchState();
    _searchController.dispose();
    if (_subscribedRoute != null) {
      routeObserver.unsubscribe(this);
      _subscribedRoute = null;
    }
    super.dispose();
  }

  void _clearHistorySearchState() {
    _historySearchDebounce?.cancel();
    _historySearchDebounce = null;
    _historySearchSeq++;
    _historySearchActiveQuery = null;
    _historySearchItems = null;
  }

  void _scheduleHistorySearch(String rawQuery, {bool immediate = false}) {
    _historySearchDebounce?.cancel();
    _historySearchDebounce = null;
    final seq = ++_historySearchSeq;
    final trimmed = rawQuery.trim();
    if (_mode != _ShelfViewMode.historyOnly || trimmed.isEmpty) {
      _historySearchActiveQuery = null;
      _historySearchItems = null;
      return;
    }
    if (immediate) {
      unawaited(_runHistorySearch(trimmed, seq));
      return;
    }
    _historySearchDebounce = Timer(_historySearchDebounceDuration, () {
      unawaited(_runHistorySearch(trimmed, seq));
    });
  }

  Future<void> _runHistorySearch(String query, int seq) async {
    try {
      final matchedHistories = await _repository.searchHistory(query);
      if (!mounted || seq != _historySearchSeq) return;
      final snapshot = _snapshot;
      final merged =
          mergeShelfItems(
                histories: matchedHistories,
                downloads: snapshot?.downloads ?? const <ShelfDownloadRecord>[],
                markers: snapshot?.markers ?? const <int, ShelfMarker>{},
              )
              .where((item) => item.hasViewRecord && item.matchesQuery(query))
              .toList(growable: false);
      setState(() {
        _historySearchActiveQuery = query;
        _historySearchItems = merged;
      });
    } catch (_) {
      if (!mounted || seq != _historySearchSeq) return;
      // Preserve in-memory fallback results if full-DB search fails.
    }
  }

  Future<void> _load({
    bool silent = false,
    bool forceReloadMarkers = false,
  }) async {
    final seq = ++_loadSeq;
    if (!silent && mounted) {
      setState(() {
        _loading = _snapshot == null;
        _loadError = null;
      });
    }
    try {
      final snapshot = await _repository.load(
        historyLimit: _historyLimit,
        forceReloadMarkers: forceReloadMarkers,
      );
      if (!mounted || seq != _loadSeq) return;
      _syncSelectedTag(_selectBaseItems(snapshot, _mode));
      setState(() {
        _snapshot = snapshot;
        _loading = false;
        _loadingMore = false;
        _loadMoreFailed = false;
        _failedHistoryPageSize = null;
        _loadError = null;
      });
      if (_mode == _ShelfViewMode.historyOnly &&
          _searchQuery.trim().isNotEmpty) {
        _scheduleHistorySearch(_searchQuery, immediate: true);
      }
    } catch (error) {
      if (!mounted || seq != _loadSeq) return;
      if (silent && _snapshot != null) {
        setState(() {
          _loadingMore = false;
        });
        _showMessage('刷新$_screenTitle失败');
      } else {
        setState(() {
          _loading = false;
          _loadingMore = false;
          _loadError = error;
        });
      }
    }
  }

  Future<void> _loadNextHistoryPage({
    int pageSize = shelfHistoryPageIncrement,
  }) async {
    final currentSnapshot = _snapshot;
    if (currentSnapshot == null) {
      await _load(silent: true);
      return;
    }
    final seq = ++_loadSeq;
    try {
      final snapshot = await _repository.loadMoreHistory(
        currentSnapshot,
        pageSize: pageSize,
      );
      if (!mounted || seq != _loadSeq) return;
      _syncSelectedTag(_selectBaseItems(snapshot, _mode));
      setState(() {
        _snapshot = snapshot;
        _historyLimit = snapshot.loadedHistoryLimit;
        _loading = false;
        _loadingMore = false;
        _loadMoreFailed = false;
        _failedHistoryPageSize = null;
        _loadError = null;
      });
    } catch (_) {
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        _loadingMore = false;
        _loadMoreFailed = true;
        _failedHistoryPageSize = pageSize;
      });
    }
  }

  Future<void> _loadMoreHistory() async {
    if (_loadingMore) return;
    setState(() {
      _loadingMore = true;
      _loadMoreFailed = false;
      _failedHistoryPageSize = null;
    });
    await _loadNextHistoryPage(pageSize: shelfHistoryPageIncrement);
  }

  Future<void> _retryHistoryPage() async {
    if (_loadingMore) return;
    final pageSize = _failedHistoryPageSize;
    if (pageSize == null) return;
    setState(() {
      _loadingMore = true;
    });
    await _loadNextHistoryPage(pageSize: pageSize);
  }

  void _syncSelectedTag(List<ShelfItem> items) {
    final currentTag = _selectedTag;
    if (currentTag == null) return;
    final stillExists = items.any((item) => item.hasTagIgnoreCase(currentTag));
    if (!stillExists) {
      _selectedTag = null;
    }
  }

  void _showMessage(
    String message, {
    Duration duration = const Duration(seconds: 2),
  }) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(content: Text(message), duration: duration),
    );
  }

  void _handleStorageIssue(ShelfMarkerStorageException error) {
    final snapshot = _snapshot;
    if (snapshot != null && snapshot.storageIssue?.kind != error.kind) {
      setState(() {
        _snapshot = snapshot.withStorageIssue(error);
      });
    } else if (snapshot != null && snapshot.storageIssue == null) {
      setState(() {
        _snapshot = snapshot.withStorageIssue(error);
      });
    }
    _showMessage(error.userMessage, duration: const Duration(seconds: 4));
  }

  Future<void> _runMarkerMutation({
    required Future<void> Function() action,
    required String fallbackErrorMessage,
    bool showFormatExceptionMessage = false,
  }) async {
    try {
      await action();
    } on ShelfMarkerStorageException catch (error) {
      if (!mounted) return;
      _handleStorageIssue(error);
    } on FormatException catch (error) {
      if (!mounted) return;
      _showMessage(
        showFormatExceptionMessage ? error.message : fallbackErrorMessage,
      );
    } catch (_) {
      if (!mounted) return;
      _showMessage(fallbackErrorMessage);
    }
  }

  Future<bool> _confirmDestructiveAction({
    required String title,
    required String content,
    required String confirmLabel,
  }) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: Text(content),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(dialogContext).colorScheme.error,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(confirmLabel),
          ),
        ],
      ),
    );
    return confirmed == true && mounted;
  }

  Future<void> _toggleReadLater(ShelfItem item) async {
    final nextValue = !item.isReadLater;
    await _runMarkerMutation(
      action: () async {
        final result = await _repository.setReadLater(
          item.comicId,
          nextValue,
          titleSnapshot: nextValue ? item.title : null,
        );
        if (!mounted) return;
        _applyMarkers(result.markers);
        _showUndoMessage(
          result.isLater ? '已加入稍后再看' : '已移出稍后再看',
          onUndo: () => _undoLaterMutation(result),
        );
      },
      fallbackErrorMessage: '保存稍后再看标记失败，请重试',
    );
  }

  void _applyMarkers(Map<int, ShelfMarker> nextMarkers) {
    final snapshot = _snapshot;
    if (snapshot == null) return;
    final updated = snapshot.withUpdatedMarkers(nextMarkers);
    List<ShelfItem>? updatedSearchItems = _historySearchItems;
    final activeQuery = _historySearchActiveQuery;
    if (_mode == _ShelfViewMode.historyOnly &&
        updatedSearchItems != null &&
        activeQuery != null) {
      final matchedHistories = updatedSearchItems
          .map((item) => item.history)
          .whereType<ShelfHistoryRecord>()
          .toList(growable: false);
      updatedSearchItems =
          mergeShelfItems(
                histories: matchedHistories,
                downloads: updated.downloads,
                markers: updated.markers,
              )
              .where(
                (item) => item.hasViewRecord && item.matchesQuery(activeQuery),
              )
              .toList(growable: false);
    }
    _syncSelectedTag(updatedSearchItems ?? _selectBaseItems(updated, _mode));
    setState(() {
      _snapshot = updated;
      _historySearchItems = updatedSearchItems;
    });
  }

  Future<void> _undoLaterMutation(ShelfLaterMutationResult mutation) async {
    await _runMarkerMutation(
      action: () async {
        final restored = await _repository.undoLaterMutation(mutation);
        if (!mounted) return;
        _applyMarkers(restored);
        _showMessage('已撤销');
      },
      fallbackErrorMessage: '撤销失败，请重试',
    );
  }

  void _showUndoMessage(
    String message, {
    required Future<void> Function() onUndo,
  }) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(message),
        duration: const Duration(seconds: 3),
        persist: false,
        action: SnackBarAction(
          label: '撤销',
          onPressed: () {
            unawaited(onUndo());
          },
        ),
      ),
    );
  }

  List<({String tag, int count})> _currentCustomTagCounts() {
    final snapshot = _snapshot;
    if (snapshot == null) return const <({String tag, int count})>[];
    final counts = <String, ({String display, int count})>{};
    for (final marker in snapshot.markers.values) {
      final seenInMarker = <String>{};
      for (final raw in marker.tags) {
        final key = raw.toLowerCase();
        if (!seenInMarker.add(key)) continue;
        final existing = counts[key];
        counts[key] = existing == null
            ? (display: raw, count: 1)
            : (display: existing.display, count: existing.count + 1);
      }
    }
    final list =
        counts.values
            .map((entry) => (tag: entry.display, count: entry.count))
            .toList()
          ..sort((a, b) {
            final cmp = b.count.compareTo(a.count);
            if (cmp != 0) return cmp;
            return a.tag.toLowerCase().compareTo(b.tag.toLowerCase());
          });
    return list;
  }

  Future<void> _openGlobalTagManagerSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) {
        return _GlobalTagManagerSheet(
          loadTags: _currentCustomTagCounts,
          onRenameTag: _renameTagGlobally,
          onMergeTag: _mergeTagsGlobally,
          onDeleteTag: _deleteTagGlobally,
        );
      },
    );
  }

  Future<bool> _runGlobalTagMutation({
    required Future<ShelfGlobalTagMutationResult> Function() mutate,
    required String matchedSelectedTag,
    String? replacementSelectedTag,
    required String Function(ShelfGlobalTagMutationResult result)
    successMessage,
    required String fallbackErrorMessage,
  }) async {
    var succeeded = false;
    await _runMarkerMutation(
      action: () async {
        final result = await mutate();
        if (!mounted) return;
        if (_selectedTag != null &&
            _selectedTag!.toLowerCase() == matchedSelectedTag.toLowerCase()) {
          _selectedTag = replacementSelectedTag;
        }
        _applyMarkers(result.markers);
        _showMessage(successMessage(result));
        succeeded = true;
      },
      fallbackErrorMessage: fallbackErrorMessage,
      showFormatExceptionMessage: true,
    );
    return succeeded;
  }

  Future<bool> _renameTagGlobally(String oldTag, String newTag) async {
    final normalizedNew = normalizeShelfTag(newTag);
    if (normalizedNew == null) {
      _showMessage('标签名称不能为空');
      return false;
    }
    return _runGlobalTagMutation(
      mutate: () => _repository.renameTagGlobally(oldTag, normalizedNew),
      matchedSelectedTag: oldTag,
      replacementSelectedTag: normalizedNew,
      successMessage: (result) =>
          '已将标签「#$oldTag」重命名为「#$normalizedNew」（影响 ${result.affectedCount} 部作品）',
      fallbackErrorMessage: '重命名标签失败，请重试',
    );
  }

  Future<bool> _mergeTagsGlobally(String sourceTag, String targetTag) async {
    return _runGlobalTagMutation(
      mutate: () => _repository.mergeTags(sourceTag, targetTag),
      matchedSelectedTag: sourceTag,
      replacementSelectedTag: targetTag,
      successMessage: (result) =>
          '已将「#$sourceTag」合并到「#$targetTag」（影响 ${result.affectedCount} 部作品）',
      fallbackErrorMessage: '合并标签失败，请重试',
    );
  }

  Future<bool> _deleteTagGlobally(String tag) async {
    return _runGlobalTagMutation(
      mutate: () => _repository.deleteTagGlobally(tag),
      matchedSelectedTag: tag,
      successMessage: (result) =>
          '已全局删除标签「#$tag」（影响 ${result.affectedCount} 部作品）',
      fallbackErrorMessage: '删除标签失败，请重试',
    );
  }

  Future<void> _editTags(ShelfItem item) async {
    final allCustomTags = (_snapshot?.items ?? const <ShelfItem>[])
        .expand((entry) => entry.customTags)
        .toList(growable: false);
    final suggestedTags = normalizeShelfTags(allCustomTags);

    final updatedTags = await showDialog<List<String>>(
      context: context,
      builder: (dialogContext) => _EditTagsDialog(
        title: item.displayTitle,
        initialTags: item.customTags,
        suggestedTags: suggestedTags,
      ),
    );
    if (updatedTags == null || !mounted) return;

    await _runMarkerMutation(
      action: () async {
        final nextMarkers = await _repository.setTags(
          item.comicId,
          updatedTags,
        );
        if (!mounted) return;
        _applyMarkers(nextMarkers);
        _showMessage(
          updatedTags.isEmpty ? '已清空此条自定义标签' : '已保存 ${updatedTags.length} 个标签',
        );
      },
      fallbackErrorMessage: '保存标签失败',
    );
  }

  Future<void> _editNote(ShelfItem item) async {
    final updatedNote = await showShelfNoteEditorSheet(
      context,
      initialNote: item.note,
      comicTitle: item.displayTitle,
    );
    if (updatedNote == null || !mounted) return;
    final normalized = normalizeShelfNote(updatedNote);
    if (normalized == item.note) return;

    await _runMarkerMutation(
      action: () async {
        final result = await _repository.setNote(item.comicId, normalized);
        if (!mounted) return;
        _applyMarkers(result.markers);
        _showMessage(normalized.isEmpty ? '已清空本地备注' : '已保存本地备注');
      },
      fallbackErrorMessage: '保存本地备注失败',
    );
  }

  Future<void> _deleteSingleMarker(ShelfItem item) async {
    if (!item.hasLocalMarker) return;
    final confirmed = await _confirmDestructiveAction(
      title: '删除本地标记',
      content:
          '确定移除《${item.displayTitle}》的「稍后再看」、自定义标签与本地备注吗？\n\n不会删除本地历史记录、下载文件或官网收藏。',
      confirmLabel: '删除标记',
    );
    if (!confirmed) return;

    await _runMarkerMutation(
      action: () async {
        final nextMarkers = await _repository.removeMarker(item.comicId);
        if (!mounted) return;
        _applyMarkers(nextMarkers);
        _showMessage('已删除此条本地标记');
      },
      fallbackErrorMessage: '删除标记失败',
    );
  }

  Future<void> _deleteSingleHistory(ShelfItem item) async {
    if (!item.hasViewRecord) return;
    final confirmed = await _confirmDestructiveAction(
      title: '删除阅读历史',
      content:
          '确定删除《${item.displayTitle}》的本地阅读历史与阅读进度吗？\n\n仅清除此条阅读历史，不会删除本地下载、稍后再看、自定义标签或官网收藏。',
      confirmLabel: '删除历史',
    );
    if (!confirmed) return;
    try {
      final remover =
          widget._onDeleteHistoryByIdForTest ?? methods.clearHistoryById;
      await remover(item.comicId);
      if (!mounted) return;
      await _load(silent: true);
      if (!mounted) return;
      _showMessage('已删除此条历史记录');
    } catch (_) {
      if (!mounted) return;
      _showMessage('删除历史记录失败，请重试');
    }
  }

  Future<void> _deleteSingleHistoryInline(ShelfItem item) async {
    if (!item.hasViewRecord) return;
    HistoryEntrySnapshot? snapshot;
    try {
      if (widget._onDeleteHistoryByIdForTest == null) {
        snapshot = await methods.loadHistoryEntrySnapshot(item.comicId);
      } else if (item.history != null) {
        snapshot = HistoryEntrySnapshot(
          comicId: item.comicId,
          title: item.history!.title,
          cover: item.history!.cover,
          favouriteId: 0,
          lastPage: item.history!.lastPage,
          viewedAt: item.history!.viewedAt,
        );
      }
      final remover =
          widget._onDeleteHistoryByIdForTest ?? methods.clearHistoryById;
      await remover(item.comicId);
      if (!mounted) return;
      await _load(silent: true);
      if (!mounted) return;
      final capturedSnapshot = snapshot;
      final restorer =
          widget._onRestoreHistorySnapshotForTest ??
          (widget._onDeleteHistoryByIdForTest == null
              ? methods.restoreHistoryEntrySnapshot
              : null);
      if (capturedSnapshot != null && restorer != null) {
        _showUndoMessage(
          '已删除《${item.displayTitle}》的阅读历史',
          onUndo: () async {
            try {
              final restored = await restorer(capturedSnapshot);
              if (!mounted) return;
              await _load(silent: true);
              if (!mounted) return;
              _showMessage(restored ? '已撤销' : '已有更新的阅读记录，未覆盖');
            } catch (_) {
              if (!mounted) return;
              _showMessage('撤销失败，请重试');
            }
          },
        );
      } else {
        _showMessage('已删除此条历史记录');
      }
    } catch (_) {
      if (!mounted) return;
      _showMessage('删除历史记录失败，请重试');
    }
  }

  Future<void> _confirmClearAllHistory() async {
    final selectedRange = await showDialog<_HistoryClearRange>(
      context: context,
      builder: (dialogContext) {
        var currentRange = _HistoryClearRange.all;
        return StatefulBuilder(
          builder: (context, setDialogState) => AlertDialog(
            title: const Text('清空阅读历史'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  RadioGroup<_HistoryClearRange>(
                    groupValue: currentRange,
                    onChanged: (value) {
                      if (value == null) return;
                      setDialogState(() {
                        currentRange = value;
                      });
                    },
                    child: const Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        RadioListTile<_HistoryClearRange>(
                          key: shelfClearRange24HoursKey,
                          contentPadding: EdgeInsets.zero,
                          dense: true,
                          title: Text('最近 24 小时'),
                          value: _HistoryClearRange.last24Hours,
                        ),
                        RadioListTile<_HistoryClearRange>(
                          key: shelfClearRange7DaysKey,
                          contentPadding: EdgeInsets.zero,
                          dense: true,
                          title: Text('最近 7 天'),
                          value: _HistoryClearRange.last7Days,
                        ),
                        RadioListTile<_HistoryClearRange>(
                          key: shelfClearRangeOlder30DaysKey,
                          contentPadding: EdgeInsets.zero,
                          dense: true,
                          title: Text('30 天前'),
                          value: _HistoryClearRange.olderThan30Days,
                        ),
                        RadioListTile<_HistoryClearRange>(
                          key: shelfClearRangeAllKey,
                          contentPadding: EdgeInsets.zero,
                          dense: true,
                          title: Text('全部历史'),
                          value: _HistoryClearRange.all,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '仅清理本地阅读历史，不会删除本地下载、稍后再看、自定义标签或官网收藏。',
                    style: Theme.of(dialogContext).textTheme.bodySmall
                        ?.copyWith(
                          color: Theme.of(
                            dialogContext,
                          ).colorScheme.onSurfaceVariant,
                        ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('取消'),
              ),
              TextButton(
                style: TextButton.styleFrom(
                  foregroundColor: Theme.of(dialogContext).colorScheme.error,
                ),
                onPressed: () => Navigator.of(dialogContext).pop(currentRange),
                child: const Text('确定'),
              ),
            ],
          ),
        );
      },
    );
    if (selectedRange == null || !mounted) return;
    try {
      final nowMs =
          (widget._nowForTest ?? DateTime.now)().millisecondsSinceEpoch;
      final rangeClearer =
          widget._onClearHistoryInRangeForTest ??
          ({int? newerThanMs, int? olderThanMs}) => methods.clearHistoryInRange(
            newerThanMs: newerThanMs,
            olderThanMs: olderThanMs,
          );
      final String message;
      switch (selectedRange) {
        case _HistoryClearRange.last24Hours:
          await rangeClearer(
            newerThanMs: nowMs - const Duration(hours: 24).inMilliseconds,
          );
          message = '已清理最近 24 小时的阅读历史';
        case _HistoryClearRange.last7Days:
          await rangeClearer(
            newerThanMs: nowMs - const Duration(days: 7).inMilliseconds,
          );
          message = '已清理最近 7 天的阅读历史';
        case _HistoryClearRange.olderThan30Days:
          await rangeClearer(
            olderThanMs: nowMs - const Duration(days: 30).inMilliseconds,
          );
          message = '已清理 30 天前的阅读历史';
        case _HistoryClearRange.all:
          final clearer =
              widget._onClearAllHistoryForTest ?? methods.clearHistory;
          await clearer();
          _historyLimit = defaultShelfHistoryLimit;
          message = '已清空本地阅读历史';
      }
      if (!mounted) return;
      await _load(silent: true);
      if (!mounted) return;
      _showMessage(message);
    } catch (_) {
      if (!mounted) return;
      _showMessage('清空阅读历史失败，请重试');
    }
  }

  Future<void> _confirmClearAllMarkers() async {
    final snapshot = _snapshot;
    if (widget.laterOnly) {
      final laterCount =
          snapshot?.markers.values.where((m) => m.readLater).length ?? 0;
      if (laterCount == 0) {
        _showMessage('当前没有可清空的稍后再看作品');
        return;
      }
      final confirmed = await _confirmDestructiveAction(
        title: '清空稍后再看',
        content:
            '确定清空全部 $laterCount 条「稍后再看」记录吗？\n\n会清除对应本地标题快照，保留已有自定义标签，且不会删除历史记录、下载文件或官网收藏。',
        confirmLabel: '全部清空',
      );
      if (!confirmed) return;
      await _runMarkerMutation(
        action: () async {
          final nextMarkers = await _repository.clearAllReadLater();
          if (!mounted) return;
          _applyMarkers(nextMarkers);
          _showMessage('已清空全部稍后再看');
        },
        fallbackErrorMessage: '清空稍后再看失败，请重试',
      );
      return;
    }

    final markerCount = snapshot?.markers.length ?? 0;
    if (markerCount == 0) {
      _showMessage('当前没有可清空的本地标记');
      return;
    }

    final confirmed = await _confirmDestructiveAction(
      title: '清空全部本地标记',
      content:
          '确定清空全部 $markerCount 条本地标记（稍后再看与自定义标签）吗？\n\n仅清除本地标记，不会删除历史记录、本地下载或官网收藏。',
      confirmLabel: '全部清空',
    );
    if (!confirmed) return;

    await _runMarkerMutation(
      action: () async {
        final nextMarkers = await _repository.clearAllMarkers();
        if (!mounted) return;
        _applyMarkers(nextMarkers);
        _showMessage('已清空全部本地标记');
      },
      fallbackErrorMessage: '清空标记失败，请重试',
    );
  }

  Future<ShelfItem> _hydrateItemForDetail(ShelfItem item) async {
    final repo = _repository;
    if (repo is SqliteShelfRepository) {
      return repo.hydrateItemForDetail(item);
    }
    return item;
  }

  Future<void> _openItem(ShelfItem item, {bool forceOnline = false}) async {
    final testOpener = widget._onOpenItemForTest;
    if (testOpener != null) {
      testOpener(context, item, forceOnline: forceOnline);
      return;
    }
    final hydrated = await _hydrateItemForDetail(item);
    if (!mounted) return;
    if (!forceOnline &&
        hydrated.canOpenOfflineDetail &&
        hydrated.download != null) {
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) =>
              DownloadInfoScreen(hydrated.download!.toDownloadDto()),
        ),
      );
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ComicInfoScreen(hydrated.toComicSimple()),
      ),
    );
  }

  Future<void> _resumeItem(ShelfItem item) async {
    if (_resumingComicId != null || !mounted) {
      return;
    }
    setState(() {
      _resumingComicId = item.comicId;
    });
    try {
      final hydrated = await _hydrateItemForDetail(item);
      if (!mounted) return;
      final target = await resolveComicResume(
        QuickResumeHistoryEntry(
          comicId: hydrated.comicId,
          title: hydrated.displayTitle,
          cover: hydrated.coverUrl,
          favouriteId: 0,
          lastPage: hydrated.lastPage ?? 0,
          viewedAt: hydrated.viewedAtMs ?? 0,
        ),
      );
      if (!mounted) return;
      setState(() {
        _resumingComicId = null;
      });
      final route = _subscribedRoute ?? ModalRoute.of(context);
      if (route != null && !route.isCurrent) {
        return;
      }
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => buildQuickResumeReaderScreen(target),
        ),
      );
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _resumingComicId = null;
      });
      final messenger = ScaffoldMessenger.maybeOf(context);
      if (messenger != null) {
        messenger
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text('续读「${item.displayTitle}」失败，请检查网络后重试'),
              action: SnackBarAction(
                label: '重试',
                onPressed: () {
                  if (mounted) {
                    unawaited(_resumeItem(item));
                  }
                },
              ),
            ),
          );
      }
    } finally {
      if (mounted && _resumingComicId == item.comicId) {
        setState(() {
          _resumingComicId = null;
        });
      }
    }
  }

  void _showBasisDialog(ShelfItem item) {
    final viewedText = item.viewedAtMs != null
        ? _formatTimestamp(item.viewedAtMs!)
        : '未知（无本地浏览记录）';
    final downloadText = item.hasDownload
        ? '${item.downloadState.label}'
              '${item.totalPages != null ? '（共 ${item.totalPages} 页，已下 ${item.download!.pageDown} 页）' : '（总页数未知）'}'
        : '未下载';
    final pageText = item.lastPage != null
        ? '第 ${item.lastPage! + 1} 页'
        : '无本地阅读进度';

    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('分类依据'),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                item.displayTitle,
                style: Theme.of(dialogContext).textTheme.titleSmall,
              ),
              const SizedBox(height: 12),
              _BasisRow(label: '当前判定', value: item.readingState.label),
              _BasisRow(label: '判定依据', value: item.classificationBasis),
              _BasisRow(label: '本地进度', value: pageText),
              _BasisRow(label: '最近查看', value: viewedText),
              _BasisRow(label: '本地下载', value: downloadText),
              _BasisRow(
                label: '稍后再看',
                value: item.isReadLater
                    ? (item.laterAddedAtMs != null
                          ? '已加入（${_formatTimestamp(item.laterAddedAtMs!)}）'
                          : '已加入（本地）')
                    : '未加入',
              ),
              _BasisRow(
                label: '自定义标签',
                value: item.customTags.isEmpty
                    ? '无'
                    : item.customTags.join('、'),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  String get _aboutTitle {
    switch (_mode) {
      case _ShelfViewMode.laterOnly:
        return '稍后再看说明';
      case _ShelfViewMode.historyOnly:
        return '阅读历史说明';
      case _ShelfViewMode.collectionOnly:
        return '标签整理说明';
      case _ShelfViewMode.all:
        return '本地数据说明';
    }
  }

  void _showAboutDialog() {
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(_aboutTitle),
        content: const SingleChildScrollView(
          child: Text(
            '• 仅按需读取本机已有历史记录与下载数据，不自动发起网络请求。\n'
            '• 独立于官网收藏，任何本地标记、标签与清理均不会修改官网收藏。\n'
            '• 清空阅读历史不会删除本地下载、稍后再看或自定义标签。\n'
            '• 阅读状态严格依据本地客观记录判定：\n'
            '  - 已读完：仅对已知总页数且读至末页的作品判定，未知总页数时不猜测。\n'
            '  - 阅读中：存在明确翻页记录（超过第 1 页）且未达已知末页。\n'
            '  - 已下载未读：本地下载完成且无任何本地浏览/阅读记录。\n'
            '  - 进度未知：仅浏览详情或停在第 1 页、下载未完成、或仅存本地标记。',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  Future<void> _copyVisibleShare() async {
    if (!mounted) return;
    _ensureDerivedView();
    final visibleItems = _visibleItems;
    if (visibleItems.isEmpty) {
      _showMessage('当前列表没有可复制的内容');
      return;
    }
    // Only the currently filtered/loaded items are shared, in display order.
    // No network, no prefetch and no shelf/favourite mutation is performed.
    final works = visibleItems.map(
      (item) => SharedWork(id: item.comicId, title: item.displayTitle),
    );
    await copyReadingList(context, works);
  }

  Future<void> _openReadingLists() async {
    if (!mounted) return;
    await openReadingLists(context, showImport: true);
  }

  void _resetFilters() {
    setState(() {
      _selectedFilter = widget.laterOnly
          ? ShelfFilter.readLater
          : ShelfFilter.all;
      _selectedTag = null;
      _searchQuery = '';
      _searchController.clear();
      _clearHistorySearchState();
    });
  }

  void _enterSelectionMode({int? initialComicId}) {
    setState(() {
      _selectionMode = true;
      _selectedIds.clear();
      if (initialComicId != null) {
        _selectedIds.add(initialComicId);
      }
    });
  }

  void _exitSelectionMode() {
    if (!_selectionMode && _selectedIds.isEmpty) return;
    setState(() {
      _selectionMode = false;
      _selectedIds.clear();
    });
  }

  void _toggleItemSelection(int comicId) {
    setState(() {
      if (!_selectedIds.remove(comicId)) {
        _selectedIds.add(comicId);
      }
    });
  }

  void _toggleSelectAllVisible() {
    _ensureDerivedView();
    final visibleIds = _visibleItems.map((item) => item.comicId).toSet();
    if (visibleIds.isEmpty) return;
    final allSelected = visibleIds.every((id) => _selectedIds.contains(id));
    setState(() {
      if (allSelected) {
        _selectedIds.clear();
      } else {
        _selectedIds
          ..clear()
          ..addAll(visibleIds);
      }
    });
  }

  void _invertVisibleSelection() {
    _ensureDerivedView();
    final visibleIds = _visibleItems.map((item) => item.comicId).toSet();
    if (visibleIds.isEmpty) return;
    setState(() {
      final next = <int>{};
      for (final id in visibleIds) {
        if (!_selectedIds.contains(id)) {
          next.add(id);
        }
      }
      _selectedIds
        ..clear()
        ..addAll(next);
    });
  }

  List<ShelfItem> _selectedVisibleItems() {
    if (_selectedIds.isEmpty) return const <ShelfItem>[];
    return _visibleItems
        .where((item) => _selectedIds.contains(item.comicId))
        .toList(growable: false);
  }

  bool _isDownloadEligible(ShelfItem item) {
    return !item.isDownloadCompleted &&
        item.downloadState != ShelfDownloadState.downloading;
  }

  Future<void> _runBatchMutation({
    required Future<void> Function() action,
    required String fallbackErrorMessage,
    bool handleStorageException = true,
  }) async {
    setState(() {
      _batchMutating = true;
    });
    try {
      if (handleStorageException) {
        await _runMarkerMutation(
          action: action,
          fallbackErrorMessage: fallbackErrorMessage,
        );
      } else {
        try {
          await action();
        } catch (_) {
          if (!mounted) return;
          _showMessage(fallbackErrorMessage);
        }
      }
    } finally {
      if (mounted) {
        setState(() {
          _batchMutating = false;
        });
      }
    }
  }

  Future<void> _batchSetReadLater(List<ShelfItem> selectedItems) async {
    if (_batchMutating || selectedItems.isEmpty) return;
    final targetReadLater = !selectedItems.every((item) => item.isReadLater);
    final ids = selectedItems
        .map((item) => item.comicId)
        .toList(growable: false);
    final titleSnapshots = <int, String>{
      if (targetReadLater)
        for (final item in selectedItems) item.comicId: item.title,
    };

    await _runBatchMutation(
      action: () async {
        final result = await _repository.setReadLaterBatch(
          ids,
          targetReadLater,
          titleSnapshots: titleSnapshots,
        );
        if (!mounted) return;
        _applyMarkers(result.markers);
        final count = result.affectedCount > 0
            ? result.affectedCount
            : ids.length;
        _showUndoMessage(
          targetReadLater ? '已将 $count 项加入稍后再看' : '已将 $count 项移出稍后再看',
          onUndo: () => _undoBatchLaterMutation(result),
        );
      },
      fallbackErrorMessage: '批量保存稍后再看失败，请重试',
    );
  }

  Future<void> _undoBatchLaterMutation(
    ShelfBatchLaterMutationResult mutation,
  ) async {
    await _runMarkerMutation(
      action: () async {
        final restored = await _repository.undoBatchLaterMutation(mutation);
        if (!mounted) return;
        _applyMarkers(restored);
        _showMessage('已撤销');
      },
      fallbackErrorMessage: '撤销失败，请重试',
    );
  }

  Future<void> _batchEditTags(List<ShelfItem> selectedItems) async {
    if (_batchMutating || selectedItems.isEmpty) return;
    final allCustomTags = (_snapshot?.items ?? const <ShelfItem>[])
        .expand((entry) => entry.customTags)
        .toList(growable: false);
    final suggestedTags = normalizeShelfTags(allCustomTags);

    final tagCounts = <String, ({String display, int count})>{};
    for (final item in selectedItems) {
      final seenInItem = <String>{};
      for (final tag in item.customTags) {
        final key = tag.toLowerCase();
        if (!seenInItem.add(key)) continue;
        final existing = tagCounts[key];
        tagCounts[key] = existing == null
            ? (display: tag, count: 1)
            : (display: existing.display, count: existing.count + 1);
      }
    }
    final existingOnSelected = tagCounts.values.toList()
      ..sort((a, b) {
        final cmp = b.count.compareTo(a.count);
        if (cmp != 0) return cmp;
        return a.display.toLowerCase().compareTo(b.display.toLowerCase());
      });

    final result =
        await showDialog<({List<String> addTags, List<String> removeTags})>(
          context: context,
          builder: (dialogContext) => _BatchEditTagsDialog(
            selectedCount: selectedItems.length,
            existingTags: existingOnSelected,
            suggestedTags: suggestedTags,
          ),
        );
    if (result == null || !mounted) return;
    if (result.addTags.isEmpty && result.removeTags.isEmpty) return;

    final ids = selectedItems
        .map((item) => item.comicId)
        .toList(growable: false);
    await _runBatchMutation(
      action: () async {
        final nextMarkers = await _repository.updateTagsBatch(
          ids,
          addTags: result.addTags,
          removeTags: result.removeTags,
        );
        if (!mounted) return;
        _applyMarkers(nextMarkers);
        _showMessage('已更新 ${ids.length} 项自定义标签');
      },
      fallbackErrorMessage: '批量保存标签失败，请重试',
    );
  }

  Future<void> _batchDownload(List<ShelfItem> selectedItems) async {
    if (_batchMutating || selectedItems.isEmpty) return;
    setState(() {
      _batchMutating = true;
    });
    try {
      final outcome = await confirmAndEnqueueBatchDownload(
        context,
        comics: selectedItems.map((item) => item.toComicSimple()),
        sourceLabel: _screenTitle,
        statusLookupForTest: widget._batchDownloadStatusLookupForTest,
        pushToDownloadsForTest: widget._onPushToDownloadsForTest,
        networkPolicyForTest: widget._networkPolicyForTest,
      );
      if (!mounted) return;
      if (outcome.confirmed && outcome.queuedCount > 0) {
        _exitSelectionMode();
        unawaited(_load(silent: true));
      }
    } finally {
      if (mounted) {
        setState(() {
          _batchMutating = false;
        });
      }
    }
  }

  Future<void> _batchRemoveMarkers(List<ShelfItem> selectedItems) async {
    if (_batchMutating || selectedItems.isEmpty) return;
    final markedItems = selectedItems
        .where((item) => item.hasLocalMarker)
        .toList(growable: false);
    if (markedItems.isEmpty) return;

    final confirmed = await _confirmDestructiveAction(
      title: '移除本地标记',
      content:
          '确定移除所选 ${markedItems.length} 项的本地标记（稍后再看与自定义标签）吗？\n\n仅清除本地标记，不会删除本地阅读历史、下载文件或官网收藏。',
      confirmLabel: '移除标记',
    );
    if (!confirmed) return;

    final ids = markedItems.map((item) => item.comicId).toList(growable: false);
    await _runBatchMutation(
      action: () async {
        final nextMarkers = await _repository.removeMarkersBatch(ids);
        if (!mounted) return;
        _applyMarkers(nextMarkers);
        _exitSelectionMode();
        _showMessage('已移除 ${ids.length} 项本地标记');
      },
      fallbackErrorMessage: '批量移除标记失败，请重试',
    );
  }

  Future<void> _batchDeleteHistory(List<ShelfItem> selectedItems) async {
    if (_batchMutating || selectedItems.isEmpty) return;
    final historyItems = selectedItems
        .where((item) => item.hasViewRecord)
        .toList(growable: false);
    if (historyItems.isEmpty) return;

    final confirmed = await _confirmDestructiveAction(
      title: '删除阅读历史',
      content:
          '确定删除所选 ${historyItems.length} 项的本地阅读历史与阅读进度吗？\n\n仅清除本地阅读历史记录，不会删除本地下载、稍后再看、自定义标签或官网收藏。',
      confirmLabel: '删除历史',
    );
    if (!confirmed) return;

    final ids = historyItems
        .map((item) => item.comicId)
        .toList(growable: false);
    await _runBatchMutation(
      handleStorageException: false,
      action: () async {
        final remover =
            widget._onDeleteHistoryByIdsForTest ?? methods.clearHistoryByIds;
        await remover(ids);
        if (!mounted) return;
        _exitSelectionMode();
        await _load(silent: true);
        if (!mounted) return;
        _showMessage('已删除 ${ids.length} 项阅读历史');
      },
      fallbackErrorMessage: '批量删除阅读历史失败，请重试',
    );
  }

  PreferredSizeWidget _buildSelectionAppBar(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final visibleCount = _visibleItems.length;
    final selectedCount = _selectedIds.length;
    final allVisibleSelected =
        visibleCount > 0 &&
        _visibleItems.every((item) => _selectedIds.contains(item.comicId));

    return AppBar(
      key: const ValueKey<String>('shelf_selection_appbar'),
      backgroundColor: colorScheme.surfaceContainerLow,
      surfaceTintColor: Colors.transparent,
      leadingWidth: 56,
      leading: IconButton(
        key: shelfSelectionCloseButtonKey,
        tooltip: '退出多选',
        icon: const Icon(Icons.close),
        constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
        style: IconButton.styleFrom(minimumSize: const Size(48, 48)),
        onPressed: _exitSelectionMode,
      ),
      titleSpacing: 4,
      title: Text(
        '已选 $selectedCount 项',
        maxLines: 1,
        softWrap: false,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.titleMedium?.copyWith(
          fontWeight: FontWeight.w700,
          color: colorScheme.onSurface,
        ),
      ),
      actions: [
        TextButton.icon(
          key: shelfSelectionSelectAllButtonKey,
          onPressed: visibleCount == 0 ? null : _toggleSelectAllVisible,
          style: TextButton.styleFrom(
            minimumSize: const Size(48, 48),
            padding: const EdgeInsets.symmetric(horizontal: 10),
            tapTargetSize: MaterialTapTargetSize.padded,
          ),
          icon: Icon(
            allVisibleSelected ? Icons.deselect : Icons.select_all,
            size: 20,
          ),
          label: Text(allVisibleSelected ? '取消全选' : '全选'),
        ),
        TextButton(
          key: shelfSelectionInvertButtonKey,
          onPressed: visibleCount == 0 ? null : _invertVisibleSelection,
          style: TextButton.styleFrom(
            minimumSize: const Size(48, 48),
            padding: const EdgeInsets.symmetric(horizontal: 10),
            tapTargetSize: MaterialTapTargetSize.padded,
          ),
          child: const Text('反选'),
        ),
      ],
    );
  }

  Widget _buildSelectionBottomBar(
    BuildContext context,
    List<ShelfItem> selectedItems,
  ) {
    final colorScheme = Theme.of(context).colorScheme;
    final hasSelection = selectedItems.isNotEmpty && !_batchMutating;
    final allReadLater =
        selectedItems.isNotEmpty && selectedItems.every((i) => i.isReadLater);
    final hasEligibleDownload = selectedItems.any(_isDownloadEligible);
    final hasMarked = selectedItems.any((i) => i.hasLocalMarker);
    final hasHistory = selectedItems.any((i) => i.hasViewRecord);

    final actions = <Widget>[
      _BottomActionButton(
        key: shelfBatchReadLaterButtonKey,
        icon: allReadLater
            ? Icons.bookmark_remove_outlined
            : Icons.bookmark_add_outlined,
        label: allReadLater ? '移出稍后' : '稍后再看',
        enabled: hasSelection,
        onPressed: () => unawaited(_batchSetReadLater(selectedItems)),
      ),
      _BottomActionButton(
        key: shelfBatchEditTagsButtonKey,
        icon: Icons.label_outline,
        label: '编辑标签',
        enabled: hasSelection,
        onPressed: () => unawaited(_batchEditTags(selectedItems)),
      ),
      if (hasEligibleDownload)
        _BottomActionButton(
          key: shelfBatchDownloadButtonKey,
          icon: Icons.download_outlined,
          label: '下载',
          enabled: hasSelection,
          onPressed: () => unawaited(_batchDownload(selectedItems)),
        ),
      if (hasMarked)
        _BottomActionButton(
          key: shelfBatchRemoveMarkersButtonKey,
          icon: Icons.layers_clear_outlined,
          label: '移除标记',
          destructive: true,
          enabled: hasSelection,
          onPressed: () => unawaited(_batchRemoveMarkers(selectedItems)),
        ),
      if (hasHistory)
        _BottomActionButton(
          key: shelfBatchDeleteHistoryButtonKey,
          icon: Icons.delete_outline,
          label: '删除历史',
          destructive: true,
          enabled: hasSelection,
          onPressed: () => unawaited(_batchDeleteHistory(selectedItems)),
        ),
    ];

    return Material(
      key: shelfSelectionBottomBarKey,
      color: colorScheme.surfaceContainerLow,
      elevation: 4,
      shadowColor: Colors.black26,
      child: SafeArea(
        top: false,
        child: Container(
          decoration: BoxDecoration(
            border: Border(
              top: BorderSide(color: colorScheme.outlineVariant.withAlpha(120)),
            ),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
          child: Row(
            children: [for (final action in actions) Expanded(child: action)],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    _ensureDerivedView();
    final reduceMotion = appShouldReduceMotion(context);
    final clearCount = _clearableMarkerCount;
    final hasClearableMarkers = clearCount > 0;
    final shareCount = _visibleItems.length;
    final titleStyle =
        Theme.of(context).appBarTheme.titleTextStyle ??
        Theme.of(context).textTheme.titleLarge!;
    // Reserve a back target and two full-size actions. Large text gets its own
    // row instead of squeezing the history title down to a character/ellipsis.
    final titlePainter = TextPainter(
      text: TextSpan(text: _screenTitle, style: titleStyle),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    final historyTitleBelow =
        widget.historyOnly &&
        !_searchOpen &&
        titlePainter.width > MediaQuery.sizeOf(context).width - 56 - 96 - 32;
    titlePainter.layout(maxWidth: MediaQuery.sizeOf(context).width - 32);
    final historyTitleHeight = titlePainter.height + 16;
    titlePainter.dispose();

    final selectedItems = _selectionMode
        ? _selectedVisibleItems()
        : const <ShelfItem>[];
    final appBarHeight = _selectionMode
        ? kToolbarHeight
        : (historyTitleBelow
              ? kToolbarHeight + historyTitleHeight
              : kToolbarHeight);

    return PopScope(
      canPop: !_selectionMode,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _selectionMode) {
          _exitSelectionMode();
        }
      },
      child: Scaffold(
        appBar: PreferredSize(
          preferredSize: Size.fromHeight(appBarHeight),
          child: AnimatedSwitcher(
            duration: reduceMotion
                ? Duration.zero
                : const Duration(milliseconds: 160),
            child: _selectionMode
                ? _buildSelectionAppBar(context)
                : AppBar(
                    key: const ValueKey<String>('shelf_normal_appbar'),
                    bottom: historyTitleBelow
                        ? PreferredSize(
                            preferredSize: Size.fromHeight(historyTitleHeight),
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                              child: Align(
                                alignment: AlignmentDirectional.centerStart,
                                child: Semantics(
                                  header: true,
                                  child: Text(_screenTitle, style: titleStyle),
                                ),
                              ),
                            ),
                          )
                        : null,
                    title: historyTitleBelow
                        ? null
                        : AnimatedSwitcher(
                            duration: reduceMotion
                                ? Duration.zero
                                : const Duration(milliseconds: 160),
                            child: _searchOpen
                                ? TextField(
                                    key: shelfSearchFieldKey,
                                    controller: _searchController,
                                    autofocus: true,
                                    textInputAction: TextInputAction.search,
                                    decoration: const InputDecoration(
                                      hintText: '筛选标题、标签或编号（仅本地）',
                                      border: InputBorder.none,
                                      isDense: true,
                                    ),
                                    onChanged: (value) {
                                      setState(() {
                                        _searchQuery = value;
                                        _scheduleHistorySearch(value);
                                      });
                                    },
                                  )
                                : Align(
                                    key: ValueKey<String>(
                                      'shelf_title_$_screenTitle',
                                    ),
                                    alignment: Alignment.centerLeft,
                                    child: Text(
                                      _screenTitle,
                                      maxLines: 1,
                                      softWrap: false,
                                    ),
                                  ),
                          ),
                    actions: [
                      if (_searchOpen)
                        IconButton(
                          tooltip: '关闭筛选',
                          icon: const Icon(Icons.close),
                          onPressed: () {
                            setState(() {
                              _searchOpen = false;
                              _searchQuery = '';
                              _searchController.clear();
                              _clearHistorySearchState();
                            });
                          },
                        )
                      else
                        IconButton(
                          key: shelfSearchButtonKey,
                          tooltip: '本地搜索',
                          icon: const Icon(Icons.search),
                          onPressed: () {
                            setState(() {
                              _searchOpen = true;
                            });
                          },
                        ),
                      if (_mode == _ShelfViewMode.all &&
                          !_searchOpen &&
                          widget.extraAppBarActionBuilder != null)
                        widget.extraAppBarActionBuilder!(context),
                      if (!widget.historyOnly)
                        IconButton(
                          key: shelfRefreshButtonKey,
                          tooltip: '刷新本地数据',
                          icon: const Icon(Icons.refresh),
                          onPressed: () => _load(
                            silent: _snapshot != null,
                            forceReloadMarkers: true,
                          ),
                        ),
                      PopupMenuButton<_ShelfAppBarAction>(
                        key: shelfMoreMenuButtonKey,
                        tooltip: '更多选项',
                        onSelected: (action) {
                          switch (action) {
                            case _ShelfAppBarAction.multiSelect:
                              _enterSelectionMode();
                            case _ShelfAppBarAction.refresh:
                              unawaited(
                                _load(
                                  silent: _snapshot != null,
                                  forceReloadMarkers: true,
                                ),
                              );
                            case _ShelfAppBarAction.clearHistory:
                              unawaited(_confirmClearAllHistory());
                            case _ShelfAppBarAction.copyShare:
                              unawaited(_copyVisibleShare());
                            case _ShelfAppBarAction.openReadingLists:
                              unawaited(_openReadingLists());
                            case _ShelfAppBarAction.clearAllMarkers:
                              unawaited(_confirmClearAllMarkers());
                            case _ShelfAppBarAction.aboutRules:
                              _showAboutDialog();
                          }
                        },
                        itemBuilder: (menuContext) =>
                            <PopupMenuEntry<_ShelfAppBarAction>>[
                              PopupMenuItem<_ShelfAppBarAction>(
                                key: shelfMultiSelectMenuKey,
                                value: _ShelfAppBarAction.multiSelect,
                                enabled: shareCount > 0,
                                child: const Text('多选管理'),
                              ),
                              const PopupMenuDivider(),
                              if (widget.historyOnly) ...[
                                const PopupMenuItem<_ShelfAppBarAction>(
                                  key: shelfRefreshButtonKey,
                                  value: _ShelfAppBarAction.refresh,
                                  child: Text('刷新本地数据'),
                                ),
                                PopupMenuItem<_ShelfAppBarAction>(
                                  key: shelfClearHistoryButtonKey,
                                  value: _ShelfAppBarAction.clearHistory,
                                  child: Text(
                                    '清空阅读历史',
                                    style: TextStyle(
                                      color: Theme.of(
                                        menuContext,
                                      ).colorScheme.error,
                                    ),
                                  ),
                                ),
                                const PopupMenuDivider(),
                              ],
                              PopupMenuItem<_ShelfAppBarAction>(
                                key: shelfCopyShareMenuKey,
                                value: _ShelfAppBarAction.copyShare,
                                enabled: shareCount > 0,
                                height: 64,
                                child: _ShelfMenuLabel(
                                  title: shareCount > 0
                                      ? '复制分享（当前列表 $shareCount 项）'
                                      : '复制分享（当前列表为空）',
                                  subtitle: '仅复制编号和标题，不联网、不预取、不批量添加',
                                ),
                              ),
                              if (_mode == _ShelfViewMode.all)
                                const PopupMenuItem<_ShelfAppBarAction>(
                                  key: shelfReadingListsMenuKey,
                                  value: _ShelfAppBarAction.openReadingLists,
                                  height: 64,
                                  child: _ShelfMenuLabel(
                                    title: '导入分享 / 收到的清单',
                                    subtitle: '仅本机解析与保存，不自动加入书架或收藏',
                                  ),
                                ),
                              const PopupMenuDivider(),
                              PopupMenuItem<_ShelfAppBarAction>(
                                key: shelfClearAllMarkersMenuKey,
                                value: _ShelfAppBarAction.clearAllMarkers,
                                enabled: hasClearableMarkers,
                                child: Text(
                                  widget.laterOnly
                                      ? (hasClearableMarkers
                                            ? '清空稍后再看（$clearCount）'
                                            : '清空稍后再看')
                                      : (hasClearableMarkers
                                            ? '清空全部本地标记（$clearCount）'
                                            : '清空全部本地标记'),
                                ),
                              ),
                              PopupMenuItem<_ShelfAppBarAction>(
                                value: _ShelfAppBarAction.aboutRules,
                                child: Text(_aboutTitle),
                              ),
                            ],
                      ),
                    ],
                  ),
          ),
        ),
        body: SkeletonContentSwitcher(
          child: _buildBody(context, reduceMotion: reduceMotion),
        ),
        bottomNavigationBar: AnimatedSwitcher(
          duration: reduceMotion
              ? Duration.zero
              : const Duration(milliseconds: 160),
          switchInCurve: Curves.easeOutCubic,
          switchOutCurve: Curves.easeInCubic,
          transitionBuilder: (child, animation) {
            if (reduceMotion) return child;
            return SizeTransition(
              sizeFactor: animation,
              axisAlignment: -1.0,
              child: FadeTransition(opacity: animation, child: child),
            );
          },
          child: _selectionMode
              ? _buildSelectionBottomBar(context, selectedItems)
              : const SizedBox.shrink(
                  key: ValueKey<String>('shelf_no_bottom_bar'),
                ),
        ),
      ),
    );
  }

  Widget _buildBody(BuildContext context, {required bool reduceMotion}) {
    if (_loading && _snapshot == null) {
      return const ShelfListSkeleton();
    }

    if (_loadError != null && _snapshot == null) {
      final theme = Theme.of(context);
      return Center(
        key: const ValueKey<String>('shelf_body_error'),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.error_outline,
                size: 48,
                color: theme.colorScheme.error,
              ),
              const SizedBox(height: 12),
              Text('$_screenTitle加载失败', style: theme.textTheme.titleMedium),
              const SizedBox(height: 6),
              Text(
                '本地存储尚未就绪或读取异常，请稍后重试。',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 16),
              FilledButton.tonal(
                onPressed: () => _load(forceReloadMarkers: true),
                child: const Text('重试'),
              ),
            ],
          ),
        ),
      );
    }

    final snapshot = _snapshot!;
    final mode = _mode;
    final baseItems = _baseItems;
    final availableFilters = _availableFilters;
    final filterCounts = _filterCounts;
    final tags = _tags;
    final visibleItems = _visibleItems;
    final useGroupedHistory = mode == _ShelfViewMode.historyOnly;
    final historyEntries = _historyEntries;
    final listItemCount = useGroupedHistory
        ? historyEntries.length
        : visibleItems.length;
    final trimmedSearchQuery = _searchQuery.trim();
    final isHistorySearchActive =
        mode == _ShelfViewMode.historyOnly && trimmedSearchQuery.isNotEmpty;
    final isFullDbSearchMatched =
        isHistorySearchActive &&
        _historySearchItems != null &&
        _historySearchActiveQuery == trimmedSearchQuery;
    final showLoadMore =
        (mode == _ShelfViewMode.all || mode == _ShelfViewMode.historyOnly) &&
        snapshot.hasMoreHistory &&
        !isHistorySearchActive;

    return Column(
      key: const ValueKey<String>('shelf_body_content'),
      children: [
        _LocalNoticeBanner(
          mode: mode,
          totalCount: baseItems.length,
          markerCount: snapshot.markers.length,
          selectionMode: _selectionMode,
          isFullDbSearch: isFullDbSearchMatched,
          onTapInfo: _showAboutDialog,
        ),
        if (snapshot.storageIssue != null)
          _StorageIssueBanner(
            issue: snapshot.storageIssue!,
            hasReadableMarkers: snapshot.markers.isNotEmpty,
          ),
        if (availableFilters.isNotEmpty)
          _FilterChipBar(
            filters: availableFilters,
            selectedFilter: _selectedFilter,
            counts: filterCounts,
            onSelected: (filter) {
              if (_selectedFilter == filter) return;
              setState(() {
                _selectedFilter = filter;
              });
            },
          ),
        if (tags.isNotEmpty)
          _TagChipBar(
            tags: tags,
            selectedTag: _selectedTag,
            onSelected: (tag) {
              setState(() {
                _selectedTag = _selectedTag == tag ? null : tag;
              });
            },
            onManageTags: tags.any((entry) => entry.isCustom)
                ? () => unawaited(_openGlobalTagManagerSheet())
                : null,
          ),
        const Divider(height: 1),
        Expanded(
          child: RefreshIndicator(
            onRefresh: () => _load(silent: true, forceReloadMarkers: true),
            child: visibleItems.isEmpty
                ? _buildEmptyView(
                    context,
                    hasAnyLocalItems: baseItems.isNotEmpty,
                  )
                : ListView.builder(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.only(bottom: 24),
                    itemCount: listItemCount + (showLoadMore ? 1 : 0),
                    itemBuilder: (context, index) {
                      if (index >= listItemCount) {
                        return Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 12,
                          ),
                          child: Center(
                            child: _loadMoreFailed
                                ? Wrap(
                                    alignment: WrapAlignment.center,
                                    crossAxisAlignment:
                                        WrapCrossAlignment.center,
                                    spacing: 8,
                                    children: [
                                      Text(
                                        '加载失败，已有历史仍保留',
                                        style: Theme.of(
                                          context,
                                        ).textTheme.bodySmall,
                                      ),
                                      OutlinedButton(
                                        key: shelfRetryHistoryButtonKey,
                                        onPressed: _loadingMore
                                            ? null
                                            : _retryHistoryPage,
                                        child: Text(
                                          _loadingMore ? '正在重试…' : '重试',
                                        ),
                                      ),
                                    ],
                                  )
                                : OutlinedButton(
                                    key: shelfLoadMoreHistoryButtonKey,
                                    onPressed: _loadingMore
                                        ? null
                                        : _loadMoreHistory,
                                    child: Text(
                                      _loadingMore ? '正在加载更多历史…' : '加载更多本地历史',
                                    ),
                                  ),
                          ),
                        );
                      }
                      final ShelfItem item;
                      if (useGroupedHistory) {
                        final entry = historyEntries[index];
                        switch (entry) {
                          case ShelfHistoryDateHeader():
                            return _HistoryDateSectionHeader(
                              key: ValueKey<String>(
                                'shelf_history_header_${entry.label}',
                              ),
                              label: entry.label,
                              count: entry.count,
                            );
                          case ShelfHistoryComicEntry():
                            item = entry.item;
                        }
                      } else {
                        item = visibleItems[index];
                      }
                      final isSelected =
                          _selectionMode && _selectedIds.contains(item.comicId);
                      return RepaintBoundary(
                        child: _ShelfItemCard(
                          key: ValueKey<int>(item.comicId),
                          item: item,
                          selectionMode: _selectionMode,
                          selected: isSelected,
                          reduceMotion: reduceMotion,
                          onTap: _selectionMode
                              ? () => _toggleItemSelection(item.comicId)
                              : () => unawaited(_openItem(item)),
                          onLongPress: _selectionMode
                              ? () => _toggleItemSelection(item.comicId)
                              : () => _enterSelectionMode(
                                  initialComicId: item.comicId,
                                ),
                          onToggleReadLater: () => _toggleReadLater(item),
                          onDeleteHistoryInline:
                              useGroupedHistory && item.hasViewRecord
                              ? () =>
                                    unawaited(_deleteSingleHistoryInline(item))
                              : null,
                          onEditTags: () => _editTags(item),
                          onEditNote: () => _editNote(item),
                          onResume: useGroupedHistory
                              ? () => unawaited(_resumeItem(item))
                              : null,
                          resuming:
                              useGroupedHistory &&
                              _resumingComicId == item.comicId,
                          coverHydrator: widget._coverHydratorForTest,
                          enableRemoteCoverHydration:
                              widget._repositoryForTest == null ||
                              widget._coverHydratorForTest != null,
                          onCoverHydrated:
                              item.isReadLater &&
                                  widget._repositoryForTest == null
                              ? (hydratedUrl) {
                                  unawaited(
                                    labShelfLaterController
                                        .updateCoverSnapshot(
                                          item.comicId,
                                          hydratedUrl,
                                        )
                                        .then((markers) {
                                          if (mounted) {
                                            _applyMarkers(markers);
                                          }
                                        })
                                        .catchError((_) {}),
                                  );
                                }
                              : null,
                          onActionSelected: (action) {
                            switch (action) {
                              case _ShelfCardAction.toggleReadLater:
                                unawaited(_toggleReadLater(item));
                              case _ShelfCardAction.editTags:
                                unawaited(_editTags(item));
                              case _ShelfCardAction.editNote:
                                unawaited(_editNote(item));
                              case _ShelfCardAction.inspectBasis:
                                _showBasisDialog(item);
                              case _ShelfCardAction.openOfflineDetail:
                                unawaited(_openItem(item, forceOnline: false));
                              case _ShelfCardAction.openOnlineDetail:
                                unawaited(_openItem(item, forceOnline: true));
                              case _ShelfCardAction.deleteHistory:
                                unawaited(_deleteSingleHistory(item));
                              case _ShelfCardAction.deleteMarker:
                                unawaited(_deleteSingleMarker(item));
                            }
                          },
                        ),
                      );
                    },
                  ),
          ),
        ),
      ],
    );
  }

  Widget _buildEmptyView(
    BuildContext context, {
    required bool hasAnyLocalItems,
  }) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final mode = _mode;
    final hasActiveFilters =
        (mode != _ShelfViewMode.laterOnly &&
            _selectedFilter != ShelfFilter.all) ||
        _selectedTag != null ||
        _searchQuery.trim().isNotEmpty;

    final String title;
    final String description;
    final IconData icon;

    if (mode == _ShelfViewMode.laterOnly && !hasAnyLocalItems) {
      icon = Icons.bookmark_border;
      title = '暂无「稍后再看」作品';
      description = '在更新、排行等列表长按作品卡片，或在详情页点击稍后再看按钮，即可添加到这里。清除历史记录不会误删已保存作品。';
    } else if (mode == _ShelfViewMode.historyOnly && !hasAnyLocalItems) {
      icon = Icons.history;
      title = '暂无阅读历史';
      description = '实际阅读过的作品会按最近阅读顺序显示在这里，支持按阅读进度筛选与本地标签整理；未阅读的本地下载或稍后再看不会混入。';
    } else if (mode == _ShelfViewMode.collectionOnly && !hasAnyLocalItems) {
      icon = Icons.label_outline;
      title = '暂无标签整理条目';
      description =
          '本地下载、稍后再看与已添加自定义标签的作品会集中显示在这里；阅读历史中的作品也可先添加标签后再来按标签筛选，与官网收藏完全独立。';
    } else if (!hasAnyLocalItems) {
      icon = Icons.collections_bookmark_outlined;
      title = '暂无本地数据';
      description = '阅读历史、本地下载和手动标记会按需汇总在这里，与官网收藏完全独立，不会自动联网。';
    } else if (_searchQuery.trim().isNotEmpty || _selectedTag != null) {
      icon = Icons.filter_alt_off_outlined;
      title = '没有符合筛选条件的条目';
      description = mode == _ShelfViewMode.laterOnly
          ? '可清除关键词或取消标签筛选后重试。'
          : '可清除关键词、取消标签筛选或切换回「全部」查看。';
    } else {
      icon = Icons.inbox_outlined;
      switch (_selectedFilter) {
        case ShelfFilter.readLater:
          title = '暂无「稍后再看」条目';
          description = '在「全部」中点击条目右侧书签按钮，或在列表长按作品卡片，即可加入稍后再看。';
        case ShelfFilter.recent:
          title = '暂无最近阅读记录';
          description = '实际阅读作品后，本地历史记录会按时间顺序显示在这里。';
        case ShelfFilter.downloadedUnread:
          title = '暂无「已下载未读」条目';
          description = '仅包含已完成本地下载且无任何本地浏览或阅读记录的作品。';
        case ShelfFilter.reading:
          title = '暂无「阅读中」条目';
          description = '仅对存在明确翻页进度（超过第 1 页）且未达已知末页的作品判定为阅读中。';
        case ShelfFilter.finished:
          title = '暂无可确认「已读完」的条目';
          description = '仅对已知总页数（如本地下载）且读至末页的作品判定为已读完；未知总页数时不猜测。';
        case ShelfFilter.downloaded:
          title = '暂无本地下载条目';
          description = '在作品详情页下载后，可在此离线整理与跳转阅读。';
        case ShelfFilter.unknown:
          title = '暂无「进度未知」条目';
          description = '仅浏览详情、停在第 1 页、下载未完成或仅存本地标记的作品会归类于此。';
        case ShelfFilter.all:
          title = '暂无本地数据';
          description = '实际阅读或下载作品后，可在此查看本地数据。';
      }
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        return SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: constraints.maxHeight),
            child: Center(
              key: shelfEmptyStateKey,
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      icon,
                      size: 52,
                      color: colorScheme.onSurfaceVariant.withAlpha(160),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      title,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.titleMedium,
                    ),
                    const SizedBox(height: 6),
                    Text(
                      description,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 16),
                    if (hasActiveFilters)
                      FilledButton.tonal(
                        key: shelfResetFiltersButtonKey,
                        onPressed: _resetFilters,
                        child: const Text('重置筛选'),
                      )
                    else
                      OutlinedButton.icon(
                        onPressed: () =>
                            _load(silent: true, forceReloadMarkers: true),
                        icon: const Icon(Icons.refresh, size: 18),
                        label: const Text('刷新本地数据'),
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

class _ShelfMenuLabel extends StatelessWidget {
  final String title;
  final String subtitle;

  const _ShelfMenuLabel({required this.title, required this.subtitle});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurface.withValues(alpha: 0.72);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title),
        const SizedBox(height: 2),
        Text(
          subtitle,
          style: theme.textTheme.bodySmall?.copyWith(color: muted),
        ),
      ],
    );
  }
}

class _StorageIssueBanner extends StatelessWidget {
  final ShelfMarkerStorageException issue;
  final bool hasReadableMarkers;

  const _StorageIssueBanner({
    required this.issue,
    required this.hasReadableMarkers,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final detailText = hasReadableMarkers
        ? '已仅只读展示可识别条目，暂停写入且不会自动清空原数据。'
        : '为避免覆盖丢失，已暂停写入且不会自动清空原数据。';
    return Material(
      key: shelfStorageIssueBannerKey,
      color: colorScheme.errorContainer.withAlpha(140),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Icon(
                Icons.warning_amber_rounded,
                size: 18,
                color: colorScheme.error,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    issue.bannerTitle,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: colorScheme.onErrorContainer,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    detailText,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.onErrorContainer,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _LocalNoticeBanner extends StatelessWidget {
  final _ShelfViewMode mode;
  final int totalCount;
  final int markerCount;
  final bool selectionMode;
  final bool isFullDbSearch;
  final VoidCallback onTapInfo;

  const _LocalNoticeBanner({
    required this.mode,
    required this.totalCount,
    required this.markerCount,
    this.selectionMode = false,
    this.isFullDbSearch = false,
    required this.onTapInfo,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final String bannerText;
    if (selectionMode) {
      bannerText = '仅操作本地记录，不影响官网收藏';
    } else if (isFullDbSearch && mode == _ShelfViewMode.historyOnly) {
      bannerText = '全库匹配 $totalCount 条历史记录，独立于官网收藏';
    } else {
      switch (mode) {
        case _ShelfViewMode.laterOnly:
          bannerText = '仅管理本机稍后再看（$totalCount 条），按加入时间倒序，独立于官网收藏';
        case _ShelfViewMode.historyOnly:
          bannerText = '本机阅读历史（$totalCount 条），支持进度筛选与标签整理，独立于官网收藏';
        case _ShelfViewMode.collectionOnly:
          bannerText = '本机标签整理（$totalCount 条 / $markerCount 处标记），独立于官网收藏';
        case _ShelfViewMode.all:
          bannerText =
              '仅管理本机历史、下载与标记（$totalCount 条 / $markerCount 处标记），独立于官网收藏';
      }
    }
    return Material(
      color: colorScheme.surfaceContainerLow,
      child: InkWell(
        onTap: onTapInfo,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          child: Row(
            children: [
              Icon(
                Icons.offline_pin_outlined,
                size: 16,
                color: colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  bannerText,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              const SizedBox(width: 4),
              Icon(
                Icons.info_outline,
                size: 16,
                color: colorScheme.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FilterChipBar extends StatelessWidget {
  final List<ShelfFilter> filters;
  final ShelfFilter selectedFilter;
  final Map<ShelfFilter, int> counts;
  final ValueChanged<ShelfFilter> onSelected;

  const _FilterChipBar({
    required this.filters,
    required this.selectedFilter,
    required this.counts,
    required this.onSelected,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Row(
          children: [
            for (var i = 0; i < filters.length; i++) ...[
              if (i > 0) const SizedBox(width: 8),
              ChoiceChip(
                key: ValueKey<String>('shelf_filter_${filters[i].name}'),
                label: Text('${filters[i].label} (${counts[filters[i]] ?? 0})'),
                selected: filters[i] == selectedFilter,
                visualDensity: VisualDensity.compact,
                onSelected: (_) => onSelected(filters[i]),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _TagChipBar extends StatelessWidget {
  final List<({String tag, bool isCustom, int count})> tags;
  final String? selectedTag;
  final ValueChanged<String> onSelected;
  final VoidCallback? onManageTags;

  const _TagChipBar({
    required this.tags,
    required this.selectedTag,
    required this.onSelected,
    this.onManageTags,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return SizedBox(
      width: double.infinity,
      child: Row(
        children: [
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: EdgeInsets.fromLTRB(
                12,
                0,
                onManageTags != null ? 4 : 12,
                6,
              ),
              child: Row(
                children: [
                  for (var i = 0; i < tags.length; i++) ...[
                    if (i > 0) const SizedBox(width: 6),
                    Builder(
                      builder: (context) {
                        final entry = tags[i];
                        final selected =
                            selectedTag != null &&
                            selectedTag!.toLowerCase() ==
                                entry.tag.toLowerCase();
                        return FilterChip(
                          key: ValueKey<String>('shelf_tag_${entry.tag}'),
                          label: Text(
                            entry.isCustom
                                ? '#${entry.tag} (${entry.count})'
                                : '${entry.tag} (${entry.count})',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: selected
                                  ? colorScheme.onSecondaryContainer
                                  : (entry.isCustom
                                        ? colorScheme.primary
                                        : colorScheme.onSurfaceVariant),
                            ),
                          ),
                          selected: selected,
                          showCheckmark: false,
                          visualDensity: VisualDensity.compact,
                          materialTapTargetSize:
                              MaterialTapTargetSize.shrinkWrap,
                          onSelected: (_) => onSelected(entry.tag),
                        );
                      },
                    ),
                  ],
                ],
              ),
            ),
          ),
          if (onManageTags != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 0, 12, 6),
              child: FilledButton.tonal(
                key: shelfManageTagsButtonKey,
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  minimumSize: const Size(0, 32),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: onManageTags,
                child: const Text('管理标签'),
              ),
            ),
        ],
      ),
    );
  }
}

class _GlobalTagManagerSheet extends StatefulWidget {
  final List<({String tag, int count})> Function() loadTags;
  final Future<bool> Function(String oldTag, String newTag) onRenameTag;
  final Future<bool> Function(String sourceTag, String targetTag) onMergeTag;
  final Future<bool> Function(String tag) onDeleteTag;

  const _GlobalTagManagerSheet({
    required this.loadTags,
    required this.onRenameTag,
    required this.onMergeTag,
    required this.onDeleteTag,
  });

  @override
  State<_GlobalTagManagerSheet> createState() => _GlobalTagManagerSheetState();
}

class _GlobalTagManagerSheetState extends State<_GlobalTagManagerSheet> {
  bool _busy = false;

  Future<void> _promptRename(String tag) async {
    if (_busy) return;
    final nextName = await showDialog<String>(
      context: context,
      builder: (dialogContext) => _RenameTagDialog(initialTag: tag),
    );
    if (nextName == null || !mounted) return;
    setState(() {
      _busy = true;
    });
    try {
      await widget.onRenameTag(tag, nextName);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
        });
      }
    }
  }

  Future<void> _promptMerge(
    String sourceTag,
    List<({String tag, int count})> allTags,
  ) async {
    if (_busy) return;
    final targets = allTags
        .where((entry) => entry.tag.toLowerCase() != sourceTag.toLowerCase())
        .toList(growable: false);
    if (targets.isEmpty) return;

    final targetTag = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('将「#$sourceTag」合并到'),
        content: SizedBox(
          width: double.maxFinite,
          child: ListView.separated(
            shrinkWrap: true,
            itemCount: targets.length,
            separatorBuilder: (_, _) => const Divider(height: 1),
            itemBuilder: (_, index) {
              final target = targets[index];
              return ListTile(
                dense: true,
                title: Text('#${target.tag}'),
                subtitle: Text('${target.count} 部作品'),
                onTap: () => Navigator.of(dialogContext).pop(target.tag),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
        ],
      ),
    );
    if (targetTag == null || !mounted) return;
    setState(() {
      _busy = true;
    });
    try {
      await widget.onMergeTag(sourceTag, targetTag);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
        });
      }
    }
  }

  Future<void> _promptDelete(String tag, int count) async {
    if (_busy) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('全局删除标签？'),
        content: Text(
          '确定从全部 $count 部作品中删除标签「#$tag」吗？\n\n仅移除此标签，保留其他标签和稍后再看状态。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: shelfManageTagConfirmDeleteKey,
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('确认删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _busy = true;
    });
    try {
      await widget.onDeleteTag(tag);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final tags = widget.loadTags();
    final maxHeight = MediaQuery.sizeOf(context).height * 0.72;

    return Material(
      key: shelfManageTagsSheetKey,
      color: colorScheme.surfaceContainerLowest,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 36,
                height: 4,
                margin: const EdgeInsets.only(bottom: 12),
                decoration: BoxDecoration(
                  color: colorScheme.outlineVariant,
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '管理标签',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              if (tags.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 28),
                  child: Text(
                    '暂无自定义标签',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                )
              else
                Flexible(
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: tags.length,
                    separatorBuilder: (_, _) => Divider(
                      height: 1,
                      color: colorScheme.outlineVariant.withValues(alpha: 0.4),
                    ),
                    itemBuilder: (context, index) {
                      final entry = tags[index];
                      final canMerge = tags.length > 1;
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '#${entry.tag}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.titleSmall?.copyWith(
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    '${entry.count} 部作品',
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            IconButton(
                              key: shelfManageTagRenameKey(entry.tag),
                              tooltip: '重命名标签',
                              onPressed: _busy
                                  ? null
                                  : () => unawaited(_promptRename(entry.tag)),
                              icon: const Icon(Icons.edit_outlined, size: 20),
                            ),
                            IconButton(
                              key: shelfManageTagMergeKey(entry.tag),
                              tooltip: '合并标签',
                              onPressed: (_busy || !canMerge)
                                  ? null
                                  : () => unawaited(
                                      _promptMerge(entry.tag, tags),
                                    ),
                              icon: const Icon(Icons.call_merge, size: 20),
                            ),
                            IconButton(
                              key: shelfManageTagDeleteKey(entry.tag),
                              tooltip: '删除标签',
                              onPressed: _busy
                                  ? null
                                  : () => unawaited(
                                      _promptDelete(entry.tag, entry.count),
                                    ),
                              icon: Icon(
                                Icons.delete_outline,
                                size: 20,
                                color: colorScheme.error,
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RenameTagDialog extends StatefulWidget {
  final String initialTag;

  const _RenameTagDialog({required this.initialTag});

  @override
  State<_RenameTagDialog> createState() => _RenameTagDialogState();
}

class _RenameTagDialogState extends State<_RenameTagDialog> {
  late final TextEditingController _controller;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialTag);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('重命名标签'),
      content: TextField(
        controller: _controller,
        autofocus: true,
        maxLength: maxShelfTagLength,
        decoration: InputDecoration(
          labelText: '新标签名称',
          hintText: '输入新标签名',
          errorText: _errorText,
          border: const OutlineInputBorder(),
          isDense: true,
        ),
        onChanged: (_) {
          if (_errorText != null) {
            setState(() {
              _errorText = null;
            });
          }
        },
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () {
            final normalized = normalizeShelfTag(_controller.text);
            if (normalized == null) {
              setState(() {
                _errorText = '标签名称不能为空';
              });
              return;
            }
            Navigator.of(context).pop(normalized);
          },
          child: const Text('保存'),
        ),
      ],
    );
  }
}

class _HistoryDateSectionHeader extends StatelessWidget {
  final String label;
  final int count;

  const _HistoryDateSectionHeader({
    super.key,
    required this.label,
    required this.count,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isNarrow = MediaQuery.sizeOf(context).width < 380;
    return Semantics(
      header: true,
      child: Container(
        width: double.infinity,
        color: colorScheme.surfaceContainerLow,
        padding: EdgeInsets.symmetric(
          horizontal: isNarrow ? 12 : 16,
          vertical: 8,
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: colorScheme.onSurface,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '$count 部',
              maxLines: 1,
              softWrap: false,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ShelfItemCard extends StatelessWidget {
  final ShelfItem item;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final VoidCallback onToggleReadLater;
  final VoidCallback? onDeleteHistoryInline;
  final VoidCallback onEditTags;
  final VoidCallback onEditNote;
  final VoidCallback? onResume;
  final bool resuming;
  final bool selectionMode;
  final bool selected;
  final bool reduceMotion;
  final UnifiedCoverHydrator? coverHydrator;
  final bool enableRemoteCoverHydration;
  final ValueChanged<String>? onCoverHydrated;
  final ValueChanged<_ShelfCardAction> onActionSelected;

  const _ShelfItemCard({
    super.key,
    required this.item,
    required this.onTap,
    this.onLongPress,
    required this.onToggleReadLater,
    this.onDeleteHistoryInline,
    required this.onEditTags,
    required this.onEditNote,
    this.onResume,
    this.resuming = false,
    this.selectionMode = false,
    this.selected = false,
    this.reduceMotion = false,
    this.coverHydrator,
    this.enableRemoteCoverHydration = true,
    this.onCoverHydrated,
    required this.onActionSelected,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isNarrow = MediaQuery.sizeOf(context).width < 380;
    final thumbWidth = isNarrow ? 58.0 : 68.0;
    final thumbHeight = isNarrow ? 78.0 : 90.0;

    final readingColors = _readingBadgeColors(theme, item.readingState);
    final sourceLabel = _sourceLabel(item);
    final timeSuffix = item.viewedAtMs != null
        ? ' · ${_formatTimestamp(item.viewedAtMs!)}'
        : '';
    final selectionTint = selected
        ? colorScheme.primaryContainer.withValues(alpha: 0.35)
        : Colors.transparent;

    return InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      child: AnimatedContainer(
        duration: reduceMotion
            ? Duration.zero
            : const Duration(milliseconds: 140),
        padding: EdgeInsets.symmetric(
          horizontal: selectionMode ? 4 : (isNarrow ? 10 : 12),
          vertical: 10,
        ),
        decoration: BoxDecoration(
          color: selectionTint,
          border: Border(
            bottom: BorderSide(color: theme.dividerColor.withAlpha(140)),
          ),
        ),
        child: Row(
          crossAxisAlignment: selectionMode
              ? CrossAxisAlignment.center
              : CrossAxisAlignment.start,
          children: [
            if (selectionMode)
              SizedBox(
                key: ValueKey<String>('shelf_select_checkbox_${item.comicId}'),
                width: 48,
                height: 48,
                child: Checkbox(
                  value: selected,
                  materialTapTargetSize: MaterialTapTargetSize.padded,
                  onChanged: (_) => onTap(),
                ),
              ),
            _OfflineCoverThumbnail(
              item: item,
              width: thumbWidth,
              height: thumbHeight,
              hydrator: coverHydrator,
              enableRemoteHydration: enableRemoteCoverHydration,
              onCoverHydrated: onCoverHydrated,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Padding(
                padding: EdgeInsets.only(right: selectionMode ? 8 : 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: CcText(
                            item.displayTitle,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (!selectionMode) ...[
                          const SizedBox(width: 2),
                          _CompactIconButton(
                            key: ValueKey<String>(
                              'shelf_read_later_${item.comicId}',
                            ),
                            tooltip: item.isReadLater ? '移出稍后再看' : '加入稍后再看',
                            icon: item.isReadLater
                                ? Icons.bookmark
                                : Icons.bookmark_border,
                            color: item.isReadLater
                                ? colorScheme.primary
                                : colorScheme.onSurfaceVariant,
                            onPressed: onToggleReadLater,
                          ),
                          if (onDeleteHistoryInline != null)
                            _CompactIconButton(
                              key: ValueKey<String>(
                                'shelf_delete_history_${item.comicId}',
                              ),
                              tooltip: '删除此条历史记录',
                              icon: Icons.delete_outline,
                              color: colorScheme.onSurfaceVariant,
                              onPressed: onDeleteHistoryInline!,
                            ),
                          PopupMenuButton<_ShelfCardAction>(
                            key: ValueKey<String>('shelf_menu_${item.comicId}'),
                            tooltip: '条目操作',
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(
                              minWidth: 44,
                              minHeight: 44,
                            ),
                            style: IconButton.styleFrom(
                              minimumSize: const Size(44, 44),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            iconSize: 20,
                            onSelected: onActionSelected,
                            itemBuilder: (menuContext) =>
                                <PopupMenuEntry<_ShelfCardAction>>[
                                  PopupMenuItem<_ShelfCardAction>(
                                    value: _ShelfCardAction.toggleReadLater,
                                    child: Text(
                                      item.isReadLater ? '移出稍后再看' : '加入稍后再看',
                                    ),
                                  ),
                                  const PopupMenuItem<_ShelfCardAction>(
                                    value: _ShelfCardAction.editTags,
                                    child: Text('编辑自定义标签'),
                                  ),
                                  PopupMenuItem<_ShelfCardAction>(
                                    key: ValueKey<String>(
                                      'shelf_menu_edit_note_${item.comicId}',
                                    ),
                                    value: _ShelfCardAction.editNote,
                                    child: Text(
                                      item.hasNote ? '编辑本地备注' : '添加本地备注',
                                    ),
                                  ),
                                  const PopupMenuItem<_ShelfCardAction>(
                                    value: _ShelfCardAction.inspectBasis,
                                    child: Text('查看分类依据'),
                                  ),
                                  if (item.canOpenOfflineDetail)
                                    const PopupMenuItem<_ShelfCardAction>(
                                      value: _ShelfCardAction.openOfflineDetail,
                                      child: Text('打开离线详情'),
                                    ),
                                  const PopupMenuItem<_ShelfCardAction>(
                                    value: _ShelfCardAction.openOnlineDetail,
                                    child: Text('打开在线详情'),
                                  ),
                                  if (item.hasViewRecord || item.hasLocalMarker)
                                    const PopupMenuDivider(),
                                  if (item.hasViewRecord)
                                    PopupMenuItem<_ShelfCardAction>(
                                      value: _ShelfCardAction.deleteHistory,
                                      child: Text(
                                        '删除此条历史记录',
                                        style: TextStyle(
                                          color: Theme.of(
                                            menuContext,
                                          ).colorScheme.error,
                                        ),
                                      ),
                                    ),
                                  if (item.hasLocalMarker)
                                    PopupMenuItem<_ShelfCardAction>(
                                      value: _ShelfCardAction.deleteMarker,
                                      child: Text(
                                        '删除本地标记',
                                        style: TextStyle(
                                          color: Theme.of(
                                            menuContext,
                                          ).colorScheme.error,
                                        ),
                                      ),
                                    ),
                                ],
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        _StatusBadge(
                          label: item.readingState.label,
                          background: readingColors.background,
                          foreground: readingColors.foreground,
                        ),
                        _StatusBadge(
                          label: sourceLabel,
                          background: colorScheme.surfaceContainerHighest,
                          foreground: colorScheme.onSurfaceVariant,
                        ),
                        if (item.isReadLater)
                          _StatusBadge(
                            label: '稍后再看',
                            background: colorScheme.tertiaryContainer,
                            foreground: colorScheme.onTertiaryContainer,
                          ),
                        if (item.hasNote)
                          Tooltip(
                            message: item.note,
                            child: InkWell(
                              key: ValueKey<String>(
                                'shelf_note_badge_${item.comicId}',
                              ),
                              borderRadius: BorderRadius.circular(4),
                              onTap: selectionMode ? null : onEditNote,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: colorScheme.primaryContainer,
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.sticky_note_2_outlined,
                                      size: 11,
                                      color: colorScheme.onPrimaryContainer,
                                    ),
                                    const SizedBox(width: 3),
                                    Text(
                                      '备注',
                                      style: theme.textTheme.labelSmall
                                          ?.copyWith(
                                            fontSize: 11,
                                            height: 1.15,
                                            fontWeight: FontWeight.w600,
                                            color:
                                                colorScheme.onPrimaryContainer,
                                          ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 5),
                    Text(
                      '${item.classificationBasis}$timeSuffix',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                    if (item.customTags.isNotEmpty ||
                        item.downloadTags.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          for (final tag in item.customTags)
                            _TagPill(label: '#$tag', isCustom: true),
                          for (final tag in item.downloadTags.take(3))
                            _TagPill(label: tag, isCustom: false),
                          if (item.downloadTags.length > 3)
                            Text(
                              '+${item.downloadTags.length - 3}',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                        ],
                      ),
                    ],
                    if (!selectionMode) ...[
                      const SizedBox(height: 4),
                      if (onResume != null)
                        SizedBox(
                          width: double.infinity,
                          child: Wrap(
                            alignment: WrapAlignment.spaceBetween,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            spacing: 8,
                            runSpacing: 4,
                            children: [
                              InkWell(
                                key: ValueKey<String>(
                                  'shelf_edit_tags_${item.comicId}',
                                ),
                                borderRadius: BorderRadius.circular(4),
                                onTap: onEditTags,
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 2,
                                    vertical: 4,
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.label_outline,
                                        size: 14,
                                        color: colorScheme.primary,
                                      ),
                                      const SizedBox(width: 4),
                                      Text(
                                        item.customTags.isEmpty
                                            ? '添加标签'
                                            : '编辑标签',
                                        style: theme.textTheme.labelSmall
                                            ?.copyWith(
                                              color: colorScheme.primary,
                                            ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: resuming ? () {} : null,
                                child: FilledButton.tonal(
                                  key: ValueKey<String>(
                                    'shelf_history_resume_${item.comicId}',
                                  ),
                                  onPressed: resuming ? null : onResume,
                                  style: FilledButton.styleFrom(
                                    backgroundColor:
                                        colorScheme.primaryContainer,
                                    foregroundColor:
                                        colorScheme.onPrimaryContainer,
                                    disabledBackgroundColor: colorScheme
                                        .primaryContainer
                                        .withAlpha(180),
                                    disabledForegroundColor:
                                        colorScheme.onPrimaryContainer,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 6,
                                    ),
                                    minimumSize: const Size(0, 34),
                                    tapTargetSize: MaterialTapTargetSize.padded,
                                    shape: const StadiumBorder(),
                                    textStyle: theme.textTheme.labelMedium
                                        ?.copyWith(fontWeight: FontWeight.w600),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      if (resuming)
                                        SizedBox(
                                          width: 14,
                                          height: 14,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                            color:
                                                colorScheme.onPrimaryContainer,
                                          ),
                                        )
                                      else
                                        const Icon(
                                          Icons.play_arrow_rounded,
                                          size: 16,
                                        ),
                                      const SizedBox(width: 4),
                                      const Text('续读'),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                        )
                      else
                        Align(
                          alignment: Alignment.centerLeft,
                          child: InkWell(
                            key: ValueKey<String>(
                              'shelf_edit_tags_${item.comicId}',
                            ),
                            borderRadius: BorderRadius.circular(4),
                            onTap: onEditTags,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 2,
                                vertical: 2,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.label_outline,
                                    size: 14,
                                    color: colorScheme.primary,
                                  ),
                                  const SizedBox(width: 4),
                                  Text(
                                    item.customTags.isEmpty ? '添加标签' : '编辑标签',
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: colorScheme.primary,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _sourceLabel(ShelfItem item) {
    if (item.hasDownload) {
      return item.downloadState.label;
    }
    if (item.hasViewRecord) {
      return '本地历史';
    }
    return '仅本地标记';
  }

  ({Color background, Color foreground}) _readingBadgeColors(
    ThemeData theme,
    ShelfReadingState state,
  ) {
    final colorScheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    switch (state) {
      case ShelfReadingState.finished:
        return (
          background: isDark
              ? const Color(0xFF1B3B28)
              : const Color(0xFFDFF3E4),
          foreground: isDark
              ? const Color(0xFF8BE2A6)
              : const Color(0xFF155D2B),
        );
      case ShelfReadingState.reading:
        return (
          background: colorScheme.primaryContainer,
          foreground: colorScheme.onPrimaryContainer,
        );
      case ShelfReadingState.unread:
        return (
          background: colorScheme.secondaryContainer,
          foreground: colorScheme.onSecondaryContainer,
        );
      case ShelfReadingState.unknown:
        return (
          background: colorScheme.surfaceContainerHighest,
          foreground: colorScheme.onSurfaceVariant,
        );
    }
  }
}

/// Unified cover renderer for [ShelfScreen]: prefers local downloaded cover
/// files (`Image.file`) when available, otherwise loads normalized online
/// covers via [UnifiedComicCover] with bounded lazy hydration by comic ID.
class _OfflineCoverThumbnail extends StatelessWidget {
  final ShelfItem item;
  final double width;
  final double height;
  final UnifiedCoverHydrator? hydrator;
  final bool enableRemoteHydration;
  final ValueChanged<String>? onCoverHydrated;

  const _OfflineCoverThumbnail({
    required this.item,
    required this.width,
    required this.height,
    this.hydrator,
    this.enableRemoteHydration = true,
    this.onCoverHydrated,
  });

  @override
  Widget build(BuildContext context) {
    final IconData placeholderIcon;
    if (item.hasDownload) {
      placeholderIcon = Icons.download_done_outlined;
    } else if (item.hasViewRecord) {
      placeholderIcon = Icons.menu_book_outlined;
    } else {
      placeholderIcon = Icons.bookmark_border;
    }
    return UnifiedComicCover(
      comicId: item.comicId,
      coverUrl: item.coverUrl,
      localCoverPath: item.hasLocalCover ? item.localCoverPath : '',
      width: width,
      height: height,
      placeholderIcon: placeholderIcon,
      placeholderIconSize: 24,
      enableLocalDbLookup: false,
      enableRemoteHydration: enableRemoteHydration,
      hydrator: hydrator,
      onCoverHydrated: onCoverHydrated,
    );
  }
}

class _CompactIconButton extends StatelessWidget {
  final String tooltip;
  final IconData icon;
  final Color color;
  final VoidCallback onPressed;

  const _CompactIconButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.color,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      icon: Icon(icon, size: 20, color: color),
      onPressed: onPressed,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
      style: IconButton.styleFrom(
        minimumSize: const Size(44, 44),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
    );
  }
}

class _StatusBadge extends StatelessWidget {
  final String label;
  final Color background;
  final Color foreground;

  const _StatusBadge({
    required this.label,
    required this.background,
    required this.foreground,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          color: foreground,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class _TagPill extends StatelessWidget {
  final String label;
  final bool isCustom;

  const _TagPill({required this.label, required this.isCustom});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: isCustom
            ? colorScheme.primaryContainer.withAlpha(120)
            : colorScheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(10),
        border: isCustom
            ? Border.all(color: colorScheme.primary.withAlpha(90), width: 0.8)
            : null,
      ),
      child: Text(
        label,
        style: theme.textTheme.labelSmall?.copyWith(
          color: isCustom
              ? colorScheme.onPrimaryContainer
              : colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

class _BasisRow extends StatelessWidget {
  final String label;
  final String value;

  const _BasisRow({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 76,
            child: Text(
              label,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Expanded(child: Text(value, style: theme.textTheme.bodySmall)),
        ],
      ),
    );
  }
}

class _EditTagsDialog extends StatefulWidget {
  final String title;
  final List<String> initialTags;
  final List<String> suggestedTags;

  const _EditTagsDialog({
    required this.title,
    required this.initialTags,
    required this.suggestedTags,
  });

  @override
  State<_EditTagsDialog> createState() => _EditTagsDialogState();
}

class _EditTagsDialogState extends State<_EditTagsDialog> {
  final TextEditingController _inputController = TextEditingController();
  late List<String> _tags;

  @override
  void initState() {
    super.initState();
    _tags = List<String>.of(widget.initialTags);
  }

  @override
  void dispose() {
    _inputController.dispose();
    super.dispose();
  }

  void _addFromInput() {
    final parsed = parseShelfTagInput(_inputController.text);
    if (parsed.isEmpty) return;
    setState(() {
      _tags = List<String>.of(
        normalizeShelfTags(<String>[..._tags, ...parsed]),
      );
      _inputController.clear();
    });
  }

  void _toggleSuggested(String tag) {
    final lower = tag.toLowerCase();
    final existingIdx = _tags.indexWhere((t) => t.toLowerCase() == lower);
    setState(() {
      if (existingIdx >= 0) {
        _tags.removeAt(existingIdx);
      } else {
        _tags = List<String>.of(normalizeShelfTags(<String>[..._tags, tag]));
      }
    });
  }

  void _save() {
    final pending = parseShelfTagInput(_inputController.text);
    final merged = normalizeShelfTags(<String>[..._tags, ...pending]);
    Navigator.of(context).pop(merged);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final availableSuggestions = widget.suggestedTags
        .where((s) => !_tags.any((t) => t.toLowerCase() == s.toLowerCase()))
        .take(12)
        .toList(growable: false);

    return AlertDialog(
      title: const Text('编辑自定义标签'),
      content: SizedBox(
        width: 360,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                widget.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const Key('LAB_SHELF_TAG_INPUT'),
                      controller: _inputController,
                      decoration: const InputDecoration(
                        hintText: '输入标签（可用逗号分隔）',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                      textInputAction: TextInputAction.done,
                      onSubmitted: (_) => _addFromInput(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.tonal(
                    key: const Key('LAB_SHELF_TAG_ADD_BUTTON'),
                    onPressed: _addFromInput,
                    child: const Text('添加'),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (_tags.isEmpty)
                Text(
                  '尚未添加自定义标签',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                )
              else
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final tag in _tags)
                      InputChip(
                        label: Text('#$tag'),
                        visualDensity: VisualDensity.compact,
                        onDeleted: () {
                          setState(() {
                            _tags.remove(tag);
                          });
                        },
                      ),
                  ],
                ),
              if (availableSuggestions.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(
                  '已有本地标签',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final suggestion in availableSuggestions)
                      ActionChip(
                        label: Text('+$suggestion'),
                        visualDensity: VisualDensity.compact,
                        onPressed: () => _toggleSuggested(suggestion),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        if (_tags.isNotEmpty)
          TextButton(
            onPressed: () {
              setState(() {
                _tags.clear();
              });
            },
            child: const Text('清空'),
          ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const Key('LAB_SHELF_TAG_SAVE_BUTTON'),
          onPressed: _save,
          child: const Text('保存'),
        ),
      ],
    );
  }
}

class _BottomActionButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool enabled;
  final bool destructive;
  final VoidCallback onPressed;

  const _BottomActionButton({
    super.key,
    required this.icon,
    required this.label,
    required this.enabled,
    this.destructive = false,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final foreground = !enabled
        ? colorScheme.onSurface.withValues(alpha: 0.38)
        : (destructive ? colorScheme.error : colorScheme.onSurfaceVariant);

    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: enabled ? onPressed : null,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 48, minHeight: 52),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 22, color: foreground),
              const SizedBox(height: 2),
              Text(
                label,
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: foreground,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BatchEditTagsDialog extends StatefulWidget {
  final int selectedCount;
  final List<({String display, int count})> existingTags;
  final List<String> suggestedTags;

  const _BatchEditTagsDialog({
    required this.selectedCount,
    required this.existingTags,
    required this.suggestedTags,
  });

  @override
  State<_BatchEditTagsDialog> createState() => _BatchEditTagsDialogState();
}

class _BatchEditTagsDialogState extends State<_BatchEditTagsDialog> {
  final TextEditingController _inputController = TextEditingController();
  final List<String> _tagsToAdd = <String>[];
  final Set<String> _removeKeys = <String>{};

  @override
  void dispose() {
    _inputController.dispose();
    super.dispose();
  }

  void _addFromInput() {
    final parsed = parseShelfTagInput(_inputController.text);
    if (parsed.isEmpty) return;
    setState(() {
      for (final tag in parsed) {
        final key = tag.toLowerCase();
        _removeKeys.remove(key);
        if (!_tagsToAdd.any((t) => t.toLowerCase() == key)) {
          _tagsToAdd.add(tag);
        }
      }
      _inputController.clear();
    });
  }

  void _addSuggested(String tag) {
    final key = tag.toLowerCase();
    setState(() {
      _removeKeys.remove(key);
      if (!_tagsToAdd.any((t) => t.toLowerCase() == key)) {
        _tagsToAdd.add(tag);
      }
    });
  }

  void _toggleRemoveExisting(String tag) {
    final key = tag.toLowerCase();
    setState(() {
      if (!_removeKeys.remove(key)) {
        _removeKeys.add(key);
        _tagsToAdd.removeWhere((t) => t.toLowerCase() == key);
      }
    });
  }

  void _save() {
    final pending = parseShelfTagInput(_inputController.text);
    final addTags = normalizeShelfTags(<String>[..._tagsToAdd, ...pending]);
    final addKeys = addTags.map((t) => t.toLowerCase()).toSet();
    final removeTags = widget.existingTags
        .where(
          (entry) =>
              _removeKeys.contains(entry.display.toLowerCase()) &&
              !addKeys.contains(entry.display.toLowerCase()),
        )
        .map((entry) => entry.display)
        .toList(growable: false);
    Navigator.of(context).pop((addTags: addTags, removeTags: removeTags));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final availableSuggestions = widget.suggestedTags
        .where(
          (s) => !_tagsToAdd.any((t) => t.toLowerCase() == s.toLowerCase()),
        )
        .take(12)
        .toList(growable: false);

    return AlertDialog(
      title: const Text('批量编辑自定义标签'),
      content: SizedBox(
        width: 360,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '已选 ${widget.selectedCount} 项（仅增删所选标签，保留各作品其余标签）',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const Key('LAB_SHELF_BATCH_TAG_INPUT'),
                      controller: _inputController,
                      decoration: const InputDecoration(
                        hintText: '输入要添加的标签（可用逗号分隔）',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                      textInputAction: TextInputAction.done,
                      onSubmitted: (_) => _addFromInput(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.tonal(
                    key: const Key('LAB_SHELF_BATCH_TAG_ADD_BUTTON'),
                    onPressed: _addFromInput,
                    child: const Text('添加'),
                  ),
                ],
              ),
              if (_tagsToAdd.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(
                  '将添加到全部所选作品',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: colorScheme.primary,
                  ),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final tag in _tagsToAdd)
                      InputChip(
                        label: Text('+#$tag'),
                        visualDensity: VisualDensity.compact,
                        onDeleted: () {
                          setState(() {
                            _tagsToAdd.remove(tag);
                          });
                        },
                      ),
                  ],
                ),
              ],
              if (widget.existingTags.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(
                  '所选作品已有标签（点击标记移除）',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final entry in widget.existingTags)
                      Builder(
                        builder: (context) {
                          final markedForRemoval = _removeKeys.contains(
                            entry.display.toLowerCase(),
                          );
                          return FilterChip(
                            key: ValueKey<String>(
                              'batch_remove_tag_${entry.display}',
                            ),
                            label: Text(
                              '#${entry.display} (${entry.count}/${widget.selectedCount})',
                              style: markedForRemoval
                                  ? TextStyle(
                                      decoration: TextDecoration.lineThrough,
                                      color: colorScheme.error,
                                    )
                                  : null,
                            ),
                            selected: markedForRemoval,
                            selectedColor: colorScheme.errorContainer.withAlpha(
                              160,
                            ),
                            checkmarkColor: colorScheme.error,
                            visualDensity: VisualDensity.compact,
                            onSelected: (_) =>
                                _toggleRemoveExisting(entry.display),
                          );
                        },
                      ),
                  ],
                ),
              ],
              if (availableSuggestions.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(
                  '已有本地标签（点击添加）',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final suggestion in availableSuggestions)
                      ActionChip(
                        label: Text('+$suggestion'),
                        visualDensity: VisualDensity.compact,
                        onPressed: () => _addSuggested(suggestion),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const Key('LAB_SHELF_BATCH_TAG_SAVE_BUTTON'),
          onPressed: _save,
          child: const Text('保存'),
        ),
      ],
    );
  }
}

String _formatTimestamp(int ms) {
  if (ms <= 0) return '时间未知';
  final dt = DateTime.fromMillisecondsSinceEpoch(ms);
  final y = dt.year.toString().padLeft(4, '0');
  final m = dt.month.toString().padLeft(2, '0');
  final d = dt.day.toString().padLeft(2, '0');
  final hh = dt.hour.toString().padLeft(2, '0');
  final mm = dt.minute.toString().padLeft(2, '0');
  return '$y-$m-$d $hh:$mm';
}
