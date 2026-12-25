import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:wnacg/basic/commons.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/themes.dart' show appShouldReduceMotion;
import 'package:wnacg/screens/comic_info_screen.dart';
import 'package:wnacg/screens/components/quick_resume.dart'
    show
        QuickResumeHistoryEntry,
        QuickResumeResolvedTarget,
        buildQuickResumeReaderScreen,
        resolveComicResume;
import 'package:wnacg/screens/download_info_screen.dart';

import '../share/reading_list_codec.dart';
import '../share/reading_lists_screen.dart';
import 'shelf_models.dart';
import 'shelf_repository.dart';
import 'shelf_store.dart';

const Key shelfSearchButtonKey = Key('LAB_SHELF_SEARCH_BUTTON');
const Key shelfSearchFieldKey = Key('LAB_SHELF_SEARCH_FIELD');
const Key shelfRefreshButtonKey = Key('LAB_SHELF_REFRESH_BUTTON');
const Key shelfClearHistoryButtonKey = Key('LAB_SHELF_CLEAR_HISTORY_BUTTON');
const Key shelfLoadMoreHistoryButtonKey =
    Key('LAB_SHELF_LOAD_MORE_HISTORY_BUTTON');
const Key shelfRetryHistoryButtonKey = Key('LAB_SHELF_RETRY_HISTORY_BUTTON');
const Key shelfRecommendEntryKey = Key('LAB_SHELF_RECOMMEND_ENTRY');
const Key shelfMoreMenuButtonKey = Key('LAB_SHELF_MORE_MENU_BUTTON');
const Key shelfClearAllMarkersMenuKey = Key('LAB_SHELF_CLEAR_ALL_MARKERS');
const Key shelfEmptyStateKey = Key('LAB_SHELF_EMPTY_STATE');
const Key shelfResetFiltersButtonKey = Key('LAB_SHELF_RESET_FILTERS');
const Key shelfStorageIssueBannerKey = Key('LAB_SHELF_STORAGE_ISSUE_BANNER');
const Key shelfCopyShareMenuKey = Key('LAB_SHELF_COPY_SHARE_MENU');
const Key shelfReadingListsMenuKey = Key('LAB_SHELF_READING_LISTS_MENU');

