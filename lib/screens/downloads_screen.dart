import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:wnacg/backend/downloads.dart' as downloads_backend;
import 'package:wnacg/basic/commons.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/screens/comic_info_screen.dart';
import 'package:wnacg/screens/components/content_error.dart';
import 'package:wnacg/screens/components/content_loading.dart';

import '../configs/content_convert.dart';
import '../configs/download_read_auto_clean.dart' show autoDeleteReadDownloads;
import '../configs/download_thread_count.dart';
import '../configs/host.dart' as host_config;
import '../configs/image_cache_clean.dart' show formatImageCacheSize;
import 'components/detail_cover_motion.dart';
import 'components/download_delete_dialog.dart';
import 'components/download_info_card.dart';
import 'components/download_live_sync_mixin.dart';
import 'components/images.dart';
import 'download_info_screen.dart';
import 'exporting_screen.dart';
import 'exports_screen.dart';
import 'settings_screen.dart';

const Key downloadsRefreshButtonKey = Key('DOWNLOADS_REFRESH_BUTTON');
const Key downloadsExportButtonKey = Key('DOWNLOADS_EXPORT_BUTTON');
const Key downloadsRetryAllFailedButtonKey = Key(
  'DOWNLOADS_RETRY_ALL_FAILED_BUTTON',
);
const Key downloadsSwitchMirrorButtonKey = Key(
  'DOWNLOADS_SWITCH_MIRROR_BUTTON',
);
const Key downloadsWifiWaitingBannerKey = Key('DOWNLOADS_WIFI_WAITING_BANNER');
const Key downloadsAllowMobileOnceButtonKey = Key(
  'DOWNLOADS_ALLOW_MOBILE_ONCE_BUTTON',
);
const Key downloadsEmptyStateKey = Key('DOWNLOADS_EMPTY_STATE');
const Key downloadsGlobalPauseResumeButtonKey = Key(
  'DOWNLOADS_GLOBAL_PAUSE_RESUME_BUTTON',
);
const Key downloadsSearchFieldKey = Key('DOWNLOADS_SEARCH_FIELD');
const Key downloadsSearchClearButtonKey = Key('DOWNLOADS_SEARCH_CLEAR_BUTTON');
const Key downloadsFilterAllChipKey = Key('DOWNLOADS_FILTER_ALL_CHIP');
const Key downloadsFilterActiveChipKey = Key('DOWNLOADS_FILTER_ACTIVE_CHIP');
const Key downloadsFilterPausedChipKey = Key('DOWNLOADS_FILTER_PAUSED_CHIP');
const Key downloadsFilterCompletedChipKey = Key(
  'DOWNLOADS_FILTER_COMPLETED_CHIP',
);
const Key downloadsFilterReadCleanupChipKey = Key(
  'DOWNLOADS_FILTER_READ_CLEANUP_CHIP',
);
const Key downloadsFilterFailedChipKey = Key('DOWNLOADS_FILTER_FAILED_CHIP');
const Key downloadsStorageSummaryBarKey = Key('DOWNLOADS_STORAGE_SUMMARY_BAR');
const Key downloadsStorageSettingsButtonKey = Key(
  'DOWNLOADS_STORAGE_SETTINGS_BUTTON',
);
const Key downloadsReadCleanupButtonKey = Key('DOWNLOADS_READ_CLEANUP_BUTTON');
const Key downloadsReadCleanupSheetKey = Key('DOWNLOADS_READ_CLEANUP_SHEET');
const Key downloadsReadCleanupConfirmButtonKey = Key(
  'DOWNLOADS_READ_CLEANUP_CONFIRM_BUTTON',
);
const Key downloadsReadCleanupCancelButtonKey = Key(
  'DOWNLOADS_READ_CLEANUP_CANCEL_BUTTON',
);
const Key downloadsReadCleanupSettingsLinkKey = Key(
  'DOWNLOADS_READ_CLEANUP_SETTINGS_LINK',
);
const Key downloadsReadCleanupSelectAllToggleKey = Key(
  'DOWNLOADS_READ_CLEANUP_SELECT_ALL_TOGGLE',
);
const Key downloadsFilteredEmptyStateKey = Key(
  'DOWNLOADS_FILTERED_EMPTY_STATE',
);
const Key downloadsQueueEmptyStateKey = Key('DOWNLOADS_QUEUE_EMPTY_STATE');
const Key downloadsQueueEmptyActionButtonKey = Key(
  'DOWNLOADS_QUEUE_EMPTY_ACTION_BUTTON',
);
const Key downloadsQueueSearchHintKey = Key('DOWNLOADS_QUEUE_SEARCH_HINT');
const Key downloadsQueueSearchClearButtonKey = Key(
  'DOWNLOADS_QUEUE_SEARCH_CLEAR_BUTTON',
);
const Key downloadsClearFiltersButtonKey = Key(
  'DOWNLOADS_CLEAR_FILTERS_BUTTON',
);
const Key downloadsExitSelectionButtonKey = Key(
  'DOWNLOADS_EXIT_SELECTION_BUTTON',
);
const Key downloadsSelectAllVisibleButtonKey = Key(
  'DOWNLOADS_SELECT_ALL_VISIBLE_BUTTON',
);
const Key downloadsBulkActionBarKey = Key('DOWNLOADS_BULK_ACTION_BAR');
const Key downloadsBulkPauseButtonKey = Key('DOWNLOADS_BULK_PAUSE_BUTTON');
const Key downloadsBulkResumeButtonKey = Key('DOWNLOADS_BULK_RESUME_BUTTON');
const Key downloadsBulkRetryButtonKey = Key('DOWNLOADS_BULK_RETRY_BUTTON');
const Key downloadsBulkExportButtonKey = Key('DOWNLOADS_BULK_EXPORT_BUTTON');
const Key downloadsBulkDeleteButtonKey = Key('DOWNLOADS_BULK_DELETE_BUTTON');
const Key downloadsViewModeAllKey = Key('DOWNLOADS_VIEW_MODE_ALL');
const Key downloadsViewModeQueueKey = Key('DOWNLOADS_VIEW_MODE_QUEUE');
const Key downloadsSortButtonKey = Key('DOWNLOADS_SORT_BUTTON');
const Key downloadsQueueOrderBadgeKey = Key('DOWNLOADS_QUEUE_ORDER_BADGE');
const String downloadsSortOrderPropertyKey = 'downloads_sort_order';

enum DownloadListViewMode { all, activeQueue }

enum DownloadSortOrder { queueOrder, latestAdded, title, size }

enum DownloadStatusFilter {
  all,
  active,
  paused,
  completed,
  readCleanup,
  failed,
}

enum _DownloadCardAction {
  openOfflineDetail,
  openOnlineDetail,
  moveToTop,
  moveToBottom,
  pauseDownload,
  resumeDownload,
  retryFailed,
  deleteDownload,
}

enum _BulkActionType { pause, resume, retry, export, delete }

class _DownloadListSummary {
  final int totalCount;
  final int activeCount;
  final int pausedCount;
  final int completedCount;
  final int readCleanupCount;
  final int failedCount;
  final int? totalSizeBytes;
  final int reclaimableSizeBytes;
  final String sampleFailedReason;
  final String sampleFailedHost;

  const _DownloadListSummary({
    required this.totalCount,
    required this.activeCount,
    required this.pausedCount,
    required this.completedCount,
    this.readCleanupCount = 0,
    required this.failedCount,
    this.totalSizeBytes,
    this.reclaimableSizeBytes = 0,
    this.sampleFailedReason = '',
    this.sampleFailedHost = '',
  });

  static const _DownloadListSummary empty = _DownloadListSummary(
    totalCount: 0,
    activeCount: 0,
    pausedCount: 0,
    completedCount: 0,
    readCleanupCount: 0,
    failedCount: 0,
  );

  factory _DownloadListSummary.fromList(
    Iterable<ComicDownloadDto> list, {
    Set<int> readIds = const <int>{},
    Map<int, int>? sizeBytesById,
  }) {
    var total = 0;
    var active = 0;
    var paused = 0;
    var completed = 0;
    var readCleanup = 0;
    var failed = 0;
    var totalBytes = 0;
    var reclaimableBytes = 0;
    var sampleReason = '';
    var sampleHost = '';
    for (final item in list) {
      total++;
      final itemBytes = sizeBytesById?[item.id] ?? 0;
      if (sizeBytesById != null && itemBytes > 0) {
        totalBytes += itemBytes;
      }
      if (item.deleting) continue;
      if (item.status == downloads_backend.downloadStatusFailed) {
        failed++;
        if (sampleReason.isEmpty && item.lastErrorMessage.trim().isNotEmpty) {
          sampleReason = item.lastErrorMessage.trim();
        }
        if (sampleHost.isEmpty) {
          final candidateHost = item.lastErrorHost.trim().isNotEmpty
              ? item.lastErrorHost.trim()
              : item.host.trim();
          if (candidateHost.isNotEmpty) {
            sampleHost = candidateHost;
          }
        }
      } else if (item.status == downloads_backend.downloadStatusPending) {
        active++;
      } else if (item.status == downloads_backend.downloadStatusPaused) {
        paused++;
      } else if (item.status == downloads_backend.downloadStatusSuccess) {
        completed++;
        if (readIds.contains(item.id)) {
          readCleanup++;
          if (itemBytes > 0) {
            reclaimableBytes += itemBytes;
          }
        }
      }
    }
    return _DownloadListSummary(
      totalCount: total,
      activeCount: active,
      pausedCount: paused,
      completedCount: completed,
      readCleanupCount: readCleanup,
      failedCount: failed,
      totalSizeBytes: sizeBytesById == null ? null : totalBytes,
      reclaimableSizeBytes: reclaimableBytes,
      sampleFailedReason: sampleReason,
      sampleFailedHost: sampleHost,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _DownloadListSummary &&
          totalCount == other.totalCount &&
          activeCount == other.activeCount &&
          pausedCount == other.pausedCount &&
          completedCount == other.completedCount &&
          readCleanupCount == other.readCleanupCount &&
          failedCount == other.failedCount &&
          totalSizeBytes == other.totalSizeBytes &&
          reclaimableSizeBytes == other.reclaimableSizeBytes &&
          sampleFailedReason == other.sampleFailedReason &&
          sampleFailedHost == other.sampleFailedHost;

  @override
  int get hashCode =>
      totalCount.hashCode ^
      activeCount.hashCode ^
      pausedCount.hashCode ^
      completedCount.hashCode ^
      readCleanupCount.hashCode ^
      failedCount.hashCode ^
      totalSizeBytes.hashCode ^
      reclaimableSizeBytes.hashCode ^
      sampleFailedReason.hashCode ^
      sampleFailedHost.hashCode;
}

class DownloadsScreen extends StatefulWidget {
  final Future<ComicDownloadsRes> Function()? _loadDownloadsForTest;
  final Future<void> Function()? _resetFailedDownloadsForTest;
  final Future<void> Function(ComicDownloadDto item)? _retryFailedItemForTest;
  final Future<void> Function(int comicId)? _deleteDownloadForTest;
  final Future<void> Function(List<int> comicIds)? _deleteDownloadsForTest;
  final Future<void> Function(int comicId)? _pauseDownloadForTest;
  final Future<void> Function(List<int> comicIds)? _pauseDownloadsForTest;
  final Future<void> Function(int comicId)? _resumeDownloadForTest;
  final Future<void> Function(List<int> comicIds)? _resumeDownloadsForTest;
  final Future<void> Function(String host, List<ComicSimple> comics)?
  _pushToDownloadsForTest;
  final Future<void> Function(List<int> orderedIds)?
  _reorderDownloadQueueForTest;
  final Future<void> Function(int comicId)? _moveDownloadToTopForTest;
  final Future<void> Function(int comicId)? _moveDownloadToBottomForTest;
  final Future<void> Function()? _pauseAllDownloadsForTest;
  final Future<void> Function()? _resumePausedDownloadsForTest;
  final Future<bool> Function(BuildContext context)? _chooseHostForTest;
  final ValueListenable<bool>? _downloadBusyForTest;
  final ValueListenable<bool>? _downloadWaitingForWifiForTest;
  final VoidCallback? _allowMobileDownloadsOnceForTest;
  final Duration? _progressThrottleForTest;
  final Future<Map<int, int>> Function(Iterable<int> ids)?
  _loadDownloadSizesForTest;
  final Future<Set<int>> Function(Iterable<int> ids)?
  _loadReadDownloadIdsForTest;
  final VoidCallback? _onComputeVisibleIdsForTest;

  const DownloadsScreen({
    super.key,
    @visibleForTesting
    Future<ComicDownloadsRes> Function()? loadDownloadsForTest,
    @visibleForTesting Future<void> Function()? resetFailedDownloadsForTest,
    @visibleForTesting
    Future<void> Function(ComicDownloadDto item)? retryFailedItemForTest,
    @visibleForTesting
    Future<void> Function(int comicId)? deleteDownloadForTest,
    @visibleForTesting
    Future<void> Function(List<int> comicIds)? deleteDownloadsForTest,
    @visibleForTesting Future<void> Function(int comicId)? pauseDownloadForTest,
    @visibleForTesting
    Future<void> Function(List<int> comicIds)? pauseDownloadsForTest,
    @visibleForTesting
    Future<void> Function(int comicId)? resumeDownloadForTest,
    @visibleForTesting
    Future<void> Function(List<int> comicIds)? resumeDownloadsForTest,
    @visibleForTesting
    Future<void> Function(String host, List<ComicSimple> comics)?
    pushToDownloadsForTest,
    @visibleForTesting
    Future<void> Function(List<int> orderedIds)? reorderDownloadQueueForTest,
    @visibleForTesting
    Future<void> Function(int comicId)? moveDownloadToTopForTest,
    @visibleForTesting
    Future<void> Function(int comicId)? moveDownloadToBottomForTest,
    @visibleForTesting Future<void> Function()? pauseAllDownloadsForTest,
    @visibleForTesting Future<void> Function()? resumePausedDownloadsForTest,
    @visibleForTesting
    Future<bool> Function(BuildContext context)? chooseHostForTest,
    @visibleForTesting ValueListenable<bool>? downloadBusyForTest,
    @visibleForTesting ValueListenable<bool>? downloadWaitingForWifiForTest,
    @visibleForTesting VoidCallback? allowMobileDownloadsOnceForTest,
    @visibleForTesting Duration? progressThrottleForTest,
    @visibleForTesting
    Future<Map<int, int>> Function(Iterable<int> ids)? loadDownloadSizesForTest,
    @visibleForTesting
    Future<Set<int>> Function(Iterable<int> ids)? loadReadDownloadIdsForTest,
    @visibleForTesting VoidCallback? onComputeVisibleIdsForTest,
  }) : _loadDownloadsForTest = loadDownloadsForTest,
       _resetFailedDownloadsForTest = resetFailedDownloadsForTest,
       _retryFailedItemForTest = retryFailedItemForTest,
       _deleteDownloadForTest = deleteDownloadForTest,
       _deleteDownloadsForTest = deleteDownloadsForTest,
       _pauseDownloadForTest = pauseDownloadForTest,
       _pauseDownloadsForTest = pauseDownloadsForTest,
       _resumeDownloadForTest = resumeDownloadForTest,
       _resumeDownloadsForTest = resumeDownloadsForTest,
       _pushToDownloadsForTest = pushToDownloadsForTest,
       _reorderDownloadQueueForTest = reorderDownloadQueueForTest,
       _moveDownloadToTopForTest = moveDownloadToTopForTest,
       _moveDownloadToBottomForTest = moveDownloadToBottomForTest,
       _pauseAllDownloadsForTest = pauseAllDownloadsForTest,
       _resumePausedDownloadsForTest = resumePausedDownloadsForTest,
       _chooseHostForTest = chooseHostForTest,
       _downloadBusyForTest = downloadBusyForTest,
       _downloadWaitingForWifiForTest = downloadWaitingForWifiForTest,
       _allowMobileDownloadsOnceForTest = allowMobileDownloadsOnceForTest,
       _progressThrottleForTest = progressThrottleForTest,
       _loadDownloadSizesForTest = loadDownloadSizesForTest,
       _loadReadDownloadIdsForTest = loadReadDownloadIdsForTest,
       _onComputeVisibleIdsForTest = onComputeVisibleIdsForTest;

  @override
  State<StatefulWidget> createState() => _DownloadsScreenState();
}

class _DownloadsScreenState extends State<DownloadsScreen>
    with
        RouteAware,
        WidgetsBindingObserver,
        DownloadLiveSyncMixin<DownloadsScreen> {
  int _loadSeq = 0;
  bool _loading = true;
  bool _hasLoaded = false;
  Object? _loadError;
  StackTrace? _loadStackTrace;

  List<int> _itemIds = const <int>[];
  final Map<int, ValueNotifier<ComicDownloadDto>> _itemNotifiers =
      <int, ValueNotifier<ComicDownloadDto>>{};
  final Map<int, String> _lowercaseTitleById = <int, String>{};
  List<int> _cachedVisibleIds = const <int>[];
  Map<Key, int> _cachedVisibleItemIndices = const <Key, int>{};
  bool _visibleCacheDirty = true;
  final ValueNotifier<_DownloadListSummary> _summaryNotifier =
      ValueNotifier<_DownloadListSummary>(_DownloadListSummary.empty);
  final ValueNotifier<Set<int>> _busyActionIdsNotifier =
      ValueNotifier<Set<int>>(const <int>{});
  final ValueNotifier<Map<int, int>?> _sizeBytesNotifier =
      ValueNotifier<Map<int, int>?>(null);
  Set<int> _readDownloadIds = const <int>{};
  int _storageScanSeq = 0;
  bool _storageScanScheduled = false;
  bool _storageScanForceRefresh = false;
  bool _retryingAllFailed = false;
  bool _globalQueueActionBusy = false;

  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';
  DownloadStatusFilter _statusFilter = DownloadStatusFilter.all;
  DownloadListViewMode _viewMode = DownloadListViewMode.all;
  DownloadSortOrder _sortOrder = DownloadSortOrder.latestAdded;

  bool _selectionMode = false;
  final Set<int> _selectedIds = <int>{};
  _BulkActionType? _activeBulkAction;

  bool get _bulkActionBusy => _activeBulkAction != null;

  DownloadSortOrder get _effectiveSortOrder =>
      _viewMode == DownloadListViewMode.activeQueue
      ? DownloadSortOrder.queueOrder
      : _sortOrder;

  bool get _canDragReorder =>
      _viewMode == DownloadListViewMode.activeQueue &&
      !_selectionMode &&
      _searchQuery.trim().isEmpty;

  bool _isQueueItem(ComicDownloadDto item) {
    return !item.deleting &&
        (item.status == downloads_backend.downloadStatusPending ||
            item.status == downloads_backend.downloadStatusPaused);
  }

  String _sortOrderLabel(DownloadSortOrder order) {
    switch (order) {
      case DownloadSortOrder.queueOrder:
        return '队列顺序';
      case DownloadSortOrder.latestAdded:
        return '最新添加';
      case DownloadSortOrder.title:
        return '按标题';
      case DownloadSortOrder.size:
        return '按大小';
    }
  }

  DownloadSortOrder? _parseSortOrder(String raw) {
    final trimmed = raw.trim();
    for (final value in DownloadSortOrder.values) {
      if (value.name == trimmed) {
        return value;
      }
    }
    return null;
  }

  Future<void> _loadPersistedSortOrder() async {
    try {
      final raw = await methods.loadProperty(k: downloadsSortOrderPropertyKey);
      final parsed = _parseSortOrder(raw);
      if (parsed != null && mounted && parsed != _sortOrder) {
        setState(() {
          _sortOrder = parsed;
          _invalidateVisibleCache();
        });
      }
    } catch (_) {
      // Ignore when storage is unavailable in isolated widget tests.
    }
  }

  void _setSortOrder(DownloadSortOrder next) {
    if (_sortOrder == next) {
      return;
    }
    setState(() {
      _sortOrder = next;
      _invalidateVisibleCache();
    });
    unawaited(
      methods
          .saveProperty(k: downloadsSortOrderPropertyKey, v: next.name)
          .catchError((Object _) {}),
    );
  }

  void _setViewMode(DownloadListViewMode next) {
    if (_viewMode == next) {
      return;
    }
    var removedSelections = 0;
    setState(() {
      _viewMode = next;
      _invalidateVisibleCache();
      removedSelections = _pruneSelectionToVisible();
    });
    if (removedSelections > 0 && mounted) {
      defaultToast(context, '筛选变更，已取消选中 $removedSelections 项不可见下载');
    }
  }

  @override
  ValueListenable<bool> get liveSyncBusyListenable =>
      widget._downloadBusyForTest ?? downloads_backend.downloadBusy;

  @override
  Duration get liveSyncProgressThrottle =>
      widget._progressThrottleForTest ?? super.liveSyncProgressThrottle;

  @override
  bool get liveSyncHasLoaded => _hasLoaded;

  bool _isRetryableFailed(ComicDownloadDto item) {
    return !item.deleting &&
        item.status == downloads_backend.downloadStatusFailed;
  }

  bool _isPausable(ComicDownloadDto item) {
    return !item.deleting &&
        item.status == downloads_backend.downloadStatusPending;
  }

  bool _isResumable(ComicDownloadDto item) {
    return !item.deleting &&
        item.status == downloads_backend.downloadStatusPaused;
  }

  bool _isExportableCompleted(ComicDownloadDto item) {
    return !item.deleting &&
        item.status == downloads_backend.downloadStatusSuccess &&
        item.pageCount > 0 &&
        item.pageDown >= item.pageCount;
  }

  ValueListenable<bool> get _waitingForWifiListenable =>
      widget._downloadWaitingForWifiForTest ??
      downloads_backend.downloadWaitingForWifi;

  void _onHostChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  void _invalidateVisibleCache() {
    _visibleCacheDirty = true;
  }

  List<int> _ensureVisibleCache() {
    if (!_visibleCacheDirty) {
      return _cachedVisibleIds;
    }
    final visibleIds = _computeVisibleIds();
    _cachedVisibleIds = visibleIds;
    _cachedVisibleItemIndices = <Key, int>{
      for (var index = 0; index < visibleIds.length; index++)
        ValueKey<int>(visibleIds[index]): index,
    };
    _visibleCacheDirty = false;
    return _cachedVisibleIds;
  }

  String _lowercaseTitleFor(ComicDownloadDto item) {
    return _lowercaseTitleById.putIfAbsent(
      item.id,
      () => item.title.toLowerCase(),
    );
  }

  bool _affectsVisibleList(ComicDownloadDto prev, ComicDownloadDto next) {
    return prev.status != next.status ||
        prev.deleting != next.deleting ||
        prev.title != next.title ||
        prev.queueOrder != next.queueOrder ||
        prev.createdAt != next.createdAt;
  }

  bool _affectsSummary(ComicDownloadDto prev, ComicDownloadDto next) {
    return prev.status != next.status ||
        prev.deleting != next.deleting ||
        prev.lastErrorMessage != next.lastErrorMessage ||
        prev.lastErrorHost != next.lastErrorHost ||
        prev.host != next.host;
  }

  void _onContentConvertChanged() {
    if (!mounted) {
      return;
    }
    setState(() {
      _invalidateVisibleCache();
      _pruneSelectionToVisible();
    });
  }

  bool _matchesTitleQuery(
    String rawTitle,
    String normalizedQuery,
    String convertedQuery,
  ) {
    if (normalizedQuery.isEmpty) {
      return true;
    }
    final rawLower = rawTitle.toLowerCase();
    if (rawLower.contains(normalizedQuery) ||
        (convertedQuery != normalizedQuery &&
            rawLower.contains(convertedQuery))) {
      return true;
    }
    final convertedLower = ccConvert(rawTitle).toLowerCase();
    if (convertedLower != rawLower &&
        (convertedLower.contains(normalizedQuery) ||
            (convertedQuery != normalizedQuery &&
                convertedLower.contains(convertedQuery)))) {
      return true;
    }
    return false;
  }

  bool _matchesFilter(
    ComicDownloadDto item, {
    String? normalizedQuery,
    String? convertedQuery,
  }) {
    switch (_statusFilter) {
      case DownloadStatusFilter.all:
        break;
      case DownloadStatusFilter.active:
        if (item.deleting ||
            item.status != downloads_backend.downloadStatusPending) {
          return false;
        }
        break;
      case DownloadStatusFilter.paused:
        if (item.deleting ||
            item.status != downloads_backend.downloadStatusPaused) {
          return false;
        }
        break;
      case DownloadStatusFilter.completed:
        if (item.deleting ||
            item.status != downloads_backend.downloadStatusSuccess) {
          return false;
        }
        break;
      case DownloadStatusFilter.readCleanup:
        if (item.deleting ||
            item.status != downloads_backend.downloadStatusSuccess ||
            !_readDownloadIds.contains(item.id)) {
          return false;
        }
        break;
      case DownloadStatusFilter.failed:
        if (item.deleting ||
            item.status != downloads_backend.downloadStatusFailed) {
          return false;
        }
        break;
    }

    final query = normalizedQuery ?? _searchQuery.trim().toLowerCase();
    if (query.isNotEmpty) {
      final converted = convertedQuery ?? ccConvert(query).toLowerCase();
      if (!_matchesTitleQuery(item.title, query, converted)) {
        return false;
      }
    }
    return true;
  }

  List<int> _computeVisibleIds() {
    widget._onComputeVisibleIdsForTest?.call();
    final query = _searchQuery.trim().toLowerCase();
    final convertedQuery = query.isEmpty ? '' : ccConvert(query).toLowerCase();
    final filtered = <int>[];
    for (final id in _itemIds) {
      final dto = _itemNotifiers[id]?.value;
      if (dto == null) continue;
      if (_viewMode == DownloadListViewMode.activeQueue) {
        if (!_isQueueItem(dto)) continue;
        if (query.isNotEmpty &&
            !_matchesTitleQuery(dto.title, query, convertedQuery)) {
          continue;
        }
        filtered.add(id);
      } else {
        if (_matchesFilter(
          dto,
          normalizedQuery: query,
          convertedQuery: convertedQuery,
        )) {
          filtered.add(id);
        }
      }
    }

    if (filtered.length <= 1) {
      return filtered;
    }

    final needsOriginalIndex =
        _sortOrder == DownloadSortOrder.latestAdded ||
        _sortOrder == DownloadSortOrder.size;
    final originalIndex = needsOriginalIndex
        ? <int, int>{for (var i = 0; i < _itemIds.length; i++) _itemIds[i]: i}
        : null;
    final sizeMap = _sizeBytesNotifier.value;
    final activeSortOrder = _effectiveSortOrder;

    filtered.sort((int aId, int bId) {
      final a = _itemNotifiers[aId]?.value;
      final b = _itemNotifiers[bId]?.value;
      if (a == null || b == null) {
        if (originalIndex != null) {
          return (originalIndex[aId] ?? 0).compareTo(originalIndex[bId] ?? 0);
        }
        return aId.compareTo(bId);
      }
      int cmp;
      switch (activeSortOrder) {
        case DownloadSortOrder.queueOrder:
          cmp = a.queueOrder.compareTo(b.queueOrder);
          if (cmp == 0) {
            cmp = a.id.compareTo(b.id);
          }
          break;
        case DownloadSortOrder.latestAdded:
          cmp = b.createdAt.compareTo(a.createdAt);
          if (cmp == 0) {
            cmp = (originalIndex?[aId] ?? 0).compareTo(
              originalIndex?[bId] ?? 0,
            );
          }
          break;
        case DownloadSortOrder.title:
          cmp = _lowercaseTitleFor(a).compareTo(_lowercaseTitleFor(b));
          if (cmp == 0) {
            cmp = a.id.compareTo(b.id);
          }
          break;
        case DownloadSortOrder.size:
          final aBytes = sizeMap?[aId] ?? 0;
          final bBytes = sizeMap?[bId] ?? 0;
          cmp = bBytes.compareTo(aBytes);
          if (cmp == 0) {
            cmp = (originalIndex?[aId] ?? 0).compareTo(
              originalIndex?[bId] ?? 0,
            );
          }
          break;
      }
      return cmp;
    });

    return filtered;
  }

  int _pruneSelectionToVisible() {
    if (!_selectionMode || _selectedIds.isEmpty) {
      return 0;
    }
    final visibleSelectable = _computeVisibleIds().where((id) {
      final dto = _itemNotifiers[id]?.value;
      return dto != null && !dto.deleting;
    }).toSet();
    final before = _selectedIds.length;
    _selectedIds.retainAll(visibleSelectable);
    return before - _selectedIds.length;
  }

  bool _pruneSelection() {
    if (_selectedIds.isEmpty && !_selectionMode) {
      return false;
    }
    var changed = false;
    if (_selectionMode && _selectedIds.isNotEmpty) {
      if (_pruneSelectionToVisible() > 0) {
        changed = true;
      }
    } else {
      final toRemove = <int>[];
      for (final id in _selectedIds) {
        final dto = _itemNotifiers[id]?.value;
        if (dto == null || dto.deleting) {
          toRemove.add(id);
        }
      }
      if (toRemove.isNotEmpty) {
        _selectedIds.removeAll(toRemove);
        changed = true;
      }
    }
    if (_itemIds.isEmpty && _selectionMode) {
      _selectionMode = false;
      _selectedIds.clear();
      changed = true;
    }
    return changed;
  }

  @override
  void initState() {
    super.initState();
    host_config.hostEvent.addListener(_onHostChanged);
    contentConvertEvent.addListener(_onContentConvertChanged);
    unawaited(_loadPersistedSortOrder());
    unawaited(_loadInitial());
  }

  @override
  void dispose() {
    host_config.hostEvent.removeListener(_onHostChanged);
    contentConvertEvent.removeListener(_onContentConvertChanged);
    _loadSeq++;
    _storageScanSeq++;
    for (final notifier in _itemNotifiers.values) {
      notifier.dispose();
    }
    _itemNotifiers.clear();
    _lowercaseTitleById.clear();
    _summaryNotifier.dispose();
    _busyActionIdsNotifier.dispose();
    _sizeBytesNotifier.dispose();
    _searchController.dispose();
    super.dispose();
  }

  Future<ComicDownloadsRes> _loadDownloads() {
    final loader = widget._loadDownloadsForTest ?? methods.downloads;
    final future = loader();
    future.ignore();
    return future;
  }

  Future<void> _loadInitial() async {
    final seq = ++_loadSeq;
    clearPendingLiveSync();
    if (mounted) {
      setState(() {
        _loading = true;
        _loadError = null;
        _loadStackTrace = null;
      });
    }
    try {
      final res = await _loadDownloads();
      if (!mounted || seq != _loadSeq) return;
      _applyDownloadsDiff(
        res.downloads,
        triggerSetStateOnStructureChange: false,
      );
      setState(() {
        _hasLoaded = true;
        _loading = false;
        _loadError = null;
        _loadStackTrace = null;
      });
      _scheduleStorageAndReadRefresh();
      completeLiveSyncLoad();
    } catch (error, stackTrace) {
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        _loading = false;
        _loadError = error;
        _loadStackTrace = stackTrace;
      });
    }
  }