enum _ShelfViewMode {
  all,
  laterOnly,
  historyOnly,
  collectionOnly,
}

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
  final void Function(
    BuildContext context,
    ShelfItem item, {
    bool forceOnline,
  })? _onOpenItemForTest;
  final Future<void> Function(int comicId)? _onDeleteHistoryByIdForTest;
  final Future<void> Function()? _onClearAllHistoryForTest;
  final DateTime Function()? _nowForTest;
  final Future<QuickResumeResolvedTarget> Function(ShelfItem item)?
      _resolveResumeForTest;

  const ShelfScreen({
    super.key,
    this.laterOnly = false,
    this.historyOnly = false,
    this.collectionOnly = false,
    this.extraAppBarActionBuilder,
    @visibleForTesting ShelfRepository? repositoryForTest,
    @visibleForTesting
    void Function(
      BuildContext context,
      ShelfItem item, {
      bool forceOnline,
    })? onOpenItemForTest,
    @visibleForTesting
    Future<void> Function(int comicId)? onDeleteHistoryByIdForTest,
    @visibleForTesting Future<void> Function()? onClearAllHistoryForTest,
    @visibleForTesting DateTime Function()? nowForTest,
    @visibleForTesting
    Future<QuickResumeResolvedTarget> Function(ShelfItem item)?
        resolveResumeForTest,
  })  : assert(
          (laterOnly ? 1 : 0) +
                  (historyOnly ? 1 : 0) +
                  (collectionOnly ? 1 : 0) <=
              1,
          'At most one of laterOnly, historyOnly, or collectionOnly may be true.',
        ),
        _repositoryForTest = repositoryForTest,
        _onOpenItemForTest = onOpenItemForTest,
        _onDeleteHistoryByIdForTest = onDeleteHistoryByIdForTest,
        _onClearAllHistoryForTest = onClearAllHistoryForTest,
        _nowForTest = nowForTest,
        _resolveResumeForTest = resolveResumeForTest;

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
  int? _failedHistoryLimit;
  Object? _loadError;
  ShelfSnapshot? _snapshot;

  ShelfFilter _selectedFilter = ShelfFilter.all;
  String? _selectedTag;
  bool _searchOpen = false;
  String _searchQuery = '';
  int _historyLimit = defaultShelfHistoryLimit;

  // Memoized derived state so rebuilds (scroll/keyboard/theme) avoid
  // repeating full filter/sort/tag aggregation work.
  ShelfSnapshot? _cachedBaseSnapshot;
  _ShelfViewMode? _cachedBaseMode;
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

  List<ShelfItem> _selectBaseItems(ShelfSnapshot snapshot, _ShelfViewMode mode) {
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
      if (_cachedBaseSnapshot != null || _cachedBaseMode != mode) {
        _cachedBaseSnapshot = null;
        _cachedBaseMode = mode;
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

    final baseChanged =
        !identical(_cachedBaseSnapshot, snapshot) || _cachedBaseMode != mode;
    if (baseChanged) {
      _cachedBaseSnapshot = snapshot;
      _cachedBaseMode = mode;
      _baseItems = _selectBaseItems(snapshot, mode);
      switch (mode) {
        case _ShelfViewMode.laterOnly:
          _availableFilters = const <ShelfFilter>[];
          _clearableMarkerCount =
              snapshot.markers.values.where((m) => m.readLater).length;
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

    final activeFilter =
        mode == _ShelfViewMode.laterOnly ? ShelfFilter.readLater : _selectedFilter;
    final now = (widget._nowForTest ?? DateTime.now)().toLocal();
    final localDay = DateTime(now.year, now.month, now.day);
    final historyDayChanged =
        mode == _ShelfViewMode.historyOnly && _cachedHistoryLocalDay != localDay;
    if (_cachedFilter != activeFilter ||
        _cachedTag != _selectedTag ||
        _cachedQuery != _searchQuery ||
        historyDayChanged) {
      _cachedFilter = activeFilter;
      _cachedTag = _selectedTag;
      _cachedQuery = _searchQuery;
      if (mode == _ShelfViewMode.historyOnly) {
        final filtered = _baseItems.where((item) {
          if (!item.matchesFilter(activeFilter)) return false;
          if (_selectedTag != null &&
              _selectedTag!.trim().isNotEmpty &&
              !item.hasTagIgnoreCase(_selectedTag!)) {
            return false;
          }
          if (!item.matchesQuery(_searchQuery)) return false;
          return true;
        }).toList(growable: false);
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
    }
  }

  @override
  void initState() {
    super.initState();
    _selectedFilter =
        widget.laterOnly ? ShelfFilter.readLater : ShelfFilter.all;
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
    final modeChanged = widget.laterOnly != oldWidget.laterOnly ||
        widget.historyOnly != oldWidget.historyOnly ||
        widget.collectionOnly != oldWidget.collectionOnly;
    if (modeChanged) {
      _selectedFilter =
          widget.laterOnly ? ShelfFilter.readLater : ShelfFilter.all;
      _selectedTag = null;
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
    _searchController.dispose();
    if (_subscribedRoute != null) {
      routeObserver.unsubscribe(this);
      _subscribedRoute = null;
    }
    super.dispose();
  }

  Future<void> _load({bool silent = false, bool historyPage = false}) async {
    final seq = ++_loadSeq;
    if (!silent && mounted) {
      setState(() {
        _loading = _snapshot == null;
        _loadError = null;
      });
    }
    try {
      final snapshot = await _repository.load(historyLimit: _historyLimit);
      if (!mounted || seq != _loadSeq) return;
      _syncSelectedTag(_selectBaseItems(snapshot, _mode));
      setState(() {
        _snapshot = snapshot;
        _loading = false;
        _loadingMore = false;
        _loadMoreFailed = false;
        _failedHistoryLimit = null;
        _loadError = null;
      });
    } catch (error) {
      if (!mounted || seq != _loadSeq) return;
      if (historyPage) {
        setState(() {
          _loadingMore = false;
          _loadMoreFailed = true;
          _failedHistoryLimit = _historyLimit;
          _historyLimit = _snapshot?.loadedHistoryLimit ??
              (_historyLimit - shelfHistoryPageIncrement);
        });
      } else if (silent && _snapshot != null) {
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

  Future<void> _loadMoreHistory() async {
    if (_loadingMore) return;
    setState(() {
      _loadingMore = true;
      _loadMoreFailed = false;
      _failedHistoryLimit = null;
      _historyLimit += shelfHistoryPageIncrement;
    });
    await _load(silent: true, historyPage: true);
  }

  Future<void> _retryHistoryPage() async {
    if (_loadingMore) return;
    final failedLimit = _failedHistoryLimit;
    if (failedLimit == null) return;
    setState(() {
      _loadingMore = true;
      _historyLimit = failedLimit;
    });
    await _load(silent: true, historyPage: true);
  }

  void _syncSelectedTag(List<ShelfItem> items) {
    final currentTag = _selectedTag;
    if (currentTag == null) return;
    final stillExists = items.any((item) => item.hasTagIgnoreCase(currentTag));
    if (!stillExists) {
      _selectedTag = null;
    }
  }

  void _showMessage(String message, {Duration duration = const Duration(seconds: 2)}) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(message),
        duration: duration,
      ),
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

  Future<void> _toggleReadLater(ShelfItem item) async {
    final nextValue = !item.isReadLater;
    try {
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
    } on ShelfMarkerStorageException catch (error) {
      if (!mounted) return;
      _handleStorageIssue(error);
    } catch (_) {
      if (!mounted) return;
      _showMessage('保存稍后再看标记失败，请重试');
    }
  }

  void _applyMarkers(Map<int, ShelfMarker> nextMarkers) {
    final snapshot = _snapshot;
    if (snapshot == null) return;
    final updated = snapshot.withUpdatedMarkers(nextMarkers);
    _syncSelectedTag(_selectBaseItems(updated, _mode));
    setState(() {
      _snapshot = updated;
    });
  }

  Future<void> _undoLaterMutation(ShelfLaterMutationResult mutation) async {
    try {
      final restored = await _repository.undoLaterMutation(mutation);
      if (!mounted) return;
      _applyMarkers(restored);
      _showMessage('已撤销');
    } on ShelfMarkerStorageException catch (error) {
      if (!mounted) return;
      _handleStorageIssue(error);
    } catch (_) {
      if (!mounted) return;
      _showMessage('撤销失败，请重试');
    }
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

    try {
      final nextMarkers =
          await _repository.setTags(item.comicId, updatedTags);
      if (!mounted) return;
      _applyMarkers(nextMarkers);
      _showMessage(
        updatedTags.isEmpty ? '已清空此条自定义标签' : '已保存 ${updatedTags.length} 个标签',
      );
    } on ShelfMarkerStorageException catch (error) {
      if (!mounted) return;
      _handleStorageIssue(error);
    } catch (_) {
      if (!mounted) return;
      _showMessage('保存标签失败');
    }
  }

  Future<void> _deleteSingleMarker(ShelfItem item) async {
    if (!item.hasLocalMarker) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除本地标记'),
        content: Text(
          '确定移除《${item.displayTitle}》的「稍后再看」与自定义标签吗？\n\n不会删除本地历史记录、下载文件或官网收藏。',
        ),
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
            child: const Text('删除标记'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    try {
      final nextMarkers = await _repository.removeMarker(item.comicId);
      if (!mounted) return;
      _applyMarkers(nextMarkers);
      _showMessage('已删除此条本地标记');
    } on ShelfMarkerStorageException catch (error) {
      if (!mounted) return;
      _handleStorageIssue(error);
    } catch (_) {
      if (!mounted) return;
      _showMessage('删除标记失败');
    }
  }

  Future<void> _deleteSingleHistory(ShelfItem item) async {
    if (!item.hasViewRecord) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除阅读历史'),
        content: Text(
          '确定删除《${item.displayTitle}》的本地阅读历史与阅读进度吗？\n\n仅清除此条阅读历史，不会删除本地下载、稍后再看、自定义标签或官网收藏。',
        ),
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
            child: const Text('删除历史'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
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

  Future<void> _confirmClearAllHistory() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('清空阅读历史'),
        content: const Text(
          '确定清空全部本地阅读历史吗？\n\n仅清除本地阅读历史记录，不会删除本地下载、稍后再看、自定义标签或官网收藏。',
        ),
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
            child: const Text('确定'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      final clearer = widget._onClearAllHistoryForTest ?? methods.clearHistory;
      await clearer();
      if (!mounted) return;
      _historyLimit = defaultShelfHistoryLimit;
      await _load(silent: true);
      if (!mounted) return;
      _showMessage('已清空本地阅读历史');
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
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('清空稍后再看'),
          content: Text(
            '确定清空全部 $laterCount 条「稍后再看」记录吗？\n\n会清除对应本地标题快照，保留已有自定义标签，且不会删除历史记录、下载文件或官网收藏。',
          ),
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
              child: const Text('全部清空'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
      try {
        final nextMarkers = await _repository.clearAllReadLater();
        if (!mounted) return;
        _applyMarkers(nextMarkers);
        _showMessage('已清空全部稍后再看');
      } on ShelfMarkerStorageException catch (error) {
        if (!mounted) return;
        _handleStorageIssue(error);
      } catch (_) {
        if (!mounted) return;
        _showMessage('清空稍后再看失败，请重试');
      }
      return;
    }

    final markerCount = snapshot?.markers.length ?? 0;
    if (markerCount == 0) {
      _showMessage('当前没有可清空的本地标记');
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('清空全部本地标记'),
        content: Text(
          '确定清空全部 $markerCount 条本地标记（稍后再看与自定义标签）吗？\n\n仅清除本地标记，不会删除历史记录、本地下载或官网收藏。',
        ),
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
            child: const Text('全部清空'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    try {
      final nextMarkers = await _repository.clearAllMarkers();
      if (!mounted) return;
      _applyMarkers(nextMarkers);
      _showMessage('已清空全部本地标记');
    } on ShelfMarkerStorageException catch (error) {
      if (!mounted) return;
      _handleStorageIssue(error);
    } catch (_) {
      if (!mounted) return;
      _showMessage('清空标记失败，请重试');
    }
  }

  void _openItem(ShelfItem item, {bool forceOnline = false}) {
    final testOpener = widget._onOpenItemForTest;
    if (testOpener != null) {
      testOpener(context, item, forceOnline: forceOnline);
      return;
    }
    if (!forceOnline && item.canOpenOfflineDetail && item.download != null) {
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => DownloadInfoScreen(item.download!.toDownloadDto()),
        ),
      );
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ComicInfoScreen(item.toComicSimple()),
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
      final resolver = widget._resolveResumeForTest;
      final QuickResumeResolvedTarget target;
      if (resolver != null) {
        target = await resolver(item);
      } else {
        target = await resolveComicResume(
          QuickResumeHistoryEntry(
            comicId: item.comicId,
            title: item.displayTitle,
            cover: item.coverUrl,
            favouriteId: 0,
            lastPage: item.lastPage ?? 0,
            viewedAt: item.viewedAtMs ?? 0,
          ),
        );
      }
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
      _selectedFilter =
          widget.laterOnly ? ShelfFilter.readLater : ShelfFilter.all;
      _selectedTag = null;
      _searchQuery = '';
      _searchController.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    _ensureDerivedView();
    final reduceMotion = appShouldReduceMotion(context);
    final clearCount = _clearableMarkerCount;
    final hasClearableMarkers = clearCount > 0;
    final shareCount = _visibleItems.length;
    final titleStyle = Theme.of(context).appBarTheme.titleTextStyle ??
        Theme.of(context).textTheme.titleLarge!;
    // Reserve a back target and two full-size actions. Large text gets its own
    // row instead of squeezing the history title down to a character/ellipsis.
    final titlePainter = TextPainter(
      text: TextSpan(text: _screenTitle, style: titleStyle),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    final historyTitleBelow = widget.historyOnly &&
        !_searchOpen &&
        titlePainter.width > MediaQuery.sizeOf(context).width - 56 - 96 - 32;
    titlePainter.layout(maxWidth: MediaQuery.sizeOf(context).width - 32);
    final historyTitleHeight = titlePainter.height + 16;
    titlePainter.dispose();

    return Scaffold(
      appBar: AppBar(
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
        title: historyTitleBelow ? null : AnimatedSwitcher(
          duration:
              reduceMotion ? Duration.zero : const Duration(milliseconds: 160),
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
                    });
                  },
                )
              : Align(
                  key: ValueKey<String>('shelf_title_$_screenTitle'),
                  alignment: Alignment.centerLeft,
                  child: Text(_screenTitle, maxLines: 1, softWrap: false),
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
              onPressed: () => _load(silent: _snapshot != null),
            ),
          PopupMenuButton<_ShelfAppBarAction>(
            key: shelfMoreMenuButtonKey,
            tooltip: '更多选项',
            onSelected: (action) {
              switch (action) {
                case _ShelfAppBarAction.refresh:
                  unawaited(_load(silent: _snapshot != null));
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
            itemBuilder: (menuContext) => <PopupMenuEntry<_ShelfAppBarAction>>[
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
                      color: Theme.of(menuContext).colorScheme.error,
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
      body: _buildBody(context),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_loading && _snapshot == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const CircularProgressIndicator(),
              const SizedBox(height: 12),
              Text('正在加载$_screenTitle…'),
            ],
          ),
        ),
      );
    }

    if (_loadError != null && _snapshot == null) {
      final theme = Theme.of(context);
      return Center(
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
              Text(
                '$_screenTitle加载失败',
                style: theme.textTheme.titleMedium,
              ),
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
                onPressed: () => _load(),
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
    final listItemCount =
        useGroupedHistory ? historyEntries.length : visibleItems.length;
    final showLoadMore =
        (mode == _ShelfViewMode.all || mode == _ShelfViewMode.historyOnly) &&
            snapshot.hasMoreHistory;

    return Column(
      children: [
        _LocalNoticeBanner(
          mode: mode,
          totalCount: baseItems.length,
          markerCount: snapshot.markers.length,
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
          ),
        const Divider(height: 1),
        Expanded(
          child: RefreshIndicator(
            onRefresh: () => _load(silent: true),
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
                                        style: Theme.of(context)
                                            .textTheme
                                            .bodySmall,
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
                                      _loadingMore
                                          ? '正在加载更多历史…'
                                          : '加载更多本地历史',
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
                      return RepaintBoundary(
                        child: _ShelfItemCard(
                          key: ValueKey<int>(item.comicId),
                          item: item,
                          onTap: () => _openItem(item),
                          onToggleReadLater: () => _toggleReadLater(item),
                          onEditTags: () => _editTags(item),
                          onResume: useGroupedHistory
                              ? () => unawaited(_resumeItem(item))
                              : null,
                          resuming: useGroupedHistory &&
                              _resumingComicId == item.comicId,
                          onActionSelected: (action) {
                            switch (action) {
                              case _ShelfCardAction.toggleReadLater:
                                unawaited(_toggleReadLater(item));
                              case _ShelfCardAction.editTags:
                                unawaited(_editTags(item));
                              case _ShelfCardAction.inspectBasis:
                                _showBasisDialog(item);
                              case _ShelfCardAction.openOfflineDetail:
                                _openItem(item, forceOnline: false);
                              case _ShelfCardAction.openOnlineDetail:
                                _openItem(item, forceOnline: true);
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
        (mode != _ShelfViewMode.laterOnly && _selectedFilter != ShelfFilter.all) ||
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
                        onPressed: () => _load(silent: true),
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
  final VoidCallback onTapInfo;

  const _LocalNoticeBanner({
    required this.mode,
    required this.totalCount,
    required this.markerCount,
    required this.onTapInfo,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final String bannerText;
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
                label: Text(
                  '${filters[i].label} (${counts[filters[i]] ?? 0})',
                ),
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

  const _TagChipBar({
    required this.tags,
    required this.selectedTag,
    required this.onSelected,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return SizedBox(
      width: double.infinity,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
        child: Row(
          children: [
            for (var i = 0; i < tags.length; i++) ...[
              if (i > 0) const SizedBox(width: 6),
              Builder(
                builder: (context) {
                  final entry = tags[i];
                  final selected = selectedTag != null &&
                      selectedTag!.toLowerCase() == entry.tag.toLowerCase();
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
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    onSelected: (_) => onSelected(entry.tag),
                  );
                },
              ),
            ],
          ],
        ),
      ),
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
  final VoidCallback onToggleReadLater;
  final VoidCallback onEditTags;
  final VoidCallback? onResume;
  final bool resuming;
  final ValueChanged<_ShelfCardAction> onActionSelected;

  const _ShelfItemCard({
    super.key,
    required this.item,
    required this.onTap,
    required this.onToggleReadLater,
    required this.onEditTags,
    this.onResume,
    this.resuming = false,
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

    return InkWell(
      onTap: onTap,
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: isNarrow ? 10 : 12,
          vertical: 10,
        ),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(color: theme.dividerColor.withAlpha(140)),
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _OfflineCoverThumbnail(
              item: item,
              width: thumbWidth,
              height: thumbHeight,
            ),
            const SizedBox(width: 10),
            Expanded(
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
                                  color: Theme.of(menuContext).colorScheme.error,
                                ),
                              ),
                            ),
                          if (item.hasLocalMarker)
                            PopupMenuItem<_ShelfCardAction>(
                              value: _ShelfCardAction.deleteMarker,
                              child: Text(
                                '删除本地标记',
                                style: TextStyle(
                                  color: Theme.of(menuContext).colorScheme.error,
                                ),
                              ),
                            ),
                        ],
                      ),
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
                          _TagPill(
                            label: '#$tag',
                            isCustom: true,
                          ),
                        for (final tag in item.downloadTags.take(3))
                          _TagPill(
                            label: tag,
                            isCustom: false,
                          ),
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
                                    item.customTags.isEmpty ? '添加标签' : '编辑标签',
                                    style:
                                        theme.textTheme.labelSmall?.copyWith(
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
                                backgroundColor: colorScheme.primaryContainer,
                                foregroundColor: colorScheme.onPrimaryContainer,
                                disabledBackgroundColor:
                                    colorScheme.primaryContainer.withAlpha(180),
                                disabledForegroundColor:
                                    colorScheme.onPrimaryContainer,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 6,
                                ),
                                minimumSize: const Size(0, 34),
                                tapTargetSize: MaterialTapTargetSize.padded,
                                shape: const StadiumBorder(),
                                textStyle:
                                    theme.textTheme.labelMedium?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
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
                                        color: colorScheme.onPrimaryContainer,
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
                        key: ValueKey<String>('shelf_edit_tags_${item.comicId}'),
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

/// Strictly offline cover renderer: uses only existing local downloaded files
/// and falls back to a local icon placeholder. Never triggers network requests.
class _OfflineCoverThumbnail extends StatelessWidget {
  final ShelfItem item;
  final double width;
  final double height;

  const _OfflineCoverThumbnail({
    required this.item,
    required this.width,
    required this.height,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final hasLocalCover = item.hasLocalCover && item.localCoverPath.isNotEmpty;
    final File? localFile = hasLocalCover ? File(item.localCoverPath) : null;

    Widget child;
    if (localFile != null) {
      final dpr = MediaQuery.devicePixelRatioOf(context);
      final cacheWidth = (width * dpr).round().clamp(64, 512);
      child = Image.file(
        localFile,
        width: width,
        height: height,
        fit: BoxFit.cover,
        cacheWidth: cacheWidth,
        frameBuilder: (context, imageChild, frame, wasSynchronouslyLoaded) {
          if (wasSynchronouslyLoaded || frame != null) {
            return imageChild;
          }
          return _placeholder(colorScheme);
        },
        errorBuilder: (_, _, _) => _placeholder(colorScheme),
      );
    } else {
      child = _placeholder(colorScheme);
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: SizedBox(
        width: width,
        height: height,
        child: child,
      ),
    );
  }

  Widget _placeholder(ColorScheme colorScheme) {
    final IconData icon;
    if (item.hasDownload) {
      icon = Icons.download_done_outlined;
    } else if (item.hasViewRecord) {
      icon = Icons.menu_book_outlined;
    } else {
      icon = Icons.bookmark_border;
    }
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerHighest,
      ),
      child: Center(
        child: Icon(
          icon,
          size: 24,
          color: colorScheme.onSurfaceVariant,
        ),
      ),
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

  const _TagPill({
    required this.label,
    required this.isCustom,
  });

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

  const _BasisRow({
    required this.label,
    required this.value,
  });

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
          Expanded(
            child: Text(
              value,
              style: theme.textTheme.bodySmall,
            ),
          ),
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
      _tags = List<String>.of(normalizeShelfTags(<String>[..._tags, ...parsed]));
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
        .where(
          (s) => !_tags.any((t) => t.toLowerCase() == s.toLowerCase()),
        )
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