  /// Refreshes the download list ONLY. Never resets or restarts failed tasks.
  Future<void> _refreshList() async {
    if (!_hasLoaded) {
      await _loadInitial();
      return;
    }
    final seq = ++_loadSeq;
    clearPendingLiveSync();
    try {
      final res = await _loadDownloads();
      if (!mounted || seq != _loadSeq) return;
      _applyDownloadsDiff(res.downloads);
      _scheduleStorageAndReadRefresh(forceRefresh: false);
      completeLiveSyncLoad();
    } catch (error) {
      if (!mounted || seq != _loadSeq) return;
      defaultToast(context, '刷新下载列表失败');
    }
  }

  @override
  Future<void> performLiveSync({required bool fullSync}) async {
    final seq = ++_loadSeq;
    if (!fullSync && widget._loadDownloadsForTest == null) {
      await _runActiveProgressSync(seq);
    } else {
      final res = await _loadDownloads();
      if (!mounted || seq != _loadSeq) return;
      _applyDownloadsDiff(res.downloads);
    }
  }

  Future<void> _runActiveProgressSync(int seq) async {
    final trackedIds = <int>{};
    for (final entry in _itemNotifiers.entries) {
      final dto = entry.value.value;
      if (dto.deleting ||
          dto.status == downloads_backend.downloadStatusPending) {
        trackedIds.add(entry.key);
      }
    }
    final activeFuture = downloads_backend.activeDownloads(
      includeIds: trackedIds,
    );
    activeFuture.ignore();
    final res = await activeFuture;
    if (!mounted || seq != _loadSeq) return;

    final returnedIds = <int>{};
    var structureChanged = false;
    for (final dto in res.downloads) {
      returnedIds.add(dto.id);
      if (!_itemNotifiers.containsKey(dto.id)) {
        structureChanged = true;
        break;
      }
    }
    if (!structureChanged) {
      for (final id in trackedIds) {
        if (!returnedIds.contains(id)) {
          structureChanged = true;
          break;
        }
      }
    }
    if (structureChanged) {
      final fullRes = await _loadDownloads();
      if (!mounted || seq != _loadSeq) return;
      _applyDownloadsDiff(fullRes.downloads);
      return;
    }

    final prevVisible = _ensureVisibleCache();
    var anyCompletedTransition = false;
    var visibleInputsChanged = false;
    var summaryChanged = false;
    for (final dto in res.downloads) {
      final existing = _itemNotifiers[dto.id];
      if (existing != null) {
        final previous = existing.value;
        if (previous != dto) {
          if (previous.status != downloads_backend.downloadStatusSuccess &&
              dto.status == downloads_backend.downloadStatusSuccess) {
            anyCompletedTransition = true;
          }
          if (previous.title != dto.title) {
            _lowercaseTitleById[dto.id] = dto.title.toLowerCase();
          }
          if (!visibleInputsChanged && _affectsVisibleList(previous, dto)) {
            visibleInputsChanged = true;
          }
          if (!summaryChanged && _affectsSummary(previous, dto)) {
            summaryChanged = true;
          }
          existing.value = dto;
        }
      }
    }
    if (summaryChanged) {
      _recomputeSummary();
    }
    if (anyCompletedTransition) {
      _scheduleStorageAndReadRefresh(forceRefresh: false);
    }
    if (visibleInputsChanged) {
      _invalidateVisibleCache();
    }
    final selectionChanged = _pruneSelection();
    final nextVisible = _ensureVisibleCache();
    if ((selectionChanged || !listEquals(prevVisible, nextVisible)) &&
        mounted) {
      setState(() {});
    }
  }

  void _applyDownloadsDiff(
    List<ComicDownloadDto> downloads, {
    bool triggerSetStateOnStructureChange = true,
  }) {
    final prevVisible = _ensureVisibleCache();
    final nextIds = downloads.map((e) => e.id).toList(growable: false);
    final nextIdSet = nextIds.toSet();
    final structureChanged = !listEquals(_itemIds, nextIds);
    var visibleInputsChanged = structureChanged;
    var summaryChanged = structureChanged;

    final removedIds = _itemNotifiers.keys
        .where((id) => !nextIdSet.contains(id))
        .toList(growable: false);
    for (final id in removedIds) {
      _itemNotifiers.remove(id)?.dispose();
      _lowercaseTitleById.remove(id);
      visibleInputsChanged = true;
      summaryChanged = true;
    }

    for (final dto in downloads) {
      final existing = _itemNotifiers[dto.id];
      if (existing == null) {
        _itemNotifiers[dto.id] = ValueNotifier<ComicDownloadDto>(dto);
        _lowercaseTitleById[dto.id] = dto.title.toLowerCase();
        visibleInputsChanged = true;
        summaryChanged = true;
      } else {
        final previous = existing.value;
        if (previous != dto) {
          if (previous.title != dto.title) {
            _lowercaseTitleById[dto.id] = dto.title.toLowerCase();
          }
          if (!visibleInputsChanged && _affectsVisibleList(previous, dto)) {
            visibleInputsChanged = true;
          }
          if (!summaryChanged && _affectsSummary(previous, dto)) {
            summaryChanged = true;
          }
          existing.value = dto;
        }
      }
    }

    if (summaryChanged) {
      _recomputeSummary(downloads: downloads);
    }

    if (structureChanged) {
      _itemIds = nextIds;
      _scheduleStorageAndReadRefresh(forceRefresh: false);
    }
    if (visibleInputsChanged) {
      _invalidateVisibleCache();
    }
    final selectionChanged = _pruneSelection();
    final nextVisible = _ensureVisibleCache();
    final visibleChanged = !listEquals(prevVisible, nextVisible);

    if ((structureChanged || selectionChanged || visibleChanged) &&
        triggerSetStateOnStructureChange &&
        mounted) {
      setState(() {});
    }
  }

  void _recomputeSummary({Iterable<ComicDownloadDto>? downloads}) {
    _summaryNotifier.value = _DownloadListSummary.fromList(
      downloads ?? _itemNotifiers.values.map((n) => n.value),
      readIds: _readDownloadIds,
      sizeBytesById: _sizeBytesNotifier.value,
    );
  }

  void _scheduleStorageAndReadRefresh({bool forceRefresh = false}) {
    _storageScanForceRefresh = _storageScanForceRefresh || forceRefresh;
    if (_storageScanScheduled) {
      return;
    }
    _storageScanScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _storageScanScheduled = false;
      if (!mounted) {
        return;
      }
      final shouldForce = _storageScanForceRefresh;
      _storageScanForceRefresh = false;
      unawaited(_refreshStorageAndReadState(forceRefresh: shouldForce));
    });
  }

  Future<void> _refreshStorageAndReadState({bool forceRefresh = false}) async {
    final seq = ++_storageScanSeq;
    final ids = List<int>.of(_itemIds);
    if (ids.isEmpty) {
      _readDownloadIds = const <int>{};
      _sizeBytesNotifier.value = const <int, int>{};
      _invalidateVisibleCache();
      _recomputeSummary();
      return;
    }

    Map<int, int>? sizeMap = _sizeBytesNotifier.value;
    Set<int> readIds = _readDownloadIds;

    try {
      final sizeFuture = widget._loadDownloadSizesForTest != null
          ? widget._loadDownloadSizesForTest!(ids)
          : (widget._loadDownloadsForTest != null
                ? Future<Map<int, int>>.value(const <int, int>{})
                : methods.downloadSizeBytesByIds(
                    ids,
                    forceRefresh: forceRefresh,
                  ));
      final readFuture = widget._loadReadDownloadIdsForTest != null
          ? widget._loadReadDownloadIdsForTest!(ids)
          : (widget._loadDownloadsForTest != null
                ? Future<Set<int>>.value(const <int>{})
                : methods.finishedReadDownloadIds(ids: ids));
      final results = await Future.wait<Object>(<Future<Object>>[
        sizeFuture,
        readFuture,
      ]);
      sizeMap = Map<int, int>.unmodifiable(results[0] as Map<int, int>);
      readIds = Set<int>.unmodifiable(results[1] as Set<int>);
    } catch (_) {
      // Keep UI responsive when storage is unavailable (e.g. isolated tests).
      return;
    }

    if (!mounted || seq != _storageScanSeq) {
      return;
    }

    final prevVisible = _ensureVisibleCache();
    final readIdsChanged = !setEquals(_readDownloadIds, readIds);
    final sizeMapChanged = !mapEquals(_sizeBytesNotifier.value, sizeMap);
    _readDownloadIds = readIds;
    _sizeBytesNotifier.value = sizeMap;
    if ((readIdsChanged &&
            _viewMode == DownloadListViewMode.all &&
            _statusFilter == DownloadStatusFilter.readCleanup) ||
        (sizeMapChanged && _sortOrder == DownloadSortOrder.size)) {
      _invalidateVisibleCache();
    }
    _recomputeSummary();
    final nextVisible = _ensureVisibleCache();
    if (!listEquals(prevVisible, nextVisible) && mounted) {
      setState(() {});
    }
  }

  void _setItemActionBusy(int comicId, bool busy) {
    final next = Set<int>.of(_busyActionIdsNotifier.value);
    if (busy) {
      next.add(comicId);
    } else {
      next.remove(comicId);
    }
    _busyActionIdsNotifier.value = next;
  }

  Future<void> _retrySingleFailedItem(ComicDownloadDto item) async {
    final latest = _itemNotifiers[item.id]?.value ?? item;
    if (!_isRetryableFailed(latest)) {
      return;
    }
    if (_busyActionIdsNotifier.value.contains(latest.id)) {
      return;
    }

    _setItemActionBusy(latest.id, true);
    try {
      final retryItem = widget._retryFailedItemForTest;
      if (retryItem != null) {
        await retryItem(latest);
      } else {
        final targetHost = host_config.activeHostOrNull() ?? latest.host;
        await downloads_backend.pushToDownloads(
          host: targetHost,
          comics: <ComicSimple>[
            ComicSimple(
              id: latest.id,
              cover: latest.cover,
              title: latest.title,
              favouriteId: 0,
            ),
          ],
        );
      }
      if (!mounted) return;
      defaultToast(context, '已重试《${ccConvert(latest.title)}》（保留已下页面）');
      await _refreshList();
    } catch (_) {
      if (!mounted) return;
      defaultToast(context, '重试失败，请稍后再试');
    } finally {
      if (mounted) {
        _setItemActionBusy(latest.id, false);
      }
    }
  }

  Future<void> _confirmAndRetryAllFailed() async {
    final failedCount = _summaryNotifier.value.failedCount;
    if (failedCount <= 0 || _retryingAllFailed) {
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) {
        return AlertDialog(
          title: const Text('重试全部失败任务'),
          content: Text(
            '将仅重试当前 $failedCount 个失败项（已下载页面会保留），不影响已完成或下载中的任务。确定继续吗？',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('确定重试'),
            ),
          ],
        );
      },
    );

    if (confirmed != true || !mounted) {
      return;
    }
    final latestFailedCount = _summaryNotifier.value.failedCount;
    if (latestFailedCount <= 0) {
      return;
    }

    setState(() {
      _retryingAllFailed = true;
    });
    try {
      final resetFn =
          widget._resetFailedDownloadsForTest ?? () => methods.resetDownload();
      await resetFn();
      if (!mounted) return;
      defaultToast(context, '已重试 $latestFailedCount 个失败任务（保留已下页面）');
      await _refreshList();
    } catch (_) {
      if (!mounted) return;
      defaultToast(context, '重试失败任务时出错，请稍后再试');
    } finally {
      if (mounted) {
        setState(() {
          _retryingAllFailed = false;
        });
      }
    }
  }

  Future<void> _confirmAndDelete(ComicDownloadDto item) async {
    final latest = _itemNotifiers[item.id]?.value ?? item;
    if (latest.deleting || _busyActionIdsNotifier.value.contains(latest.id)) {
      return;
    }

    final confirmed = await confirmDeleteDownloadDialog(
      context,
      message: '确定要删除《${ccConvert(latest.title)}》的本地下载文件吗？删除后需重新下载才能离线阅读。',
    );

    if (!confirmed || !mounted) {
      return;
    }

    _setItemActionBusy(latest.id, true);
    try {
      final deleteFn =
          widget._deleteDownloadForTest ??
          (int id) => methods.deleteDownloadById(id);
      await deleteFn(latest.id);
      if (!mounted) return;
      defaultToast(context, '已删除《${ccConvert(latest.title)}》');
      await _refreshList();
    } catch (_) {
      if (!mounted) return;
      defaultToast(context, '删除下载失败，请稍后再试');
    } finally {
      if (mounted) {
        _setItemActionBusy(latest.id, false);
      }
    }
  }

  void _openOnlineDetail(
    ComicDownloadDto e, {
    ComicDetailCoverSourceHandle? coverHandle,
  }) {
    pushComicDetailRoute<void>(
      context,
      source: coverHandle,
      builder: (BuildContext context) {
        return ComicInfoScreen(
          ComicSimple(id: e.id, cover: e.cover, title: e.title, favouriteId: 0),
        );
      },
    );
  }

  void _openOfflineOrOnlineDetail(
    ComicDownloadDto e, {
    ComicDetailCoverSourceHandle? coverHandle,
  }) {
    if (e.deleting || !e.fetchedInfo || !e.fetchPage) {
      defaultToast(context, "此下载还未获取漫画信息\n已跳转到在线页面");
      _openOnlineDetail(e, coverHandle: coverHandle);
    } else {
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (BuildContext context) {
            return DownloadInfoScreen(e);
          },
        ),
      );
    }
  }

  Future<void> _pauseSingleItem(ComicDownloadDto item) async {
    final latest = _itemNotifiers[item.id]?.value ?? item;
    if (!_isPausable(latest)) {
      return;
    }
    if (_busyActionIdsNotifier.value.contains(latest.id)) {
      return;
    }

    _setItemActionBusy(latest.id, true);
    try {
      final pauseFn =
          widget._pauseDownloadForTest ??
          (int id) => methods.pauseDownloadById(id);
      await pauseFn(latest.id);
      if (!mounted) return;
      defaultToast(context, '已暂停《${ccConvert(latest.title)}》');
      await _refreshList();
    } catch (_) {
      if (!mounted) return;
      defaultToast(context, '暂停下载失败，请稍后再试');
    } finally {
      if (mounted) {
        _setItemActionBusy(latest.id, false);
      }
    }
  }

  Future<void> _resumeSingleItem(ComicDownloadDto item) async {
    final latest = _itemNotifiers[item.id]?.value ?? item;
    if (!_isResumable(latest)) {
      return;
    }
    if (_busyActionIdsNotifier.value.contains(latest.id)) {
      return;
    }

    _setItemActionBusy(latest.id, true);
    try {
      final resumeFn =
          widget._resumeDownloadForTest ??
          (int id) => methods.resumeDownloadById(id);
      await resumeFn(latest.id);
      if (!mounted) return;
      defaultToast(context, '已继续《${ccConvert(latest.title)}》');
      await _refreshList();
    } catch (_) {
      if (!mounted) return;
      defaultToast(context, '继续下载失败，请稍后再试');
    } finally {
      if (mounted) {
        _setItemActionBusy(latest.id, false);
      }
    }
  }

  Future<void> _toggleGlobalPauseResume(bool shouldPause) async {
    if (_globalQueueActionBusy) {
      return;
    }
    setState(() {
      _globalQueueActionBusy = true;
    });
    try {
      if (shouldPause) {
        final pauseAllFn =
            widget._pauseAllDownloadsForTest ??
            () => methods.pauseAllDownloads();
        await pauseAllFn();
        if (!mounted) return;
        defaultToast(context, '已暂停全部下载');
      } else {
        final resumeAllFn =
            widget._resumePausedDownloadsForTest ??
            () => methods.resumePausedDownloads();
        await resumeAllFn();
        if (!mounted) return;
        defaultToast(context, '已继续全部暂停的下载');
      }
      await _refreshList();
    } catch (_) {
      if (!mounted) return;
      defaultToast(context, shouldPause ? '暂停全部下载失败，请稍后再试' : '继续全部下载失败，请稍后再试');
    } finally {
      if (mounted) {
        setState(() {
          _globalQueueActionBusy = false;
        });
      }
    }
  }

  void _enterSelectionMode(int comicId) {
    final dto = _itemNotifiers[comicId]?.value;
    if (dto == null || dto.deleting) {
      return;
    }
    setState(() {
      _selectionMode = true;
      _selectedIds.add(comicId);
    });
  }

  void _exitSelectionMode() {
    if (!_selectionMode && _selectedIds.isEmpty) {
      return;
    }
    setState(() {
      _selectionMode = false;
      _selectedIds.clear();
    });
  }

  void _toggleSelectionItem(int comicId) {
    final dto = _itemNotifiers[comicId]?.value;
    if (dto == null || dto.deleting) {
      return;
    }
    setState(() {
      if (_selectedIds.contains(comicId)) {
        _selectedIds.remove(comicId);
      } else {
        _selectedIds.add(comicId);
      }
    });
  }

  void _toggleSelectAllVisible(List<int> visibleIds) {
    final selectableVisible = visibleIds
        .where((id) {
          final dto = _itemNotifiers[id]?.value;
          return dto != null && !dto.deleting;
        })
        .toList(growable: false);
    if (selectableVisible.isEmpty) {
      return;
    }
    final allSelected = selectableVisible.every(_selectedIds.contains);
    setState(() {
      if (allSelected) {
        _selectedIds.removeAll(selectableVisible);
      } else {
        _selectedIds.addAll(selectableVisible);
      }
    });
  }

  Future<void> _onReorderQueue(
    List<int> visibleIds,
    int oldIndex,
    int newIndex,
  ) async {
    if (!_canDragReorder) return;
    if (newIndex > oldIndex) {
      newIndex -= 1;
    }
    if (oldIndex == newIndex ||
        oldIndex < 0 ||
        newIndex < 0 ||
        oldIndex >= visibleIds.length ||
        newIndex >= visibleIds.length) {
      return;
    }

    final reordered = List<int>.of(visibleIds);
    final movedId = reordered.removeAt(oldIndex);
    reordered.insert(newIndex, movedId);

    // Optimistically update local queueOrder values so the list stays in its
    // new order immediately without visual jump.
    for (var i = 0; i < reordered.length; i++) {
      final notifier = _itemNotifiers[reordered[i]];
      if (notifier != null) {
        final cur = notifier.value;
        notifier.value = ComicDownloadDto(
          host: cur.host,
          id: cur.id,
          cover: cur.cover,
          title: cur.title,
          status: cur.status,
          coverDownload: cur.coverDownload,
          fetchedInfo: cur.fetchedInfo,
          fetchPage: cur.fetchPage,
          pageCount: cur.pageCount,
          pageDown: cur.pageDown,
          deleting: cur.deleting,
          coverPath: cur.coverPath,
          lastErrorCode: cur.lastErrorCode,
          lastErrorMessage: cur.lastErrorMessage,
          lastErrorHost: cur.lastErrorHost,
          queueOrder: i + 1,
          createdAt: cur.createdAt,
        );
      }
    }
    _invalidateVisibleCache();
    setState(() {});

    try {
      final reorderFn =
          widget._reorderDownloadQueueForTest ?? methods.reorderDownloadQueue;
      await reorderFn(reordered);
    } catch (_) {
      if (!mounted) return;
      defaultToast(context, '调整下载队列顺序失败，请稍后再试');
      await _refreshList();
    }
  }

  Future<void> _moveItemToTop(ComicDownloadDto item) async {
    final latest = _itemNotifiers[item.id]?.value ?? item;
    if (!_isQueueItem(latest) ||
        _busyActionIdsNotifier.value.contains(latest.id)) {
      return;
    }
    _setItemActionBusy(latest.id, true);
    try {
      final moveFn =
          widget._moveDownloadToTopForTest ?? methods.moveDownloadToTop;
      await moveFn(latest.id);
      if (!mounted) return;
      defaultToast(context, '已将《${ccConvert(latest.title)}》移至队首');
      await _refreshList();
    } catch (_) {
      if (!mounted) return;
      defaultToast(context, '移至队首失败，请稍后再试');
    } finally {
      if (mounted) {
        _setItemActionBusy(latest.id, false);
      }
    }
  }

  Future<void> _moveItemToBottom(ComicDownloadDto item) async {
    final latest = _itemNotifiers[item.id]?.value ?? item;
    if (!_isQueueItem(latest) ||
        _busyActionIdsNotifier.value.contains(latest.id)) {
      return;
    }
    _setItemActionBusy(latest.id, true);
    try {
      final moveFn =
          widget._moveDownloadToBottomForTest ?? methods.moveDownloadToBottom;
      await moveFn(latest.id);
      if (!mounted) return;
      defaultToast(context, '已将《${ccConvert(latest.title)}》移至队尾');
      await _refreshList();
    } catch (_) {
      if (!mounted) return;
      defaultToast(context, '移至队尾失败，请稍后再试');
    } finally {
      if (mounted) {
        _setItemActionBusy(latest.id, false);
      }
    }
  }

  Future<void> _bulkPauseSelected(List<int> targetIds) async {
    if (targetIds.isEmpty || _bulkActionBusy) return;
    setState(() {
      _activeBulkAction = _BulkActionType.pause;
    });
    try {
      final bulkPauseFn = widget._pauseDownloadsForTest;
      if (bulkPauseFn != null) {
        await bulkPauseFn(targetIds);
      } else if (widget._pauseDownloadForTest != null) {
        for (final id in targetIds) {
          await widget._pauseDownloadForTest!(id);
        }
      } else {
        await methods.pauseDownloadsByIds(targetIds);
      }
      if (!mounted) return;
      _exitSelectionMode();
      defaultToast(context, '已暂停 ${targetIds.length} 项下载');
      await _refreshList();
    } catch (_) {
      if (!mounted) return;
      defaultToast(context, '批量暂停失败，请稍后再试');
    } finally {
      if (mounted) {
        setState(() {
          _activeBulkAction = null;
        });
      }
    }
  }

  Future<void> _bulkResumeSelected(List<int> targetIds) async {
    if (targetIds.isEmpty || _bulkActionBusy) return;
    setState(() {
      _activeBulkAction = _BulkActionType.resume;
    });
    try {
      final bulkResumeFn = widget._resumeDownloadsForTest;
      if (bulkResumeFn != null) {
        await bulkResumeFn(targetIds);
      } else if (widget._resumeDownloadForTest != null) {
        for (final id in targetIds) {
          await widget._resumeDownloadForTest!(id);
        }
      } else {
        await methods.resumeDownloadsByIds(targetIds);
      }
      if (!mounted) return;
      _exitSelectionMode();
      defaultToast(context, '已继续 ${targetIds.length} 项下载');
      await _refreshList();
    } catch (_) {
      if (!mounted) return;
      defaultToast(context, '批量继续失败，请稍后再试');
    } finally {
      if (mounted) {
        setState(() {
          _activeBulkAction = null;
        });
      }
    }
  }

  Future<void> _bulkRetrySelected(List<ComicDownloadDto> targetItems) async {
    if (targetItems.isEmpty || _bulkActionBusy) return;
    setState(() {
      _activeBulkAction = _BulkActionType.retry;
    });
    try {
      final retryItem = widget._retryFailedItemForTest;
      if (retryItem != null) {
        for (final item in targetItems) {
          await retryItem(item);
        }
      } else {
        final activeMirror = host_config.activeHostOrNull();
        final groupedByHost = <String, List<ComicSimple>>{};
        for (final item in targetItems) {
          final targetHost = activeMirror ?? item.host;
          groupedByHost
              .putIfAbsent(targetHost, () => <ComicSimple>[])
              .add(
                ComicSimple(
                  id: item.id,
                  cover: item.cover,
                  title: item.title,
                  favouriteId: 0,
                ),
              );
        }
        final pushFn =
            widget._pushToDownloadsForTest ??
            (String h, List<ComicSimple> c) =>
                downloads_backend.pushToDownloads(host: h, comics: c);
        for (final entry in groupedByHost.entries) {
          await pushFn(entry.key, entry.value);
        }
      }
      if (!mounted) return;
      _exitSelectionMode();
      defaultToast(context, '已重试 ${targetItems.length} 个失败任务（保留已下页面）');
      await _refreshList();
    } catch (_) {
      if (!mounted) return;
      defaultToast(context, '批量重试失败，请稍后再试');
    } finally {
      if (mounted) {
        setState(() {
          _activeBulkAction = null;
        });
      }
    }
  }

  Future<void> _deleteDownloadsByIds(List<int> ids) async {
    final bulkDeleteFn = widget._deleteDownloadsForTest;
    if (bulkDeleteFn != null) {
      await bulkDeleteFn(ids);
    } else if (widget._deleteDownloadForTest != null) {
      for (final id in ids) {
        await widget._deleteDownloadForTest!(id);
      }
    } else {
      await methods.deleteDownloadsByIds(ids);
    }
  }

  Future<void> _confirmAndBulkDeleteSelected(List<int> targetIds) async {
    if (targetIds.isEmpty || _bulkActionBusy) return;
    final sizeMap = _sizeBytesNotifier.value;
    var selectedBytes = 0;
    if (sizeMap != null) {
      for (final id in targetIds) {
        final bytes = sizeMap[id];
        if (bytes != null && bytes > 0) {
          selectedBytes += bytes;
        }
      }
    }
    final sizeHint = sizeMap != null
        ? '（共 ${formatImageCacheSize(selectedBytes)}）'
        : '';
    final confirmed = await confirmDeleteDownloadDialog(
      context,
      message: '确定要删除选中的 ${targetIds.length} 项本地下载文件$sizeHint吗？删除后需重新下载才能离线阅读。',
    );

    if (!confirmed || !mounted) {
      return;
    }

    setState(() {
      _activeBulkAction = _BulkActionType.delete;
    });
    try {
      await _deleteDownloadsByIds(targetIds);
      if (!mounted) return;
      _exitSelectionMode();
      defaultToast(context, '已删除 ${targetIds.length} 项下载');
      await _refreshList();
    } catch (_) {
      if (!mounted) return;
      defaultToast(context, '批量删除失败，请稍后再试');
    } finally {
      if (mounted) {
        setState(() {
          _activeBulkAction = null;
        });
      }
    }
  }

  Future<void> _switchMirrorInline() async {
    final picker = widget._chooseHostForTest ?? host_config.chooseHost;
    final changed = await picker(context);
    if (!mounted) return;
    if (changed) {
      setState(() {});
    }
  }

  void _allowMobileDownloadsOnce() {
    final overrideFn =
        widget._allowMobileDownloadsOnceForTest ??
        downloads_backend.allowMobileDownloadsOnce;
    overrideFn();
    if (mounted) {
      defaultToast(context, '已放行本次移动数据下载');
    }
  }

  Future<void> _bulkExportSelected(
    List<int> completedIds,
    int skippedCount,
  ) async {
    if (completedIds.isEmpty || _bulkActionBusy) return;
    _exitSelectionMode();
    if (skippedCount > 0) {
      defaultToast(
        context,
        '已跳过 $skippedCount 项未完成下载，将导出 ${completedIds.length} 项已完成漫画',
      );
    }
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) {
          return ExportingScreen(completedIds);
        },
      ),
    );
  }

  void _clearSearchQuery() {
    _searchController.clear();
    var removedSelections = 0;
    setState(() {
      _searchQuery = '';
      _invalidateVisibleCache();
      removedSelections = _pruneSelectionToVisible();
    });
    if (removedSelections > 0 && mounted) {
      defaultToast(context, '筛选变更，已取消选中 $removedSelections 项不可见下载');
    }
  }

  void _clearFilters() {
    _searchController.clear();
    final hasQueueItems = _itemNotifiers.values.any(
      (notifier) => _isQueueItem(notifier.value),
    );
    var removedSelections = 0;
    setState(() {
      _searchQuery = '';
      _statusFilter = DownloadStatusFilter.all;
      if (_viewMode == DownloadListViewMode.activeQueue && !hasQueueItems) {
        _viewMode = DownloadListViewMode.all;
      }
      _invalidateVisibleCache();
      removedSelections = _pruneSelectionToVisible();
    });
    if (removedSelections > 0 && mounted) {
      defaultToast(context, '筛选变更，已取消选中 $removedSelections 项不可见下载');
    }
  }

  void _openStorageSettings() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) =>
            const SettingsCategoryScreen(category: SettingsCategory.storage),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final visibleIds = _ensureVisibleCache();
    return PopScope(
      canPop: !_selectionMode,
      onPopInvokedWithResult: (bool didPop, Object? _) {
        if (!didPop && _selectionMode) {
          _exitSelectionMode();
        }
      },
      child: Scaffold(
        appBar: _selectionMode
            ? _buildSelectionAppBar(visibleIds)
            : _buildNormalAppBar(),
        body: _buildBody(visibleIds),
        bottomNavigationBar: _selectionMode
            ? _buildBulkActionBar(visibleIds)
            : null,
      ),
    );
  }

  PreferredSizeWidget _buildNormalAppBar() {
    return AppBar(
      title: const Text("下载"),
      actions: [
        ValueListenableBuilder<_DownloadListSummary>(
          valueListenable: _summaryNotifier,
          builder: (context, summary, _) {
            final canPauseAll = summary.activeCount > 0;
            final canResumeAll = !canPauseAll && summary.pausedCount > 0;
            if (!canPauseAll && !canResumeAll) {
              return const SizedBox.shrink();
            }
            return IconButton(
              key: downloadsGlobalPauseResumeButtonKey,
              tooltip: canPauseAll ? '全部暂停' : '全部继续',
              onPressed: _globalQueueActionBusy
                  ? null
                  : () => _toggleGlobalPauseResume(canPauseAll),
              icon: _globalQueueActionBusy
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Icon(
                      canPauseAll
                          ? Icons.pause_circle_outline
                          : Icons.play_circle_outline,
                    ),
            );
          },
        ),
        exportScreenButton(),
        threadCountButton(),
        IconButton(
          key: downloadsRefreshButtonKey,
          tooltip: '刷新列表',
          onPressed: _refreshList,
          icon: const Icon(Icons.refresh),
        ),
      ],
    );
  }

  PreferredSizeWidget _buildSelectionAppBar(List<int> visibleIds) {
    final selectableVisible = visibleIds
        .where((id) {
          final dto = _itemNotifiers[id]?.value;
          return dto != null && !dto.deleting;
        })
        .toList(growable: false);
    final allVisibleSelected =
        selectableVisible.isNotEmpty &&
        selectableVisible.every(_selectedIds.contains);

    return AppBar(
      leading: IconButton(
        key: downloadsExitSelectionButtonKey,
        tooltip: '退出多选',
        onPressed: _bulkActionBusy ? null : _exitSelectionMode,
        icon: const Icon(Icons.close),
      ),
      title: Text('已选 ${_selectedIds.length} 项'),
      actions: [
        TextButton(
          key: downloadsSelectAllVisibleButtonKey,
          onPressed: _bulkActionBusy || selectableVisible.isEmpty
              ? null
              : () => _toggleSelectAllVisible(visibleIds),
          child: Text(allVisibleSelected ? '取消全选' : '全选'),
        ),
      ],
    );
  }

  Widget _buildBulkActionBar(List<int> visibleIds) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final visibleIdSet = visibleIds.toSet();

    final pendingIds = <int>[];
    final pausedIds = <int>[];
    final failedItems = <ComicDownloadDto>[];
    final completedIds = <int>[];
    final deletableIds = <int>[];

    for (final id in _selectedIds) {
      if (!visibleIdSet.contains(id)) continue;
      final dto = _itemNotifiers[id]?.value;
      if (dto == null || dto.deleting) continue;
      deletableIds.add(id);
      if (_isPausable(dto)) {
        pendingIds.add(id);
      } else if (_isResumable(dto)) {
        pausedIds.add(id);
      } else if (_isRetryableFailed(dto)) {
        failedItems.add(dto);
      } else if (_isExportableCompleted(dto)) {
        completedIds.add(id);
      }
    }
    final skippedForExportCount = deletableIds.length - completedIds.length;

    Widget actionButton({
      required Key buttonKey,
      required _BulkActionType actionType,
      required IconData icon,
      required String label,
      required String busyLabel,
      required VoidCallback? onPressed,
      Color? foregroundColor,
    }) {
      final isBusy = _activeBulkAction == actionType;
      final activeColor = foregroundColor ?? colorScheme.primary;
      return Expanded(
        child: TextButton(
          key: buttonKey,
          onPressed: onPressed,
          style: TextButton.styleFrom(
            foregroundColor: foregroundColor,
            disabledForegroundColor: isBusy ? activeColor : null,
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              isBusy
                  ? SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: activeColor,
                      ),
                    )
                  : Icon(icon, size: 20),
              const SizedBox(height: 2),
              Text(
                isBusy ? busyLabel : label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelMedium,
              ),
            ],
          ),
        ),
      );
    }

    return Material(
      key: downloadsBulkActionBarKey,
      elevation: 3,
      color: colorScheme.surfaceContainer,
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_bulkActionBusy)
              const LinearProgressIndicator(minHeight: 2)
            else
              Divider(height: 1, thickness: 1, color: theme.dividerColor),
            Row(
              children: [
                actionButton(
                  buttonKey: downloadsBulkPauseButtonKey,
                  actionType: _BulkActionType.pause,
                  icon: Icons.pause,
                  label: '暂停',
                  busyLabel: '暂停中…',
                  onPressed: _bulkActionBusy || pendingIds.isEmpty
                      ? null
                      : () => _bulkPauseSelected(pendingIds),
                ),
                actionButton(
                  buttonKey: downloadsBulkResumeButtonKey,
                  actionType: _BulkActionType.resume,
                  icon: Icons.play_arrow,
                  label: '继续',
                  busyLabel: '继续中…',
                  onPressed: _bulkActionBusy || pausedIds.isEmpty
                      ? null
                      : () => _bulkResumeSelected(pausedIds),
                ),
                actionButton(
                  buttonKey: downloadsBulkRetryButtonKey,
                  actionType: _BulkActionType.retry,
                  icon: Icons.replay,
                  label: '重试',
                  busyLabel: '重试中…',
                  onPressed: _bulkActionBusy || failedItems.isEmpty
                      ? null
                      : () => _bulkRetrySelected(failedItems),
                ),
                actionButton(
                  buttonKey: downloadsBulkExportButtonKey,
                  actionType: _BulkActionType.export,
                  icon: Icons.sim_card_download_outlined,
                  label: '导出',
                  busyLabel: '导出中…',
                  onPressed: _bulkActionBusy || completedIds.isEmpty
                      ? null
                      : () => _bulkExportSelected(
                          completedIds,
                          skippedForExportCount,
                        ),
                ),
                actionButton(
                  buttonKey: downloadsBulkDeleteButtonKey,
                  actionType: _BulkActionType.delete,
                  icon: Icons.delete_outline,
                  label: '删除',
                  busyLabel: '正在删除…',
                  foregroundColor: colorScheme.error,
                  onPressed: _bulkActionBusy || deletableIds.isEmpty
                      ? null
                      : () => _confirmAndBulkDeleteSelected(deletableIds),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBody(List<int> visibleIds) {
    if (!_hasLoaded) {
      if (_loadError != null) {
        return ContentError(
          error: _loadError,
          stackTrace: _loadStackTrace,
          onRefresh: _loadInitial,
          allowSwitchMirror: false,
        );
      }
      if (_loading) {
        return const ContentLoading(label: '加载中');
      }
    }

    if (_itemIds.isEmpty) {
      return _buildEmptyState();
    }

    final itemIndices = _cachedVisibleItemIndices;
    final showQueueSearchPausedHint =
        _viewMode == DownloadListViewMode.activeQueue &&
        _searchQuery.trim().isNotEmpty;

    return RefreshIndicator(
      onRefresh: _refreshList,
      child: CustomScrollView(
        cacheExtent: 500,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverToBoxAdapter(child: _buildSearchAndFilterBar()),
          SliverToBoxAdapter(
            child: ValueListenableBuilder<bool>(
              valueListenable: _waitingForWifiListenable,
              builder: (context, waitingForWifi, _) {
                if (!waitingForWifi) {
                  return const SizedBox.shrink();
                }
                return _buildWifiWaitingBanner(context);
              },
            ),
          ),
          SliverToBoxAdapter(
            child: ValueListenableBuilder<_DownloadListSummary>(
              valueListenable: _summaryNotifier,
              builder: (context, summary, _) {
                if (summary.failedCount <= 0) {
                  return const SizedBox.shrink();
                }
                return _buildFailedBanner(context, summary);
              },
            ),
          ),
          if (showQueueSearchPausedHint)
            SliverToBoxAdapter(child: _buildQueueSearchPausedHint()),
          if (visibleIds.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child:
                  _viewMode == DownloadListViewMode.activeQueue &&
                      _searchQuery.trim().isEmpty
                  ? _buildQueueEmptyState()
                  : _buildFilteredEmptyState(),
            )
          else if (_canDragReorder)
            SliverReorderableList(
              itemCount: visibleIds.length,
              onReorder: (int oldIndex, int newIndex) {
                unawaited(_onReorderQueue(visibleIds, oldIndex, newIndex));
              },
              proxyDecorator:
                  (Widget child, int index, Animation<double> animation) {
                    final disableAnimations = MediaQuery.disableAnimationsOf(
                      context,
                    );
                    final elevation = disableAnimations ? 4.0 : 6.0;
                    return Material(
                      elevation: elevation,
                      color: Theme.of(context).colorScheme.surface,
                      child: child,
                    );
                  },
              itemBuilder: (BuildContext context, int index) {
                final id = visibleIds[index];
                final notifier = _itemNotifiers[id];
                if (notifier == null) {
                  return SizedBox.shrink(key: ValueKey<int>(id));
                }
                return ValueListenableBuilder<ComicDownloadDto>(
                  key: ValueKey<int>(id),
                  valueListenable: notifier,
                  builder: (BuildContext context, ComicDownloadDto dto, _) {
                    return _downloadCard(dto, dragIndex: index);
                  },
                );
              },
            )
          else
            SliverList(
              delegate: SliverChildBuilderDelegate(
                (BuildContext context, int index) {
                  final id = visibleIds[index];
                  final notifier = _itemNotifiers[id];
                  if (notifier == null) {
                    return const SizedBox.shrink();
                  }
                  return ValueListenableBuilder<ComicDownloadDto>(
                    key: ValueKey<int>(id),
                    valueListenable: notifier,
                    builder: (BuildContext context, ComicDownloadDto dto, _) {
                      return _downloadCard(dto);
                    },
                  );
                },
                childCount: visibleIds.length,
                findChildIndexCallback: (key) => itemIndices[key],
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _openReadCleanupSheet() async {
    final candidates = <ComicDownloadDto>[];
    for (final id in _itemIds) {
      final dto = _itemNotifiers[id]?.value;
      if (dto != null &&
          !dto.deleting &&
          dto.status == downloads_backend.downloadStatusSuccess &&
          _readDownloadIds.contains(dto.id)) {
        candidates.add(dto);
      }
    }
    final sizeMap = _sizeBytesNotifier.value ?? const <int, int>{};
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (BuildContext sheetContext) {
        return _ReadCleanupBottomSheet(
          candidates: candidates,
          sizeBytesById: sizeMap,
          onOpenAutoDeleteSettings: () {
            Navigator.of(sheetContext).pop();
            _openStorageSettings();
          },
          onConfirmDelete: (List<int> selectedIds, int reclaimBytes) async {
            await _deleteDownloadsByIds(selectedIds);
            if (!mounted) return;
            defaultToast(
              context,
              '已清理 ${selectedIds.length} 本已读下载，释放 ${formatImageCacheSize(reclaimBytes)}',
            );
            await _refreshList();
          },
        );
      },
    );
  }

  Widget _buildStorageSummaryBar() {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return ValueListenableBuilder<_DownloadListSummary>(
      valueListenable: _summaryNotifier,
      builder: (context, summary, _) {
        final totalBytes = summary.totalSizeBytes;
        final totalLabel = totalBytes != null
            ? formatImageCacheSize(totalBytes)
            : '计算中...';
        final reclaimBytes = summary.reclaimableSizeBytes;
        final readCount = summary.readCleanupCount;
        final reclaimRatio =
            (totalBytes != null && totalBytes > 0 && reclaimBytes > 0)
            ? (reclaimBytes / totalBytes).clamp(0.0, 1.0)
            : 0.0;
        final summaryLine = readCount > 0
            ? '离线下载 $totalLabel · 已读可释放 ${formatImageCacheSize(reclaimBytes)}'
            : '离线下载 $totalLabel · 暂无已读可清理';

        return Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
          child: Container(
            key: downloadsStorageSummaryBarKey,
            padding: const EdgeInsets.fromLTRB(10, 0, 6, 2),
            decoration: BoxDecoration(
              color: colorScheme.surfaceContainerLow,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        summaryLine,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurface,
                          fontWeight: FontWeight.w500,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                    IconButton(
                      key: downloadsStorageSettingsButtonKey,
                      tooltip: '下载与存储设置',
                      onPressed: _openStorageSettings,
                      icon: Icon(
                        Icons.settings_outlined,
                        size: 20,
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                    FilledButton.tonal(
                      key: downloadsReadCleanupButtonKey,
                      onPressed: readCount > 0 ? _openReadCleanupSheet : null,
                      style: FilledButton.styleFrom(
                        tapTargetSize: MaterialTapTargetSize.padded,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        minimumSize: const Size(0, 48),
                      ),
                      child: const Text('清理已读'),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                ClipRRect(
                  borderRadius: BorderRadius.circular(999),
                  child: LinearProgressIndicator(
                    value: reclaimRatio,
                    minHeight: 2,
                    color: colorScheme.primary,
                    backgroundColor: colorScheme.surfaceContainerHighest,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildSearchAndFilterBar() {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Material(
      color: colorScheme.surface,
      child: Container(
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: theme.dividerColor)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildStorageSummaryBar(),
            ValueListenableBuilder<_DownloadListSummary>(
              valueListenable: _summaryNotifier,
              builder: (context, summary, _) {
                final queueCount = summary.activeCount + summary.pausedCount;
                return Padding(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
                  child: Row(
                    children: [
                      Expanded(
                        child: ChoiceChip(
                          key: downloadsViewModeAllKey,
                          label: Center(
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.center,
                              child: Text(
                                '全部下载 (${summary.totalCount})',
                                maxLines: 1,
                                softWrap: false,
                              ),
                            ),
                          ),
                          selected: _viewMode == DownloadListViewMode.all,
                          materialTapTargetSize: MaterialTapTargetSize.padded,
                          onSelected: (_) =>
                              _setViewMode(DownloadListViewMode.all),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: ChoiceChip(
                          key: downloadsViewModeQueueKey,
                          label: Center(
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.center,
                              child: Text(
                                '下载队列 ($queueCount)',
                                maxLines: 1,
                                softWrap: false,
                              ),
                            ),
                          ),
                          selected:
                              _viewMode == DownloadListViewMode.activeQueue,
                          materialTapTargetSize: MaterialTapTargetSize.padded,
                          onSelected: (_) =>
                              _setViewMode(DownloadListViewMode.activeQueue),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: downloadsSearchFieldKey,
                      controller: _searchController,
                      onChanged: (value) {
                        if (_searchQuery == value) {
                          return;
                        }
                        var removedSelections = 0;
                        setState(() {
                          _searchQuery = value;
                          _invalidateVisibleCache();
                          removedSelections = _pruneSelectionToVisible();
                        });
                        if (removedSelections > 0 && mounted) {
                          defaultToast(
                            context,
                            '筛选变更，已取消选中 $removedSelections 项不可见下载',
                          );
                        }
                      },
                      textInputAction: TextInputAction.search,
                      decoration: InputDecoration(
                        isDense: true,
                        hintText: '搜索本地下载标题',
                        prefixIcon: const Icon(Icons.search, size: 18),
                        prefixIconConstraints: const BoxConstraints(
                          minWidth: 36,
                          minHeight: 36,
                        ),
                        suffixIcon: _searchQuery.isEmpty
                            ? null
                            : IconButton(
                                key: downloadsSearchClearButtonKey,
                                tooltip: '清除搜索',
                                icon: const Icon(Icons.clear, size: 18),
                                onPressed: _clearSearchQuery,
                              ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (_viewMode == DownloadListViewMode.activeQueue)
                    Container(
                      key: downloadsQueueOrderBadgeKey,
                      constraints: const BoxConstraints(minHeight: 48),
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      decoration: BoxDecoration(
                        color: colorScheme.surfaceContainerLow,
                        borderRadius: BorderRadius.circular(24),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.drag_indicator,
                            size: 16,
                            color: colorScheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            '队列顺序',
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    )
                  else
                    PopupMenuButton<DownloadSortOrder>(
                      key: downloadsSortButtonKey,
                      tooltip: '排序方式',
                      initialValue: _sortOrder,
                      onSelected: _setSortOrder,
                      itemBuilder: (context) =>
                          const <PopupMenuEntry<DownloadSortOrder>>[
                            PopupMenuItem<DownloadSortOrder>(
                              value: DownloadSortOrder.queueOrder,
                              child: Text('队列顺序'),
                            ),
                            PopupMenuItem<DownloadSortOrder>(
                              value: DownloadSortOrder.latestAdded,
                              child: Text('最新添加'),
                            ),
                            PopupMenuItem<DownloadSortOrder>(
                              value: DownloadSortOrder.title,
                              child: Text('按标题'),
                            ),
                            PopupMenuItem<DownloadSortOrder>(
                              value: DownloadSortOrder.size,
                              child: Text('按大小'),
                            ),
                          ],
                      child: Container(
                        constraints: const BoxConstraints(minHeight: 48),
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        decoration: BoxDecoration(
                          border: Border.all(color: theme.dividerColor),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.sort, size: 16),
                            const SizedBox(width: 4),
                            Text(
                              _sortOrderLabel(_sortOrder),
                              style: theme.textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
            if (_viewMode == DownloadListViewMode.all)
              ValueListenableBuilder<_DownloadListSummary>(
                valueListenable: _summaryNotifier,
                builder: (context, summary, _) {
                  Widget filterChip({
                    required Key chipKey,
                    required DownloadStatusFilter filter,
                    required String label,
                  }) {
                    return Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        key: chipKey,
                        label: Text(label),
                        selected: _statusFilter == filter,
                        materialTapTargetSize: MaterialTapTargetSize.padded,
                        onSelected: (selected) {
                          if (!selected && _statusFilter == filter) {
                            return;
                          }
                          if (_statusFilter == filter) {
                            return;
                          }
                          var removedSelections = 0;
                          setState(() {
                            _statusFilter = filter;
                            _invalidateVisibleCache();
                            removedSelections = _pruneSelectionToVisible();
                          });
                          if (removedSelections > 0 && mounted) {
                            defaultToast(
                              context,
                              '筛选变更，已取消选中 $removedSelections 项不可见下载',
                            );
                          }
                        },
                      ),
                    );
                  }

                  return SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.fromLTRB(12, 0, 4, 4),
                    child: Row(
                      children: [
                        filterChip(
                          chipKey: downloadsFilterAllChipKey,
                          filter: DownloadStatusFilter.all,
                          label: '全部 (${summary.totalCount})',
                        ),
                        filterChip(
                          chipKey: downloadsFilterActiveChipKey,
                          filter: DownloadStatusFilter.active,
                          label: '下载中 (${summary.activeCount})',
                        ),
                        filterChip(
                          chipKey: downloadsFilterPausedChipKey,
                          filter: DownloadStatusFilter.paused,
                          label: '已暂停 (${summary.pausedCount})',
                        ),
                        filterChip(
                          chipKey: downloadsFilterCompletedChipKey,
                          filter: DownloadStatusFilter.completed,
                          label: '已完成 (${summary.completedCount})',
                        ),
                        filterChip(
                          chipKey: downloadsFilterReadCleanupChipKey,
                          filter: DownloadStatusFilter.readCleanup,
                          label: '已读可清理 (${summary.readCleanupCount})',
                        ),
                        filterChip(
                          chipKey: downloadsFilterFailedChipKey,
                          filter: DownloadStatusFilter.failed,
                          label: '失败 (${summary.failedCount})',
                        ),
                      ],
                    ),
                  );
                },
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildQueueSearchPausedHint() {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Material(
      key: downloadsQueueSearchHintKey,
      color: colorScheme.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 2, 4, 2),
        child: Row(
          children: [
            Icon(
              Icons.info_outline,
              size: 16,
              color: colorScheme.onSurfaceVariant,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '搜索期间已暂停拖动排序',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            TextButton(
              key: downloadsQueueSearchClearButtonKey,
              onPressed: _clearSearchQuery,
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 48),
                tapTargetSize: MaterialTapTargetSize.padded,
              ),
              child: const Text('清除搜索'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildQueueEmptyState() {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Center(
      key: downloadsQueueEmptyStateKey,
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                color: colorScheme.surfaceContainerLow,
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.playlist_add_check,
                size: 36,
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 16),
            Text(
              '当前没有进行中的下载任务',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 6),
            Text(
              '进行中或已暂停的漫画会显示在这里',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 20),
            FilledButton.tonal(
              key: downloadsQueueEmptyActionButtonKey,
              onPressed: () => _setViewMode(DownloadListViewMode.all),
              style: FilledButton.styleFrom(
                minimumSize: const Size(0, 48),
                tapTargetSize: MaterialTapTargetSize.padded,
                padding: const EdgeInsets.symmetric(horizontal: 24),
              ),
              child: const Text('查看全部下载'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFilteredEmptyState() {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Center(
      key: downloadsFilteredEmptyStateKey,
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.filter_list_off,
              size: 48,
              color: colorScheme.onSurfaceVariant.withAlpha(150),
            ),
            const SizedBox(height: 12),
            Text('没有符合条件的下载', style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            FilledButton.tonal(
              key: downloadsClearFiltersButtonKey,
              onPressed: _clearFilters,
              style: FilledButton.styleFrom(
                minimumSize: const Size(0, 48),
                tapTargetSize: MaterialTapTargetSize.padded,
              ),
              child: const Text('清除筛选'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildWifiWaitingBanner(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Material(
      key: downloadsWifiWaitingBannerKey,
      color: colorScheme.secondaryContainer.withAlpha(150),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Icon(
                    Icons.wifi_off_outlined,
                    color: colorScheme.primary,
                    size: 20,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '等待 Wi-Fi 连接以继续下载',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                          color: colorScheme.onSecondaryContainer,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '已开启“仅在 Wi-Fi 下下载”，连接 Wi-Fi 后将自动继续',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSecondaryContainer.withAlpha(
                            200,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.tonal(
                  key: downloadsAllowMobileOnceButtonKey,
                  onPressed: _allowMobileDownloadsOnce,
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, 48),
                    tapTargetSize: MaterialTapTargetSize.padded,
                  ),
                  child: const Text('本次使用移动数据'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFailedBanner(
    BuildContext context,
    _DownloadListSummary summary,
  ) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final activeMirrorLabel = host_config.currentHost();
    final failedHostLabel = host_config.formatMirrorHostLabel(
      summary.sampleFailedHost,
    );
    final reasonText = summary.sampleFailedReason.isNotEmpty
        ? summary.sampleFailedReason
        : '仅重试失败项，已下载页面会保留';
    final mirrorSummary = failedHostLabel.isNotEmpty
        ? '失败分流：$failedHostLabel · 当前：$activeMirrorLabel'
        : '当前分流：$activeMirrorLabel';

    return Material(
      color: colorScheme.errorContainer.withAlpha(110),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Icon(
                    Icons.error_outline,
                    color: colorScheme.error,
                    size: 20,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '有 ${summary.failedCount} 项下载失败',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                          color: colorScheme.onErrorContainer,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '$reasonText · $mirrorSummary',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.onErrorContainer.withAlpha(205),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton(
                  key: downloadsSwitchMirrorButtonKey,
                  onPressed: _retryingAllFailed ? null : _switchMirrorInline,
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 48),
                    tapTargetSize: MaterialTapTargetSize.padded,
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    foregroundColor: colorScheme.onErrorContainer,
                    side: BorderSide(
                      color: colorScheme.error.withValues(alpha: 0.45),
                    ),
                  ),
                  child: const Text('切换分流'),
                ),
                FilledButton.tonal(
                  key: downloadsRetryAllFailedButtonKey,
                  onPressed: _retryingAllFailed
                      ? null
                      : _confirmAndRetryAllFailed,
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, 48),
                    tapTargetSize: MaterialTapTargetSize.padded,
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                  ),
                  child: _retryingAllFailed
                      ? const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                            SizedBox(width: 8),
                            Text('正在重试…'),
                          ],
                        )
                      : const Text('重试全部失败'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyState() {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return RefreshIndicator(
      onRefresh: _refreshList,
      child: LayoutBuilder(
        builder: (context, constraints) {
          return SingleChildScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: constraints.maxHeight),
              child: Center(
                key: downloadsEmptyStateKey,
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.download_for_offline_outlined,
                        size: 56,
                        color: colorScheme.onSurfaceVariant.withAlpha(150),
                      ),
                      const SizedBox(height: 12),
                      Text('暂无下载任务', style: theme.textTheme.titleMedium),
                      const SizedBox(height: 6),
                      Text(
                        '在漫画详情页或列表中选择下载，即可在此查看进度并离线阅读',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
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

  Widget _downloadCard(ComicDownloadDto e, {int? dragIndex}) {
    final isFailed = _isRetryableFailed(e);
    final isPausable = _isPausable(e);
    final isResumable = _isResumable(e);
    final isQueueMovable = _isQueueItem(e);
    final canOpenOffline = !e.deleting && e.fetchedInfo && e.fetchPage;
    final isSelected = _selectionMode && _selectedIds.contains(e.id);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return ComicDetailCoverProxySource(
      key: ValueKey<int>(e.id),
      borderRadius: kComicDetailCoverTargetRadius,
      builder:
          (BuildContext context, ComicDetailCoverSourceHandle coverHandle) {
            return InkWell(
              onTap: _selectionMode
                  ? (e.deleting ? null : () => _toggleSelectionItem(e.id))
                  : () =>
                        _openOfflineOrOnlineDetail(e, coverHandle: coverHandle),
              onLongPress: e.deleting
                  ? null
                  : () {
                      if (_selectionMode) {
                        _toggleSelectionItem(e.id);
                      } else {
                        _enterSelectionMode(e.id);
                      }
                    },
              child: ValueListenableBuilder<Map<int, int>?>(
                valueListenable: _sizeBytesNotifier,
                builder: (context, sizeMap, _) {
                  return DownloadInfoCard(
                    e,
                    selected: isSelected,
                    sizeBytes: sizeMap?[e.id],
                    footer: !_selectionMode && isFailed
                        ? ValueListenableBuilder<Set<int>>(
                            valueListenable: _busyActionIdsNotifier,
                            builder: (context, busyIds, _) {
                              final busy = busyIds.contains(e.id);
                              return Wrap(
                                spacing: 8,
                                runSpacing: 4,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  OutlinedButton.icon(
                                    key: Key('DOWNLOAD_RETRY_ITEM_${e.id}'),
                                    onPressed: busy
                                        ? null
                                        : () => _retrySingleFailedItem(e),
                                    style: OutlinedButton.styleFrom(
                                      tapTargetSize:
                                          MaterialTapTargetSize.padded,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 12,
                                      ),
                                      minimumSize: const Size(0, 48),
                                    ),
                                    icon: const Icon(Icons.replay, size: 16),
                                    label: const Text('重试此项'),
                                  ),
                                  Text(
                                    '仅重试该失败项，保留已下页面',
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              );
                            },
                          )
                        : null,
                    trailing: e.deleting
                        ? null
                        : _selectionMode
                        ? Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            child: Icon(
                              isSelected
                                  ? Icons.check_box
                                  : Icons.check_box_outline_blank,
                              color: isSelected
                                  ? colorScheme.primary
                                  : colorScheme.onSurfaceVariant,
                            ),
                          )
                        : Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              PopupMenuButton<_DownloadCardAction>(
                                key: Key('DOWNLOAD_MORE_MENU_${e.id}'),
                                tooltip: '更多操作',
                                onSelected: (action) {
                                  switch (action) {
                                    case _DownloadCardAction.openOfflineDetail:
                                      _openOfflineOrOnlineDetail(
                                        e,
                                        coverHandle: coverHandle,
                                      );
                                      break;
                                    case _DownloadCardAction.openOnlineDetail:
                                      _openOnlineDetail(
                                        e,
                                        coverHandle: coverHandle,
                                      );
                                      break;
                                    case _DownloadCardAction.moveToTop:
                                      _moveItemToTop(e);
                                      break;
                                    case _DownloadCardAction.moveToBottom:
                                      _moveItemToBottom(e);
                                      break;
                                    case _DownloadCardAction.pauseDownload:
                                      _pauseSingleItem(e);
                                      break;
                                    case _DownloadCardAction.resumeDownload:
                                      _resumeSingleItem(e);
                                      break;
                                    case _DownloadCardAction.retryFailed:
                                      _retrySingleFailedItem(e);
                                      break;
                                    case _DownloadCardAction.deleteDownload:
                                      _confirmAndDelete(e);
                                      break;
                                  }
                                },
                                itemBuilder: (context) {
                                  return <PopupMenuEntry<_DownloadCardAction>>[
                                    if (canOpenOffline)
                                      const PopupMenuItem<_DownloadCardAction>(
                                        value: _DownloadCardAction
                                            .openOfflineDetail,
                                        child: Text('离线详情'),
                                      ),
                                    const PopupMenuItem<_DownloadCardAction>(
                                      value:
                                          _DownloadCardAction.openOnlineDetail,
                                      child: Text('查看在线详情'),
                                    ),
                                    if (isQueueMovable)
                                      const PopupMenuItem<_DownloadCardAction>(
                                        value: _DownloadCardAction.moveToTop,
                                        child: Text('移至队首'),
                                      ),
                                    if (isQueueMovable)
                                      const PopupMenuItem<_DownloadCardAction>(
                                        value: _DownloadCardAction.moveToBottom,
                                        child: Text('移至队尾'),
                                      ),
                                    if (isPausable)
                                      const PopupMenuItem<_DownloadCardAction>(
                                        value:
                                            _DownloadCardAction.pauseDownload,
                                        child: Text('暂停下载'),
                                      ),
                                    if (isResumable)
                                      const PopupMenuItem<_DownloadCardAction>(
                                        value:
                                            _DownloadCardAction.resumeDownload,
                                        child: Text('继续下载'),
                                      ),
                                    if (isFailed)
                                      const PopupMenuItem<_DownloadCardAction>(
                                        value: _DownloadCardAction.retryFailed,
                                        child: Text('重试此失败项'),
                                      ),
                                    PopupMenuItem<_DownloadCardAction>(
                                      value: _DownloadCardAction.deleteDownload,
                                      child: Text(
                                        '删除下载',
                                        style: TextStyle(
                                          color: colorScheme.error,
                                        ),
                                      ),
                                    ),
                                  ];
                                },
                              ),
                              if (dragIndex != null)
                                ReorderableDragStartListener(
                                  index: dragIndex,
                                  child: SizedBox(
                                    key: Key('DOWNLOAD_DRAG_HANDLE_${e.id}'),
                                    width: 48,
                                    height: 48,
                                    child: Center(
                                      child: Icon(
                                        Icons.drag_handle,
                                        color: colorScheme.onSurfaceVariant,
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                  );
                },
              ),
            );
          },
    );
  }

  Widget threadCountButton() {
    return Builder(
      builder: (BuildContext context) {
        final foregroundColor =
            IconTheme.of(context).color ??
            Theme.of(context).appBarTheme.foregroundColor ??
            DefaultTextStyle.of(context).style.color ??
            Theme.of(context).colorScheme.onSurface;
        return TextButton(
          key: const Key('DOWNLOAD_THREAD_COUNT_BUTTON'),
          onPressed: () async {
            await chooseDownloadThread(context);
            if (mounted) setState(() {});
          },
          style: TextButton.styleFrom(
            foregroundColor: foregroundColor,
            minimumSize: const Size(0, kToolbarHeight),
            padding: const EdgeInsets.symmetric(horizontal: 12),
          ),
          child: Text("$downloadThreadCount线程"),
        );
      },
    );
  }

  Widget exportScreenButton() {
    return IconButton(
      key: downloadsExportButtonKey,
      tooltip: '导出已下载漫画',
      icon: const Icon(Icons.sim_card_download_outlined),
      onPressed: () async {
        Navigator.of(context).push(
          MaterialPageRoute(
            builder: (BuildContext context) {
              return const ExportsScreen();
            },
          ),
        );
      },
    );
  }
}

class _ReadCleanupBottomSheet extends StatefulWidget {
  final List<ComicDownloadDto> candidates;
  final Map<int, int> sizeBytesById;
  final VoidCallback onOpenAutoDeleteSettings;
  final Future<void> Function(List<int> selectedIds, int reclaimBytes)
  onConfirmDelete;

  const _ReadCleanupBottomSheet({
    required this.candidates,
    required this.sizeBytesById,
    required this.onOpenAutoDeleteSettings,
    required this.onConfirmDelete,
  });

  @override
  State<_ReadCleanupBottomSheet> createState() =>
      _ReadCleanupBottomSheetState();
}

class _ReadCleanupBottomSheetState extends State<_ReadCleanupBottomSheet> {
  late final Set<int> _checkedIds = widget.candidates
      .map((item) => item.id)
      .toSet();
  bool _deleting = false;

  int get _totalReclaimableBytes {
    var total = 0;
    for (final item in widget.candidates) {
      final bytes = widget.sizeBytesById[item.id] ?? 0;
      if (bytes > 0) {
        total += bytes;
      }
    }
    return total;
  }

  int get _selectedReclaimableBytes {
    var total = 0;
    for (final item in widget.candidates) {
      if (!_checkedIds.contains(item.id)) continue;
      final bytes = widget.sizeBytesById[item.id] ?? 0;
      if (bytes > 0) {
        total += bytes;
      }
    }
    return total;
  }

  void _toggleSelectAll() {
    if (_deleting || widget.candidates.isEmpty) {
      return;
    }
    setState(() {
      if (_checkedIds.length == widget.candidates.length) {
        _checkedIds.clear();
      } else {
        _checkedIds
          ..clear()
          ..addAll(widget.candidates.map((item) => item.id));
      }
    });
  }

  Future<void> _handleConfirmDelete() async {
    if (_deleting || _checkedIds.isEmpty) {
      return;
    }
    final selectedIds = widget.candidates
        .where((item) => _checkedIds.contains(item.id))
        .map((item) => item.id)
        .toList(growable: false);
    final reclaimBytes = _selectedReclaimableBytes;
    setState(() {
      _deleting = true;
    });
    try {
      await widget.onConfirmDelete(selectedIds, reclaimBytes);
      if (mounted) {
        Navigator.of(context).pop();
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _deleting = false;
        });
        defaultToast(context, '清理已读下载失败，请稍后再试');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final maxSheetHeight = MediaQuery.sizeOf(context).height * 0.72;
    final selectedCount = _checkedIds.length;
    final selectedBytes = _selectedReclaimableBytes;
    final allSelected =
        widget.candidates.isNotEmpty &&
        _checkedIds.length == widget.candidates.length;
    final autoEnabled = autoDeleteReadDownloads;

    return ConstrainedBox(
      key: downloadsReadCleanupSheetKey,
      constraints: BoxConstraints(maxHeight: maxSheetHeight),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 12, bottom: 8),
            child: Container(
              width: 32,
              height: 4,
              decoration: BoxDecoration(
                color: colorScheme.outlineVariant,
                borderRadius: BorderRadius.circular(999),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 12, 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '清理已读下载',
                        style: theme.textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '共 ${widget.candidates.length} 本已读完 · 可释放 ${formatImageCacheSize(_totalReclaimableBytes)}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                ),
                if (widget.candidates.isNotEmpty) ...[
                  const SizedBox(width: 8),
                  TextButton(
                    key: downloadsReadCleanupSelectAllToggleKey,
                    onPressed: _deleting ? null : _toggleSelectAll,
                    style: TextButton.styleFrom(
                      tapTargetSize: MaterialTapTargetSize.padded,
                      minimumSize: const Size(0, 48),
                    ),
                    child: Text(allSelected ? '取消全选' : '全选'),
                  ),
                ],
              ],
            ),
          ),
          Divider(height: 1, color: theme.dividerColor),
          if (widget.candidates.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 28),
              child: Center(
                child: Text(
                  '暂无已读完可清理的下载',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            )
          else
            Flexible(
              child: ListView.separated(
                shrinkWrap: true,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                itemCount: widget.candidates.length,
                separatorBuilder: (context, index) => Divider(
                  height: 1,
                  color: theme.dividerColor.withAlpha(140),
                ),
                itemBuilder: (context, index) {
                  final item = widget.candidates[index];
                  final checked = _checkedIds.contains(item.id);
                  final itemBytes = widget.sizeBytesById[item.id] ?? 0;
                  return InkWell(
                    key: Key('READ_CLEANUP_ITEM_${item.id}'),
                    onTap: _deleting
                        ? null
                        : () {
                            setState(() {
                              if (checked) {
                                _checkedIds.remove(item.id);
                              } else {
                                _checkedIds.add(item.id);
                              }
                            });
                          },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      child: Row(
                        children: [
                          Checkbox(
                            key: Key('READ_CLEANUP_CHECKBOX_${item.id}'),
                            value: checked,
                            onChanged: _deleting
                                ? null
                                : (bool? value) {
                                    setState(() {
                                      if (value == true) {
                                        _checkedIds.add(item.id);
                                      } else {
                                        _checkedIds.remove(item.id);
                                      }
                                    });
                                  },
                          ),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(4),
                            child: ComicImage(
                              url: methods.offlineDownloadCoverUri(item.id),
                              width: 40,
                              height: 56,
                              resizeToDisplay: true,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                CcText(
                                  item.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.titleSmall,
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  '已读完 · ${item.pageDown} / ${item.pageCount}',
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: colorScheme.onSurfaceVariant,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            formatImageCacheSize(itemBytes),
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          Divider(height: 1, color: theme.dividerColor),
          InkWell(
            key: downloadsReadCleanupSettingsLinkKey,
            onTap: _deleting ? null : widget.onOpenAutoDeleteSettings,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      autoEnabled
                          ? '已开启「已读后自动清理」，前往设置调整'
                          : '设置中开启「已读后自动清理」（默认关闭）',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  Icon(
                    Icons.chevron_right,
                    size: 18,
                    color: colorScheme.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ),
          Divider(height: 1, color: theme.dividerColor),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            child: Row(
              children: [
                TextButton(
                  key: downloadsReadCleanupCancelButtonKey,
                  onPressed: _deleting
                      ? null
                      : () => Navigator.of(context).pop(),
                  child: const Text('取消'),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton(
                    key: downloadsReadCleanupConfirmButtonKey,
                    onPressed: _deleting || selectedCount == 0
                        ? null
                        : _handleConfirmDelete,
                    style: FilledButton.styleFrom(
                      backgroundColor: colorScheme.error,
                      foregroundColor: colorScheme.onError,
                      minimumSize: const Size(0, 44),
                    ),
                    child: Text(
                      _deleting
                          ? '正在清理...'
                          : '删除所选 ($selectedCount) · 释放 ${formatImageCacheSize(selectedBytes)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
