import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:wnacg/backend/downloads.dart' as downloads_backend;
import 'package:wnacg/basic/commons.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/screens/comic_info_screen.dart';
import 'package:wnacg/screens/components/content_error.dart';
import 'package:wnacg/screens/components/content_loading.dart';

import '../configs/download_thread_count.dart';
import '../configs/host.dart' as host_config;
import 'components/detail_cover_motion.dart';
import 'components/download_info_card.dart';
import 'components/download_live_sync_mixin.dart';
import 'download_info_screen.dart';
import 'exporting_screen.dart';
import 'exports_screen.dart';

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
const Key downloadsFilterFailedChipKey = Key('DOWNLOADS_FILTER_FAILED_CHIP');
const Key downloadsFilteredEmptyStateKey = Key(
  'DOWNLOADS_FILTERED_EMPTY_STATE',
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

enum DownloadStatusFilter { all, active, paused, completed, failed }

enum _DownloadCardAction {
  openOfflineDetail,
  openOnlineDetail,
  pauseDownload,
  resumeDownload,
  retryFailed,
  deleteDownload,
}

class _DownloadListSummary {
  final int totalCount;
  final int activeCount;
  final int pausedCount;
  final int completedCount;
  final int failedCount;
  final String sampleFailedReason;
  final String sampleFailedHost;

  const _DownloadListSummary({
    required this.totalCount,
    required this.activeCount,
    required this.pausedCount,
    required this.completedCount,
    required this.failedCount,
    this.sampleFailedReason = '',
    this.sampleFailedHost = '',
  });

  static const _DownloadListSummary empty = _DownloadListSummary(
    totalCount: 0,
    activeCount: 0,
    pausedCount: 0,
    completedCount: 0,
    failedCount: 0,
  );

  factory _DownloadListSummary.fromList(Iterable<ComicDownloadDto> list) {
    var total = 0;
    var active = 0;
    var paused = 0;
    var completed = 0;
    var failed = 0;
    var sampleReason = '';
    var sampleHost = '';
    for (final item in list) {
      total++;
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
      }
    }
    return _DownloadListSummary(
      totalCount: total,
      activeCount: active,
      pausedCount: paused,
      completedCount: completed,
      failedCount: failed,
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
          failedCount == other.failedCount &&
          sampleFailedReason == other.sampleFailedReason &&
          sampleFailedHost == other.sampleFailedHost;

  @override
  int get hashCode =>
      totalCount.hashCode ^
      activeCount.hashCode ^
      pausedCount.hashCode ^
      completedCount.hashCode ^
      failedCount.hashCode ^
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
  final Future<void> Function(int comicId)? _resumeDownloadForTest;
  final Future<void> Function()? _pauseAllDownloadsForTest;
  final Future<void> Function()? _resumePausedDownloadsForTest;
  final Future<bool> Function(BuildContext context)? _chooseHostForTest;
  final ValueListenable<bool>? _downloadBusyForTest;
  final ValueListenable<bool>? _downloadWaitingForWifiForTest;
  final VoidCallback? _allowMobileDownloadsOnceForTest;
  final Duration? _progressThrottleForTest;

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
    Future<void> Function(int comicId)? resumeDownloadForTest,
    @visibleForTesting Future<void> Function()? pauseAllDownloadsForTest,
    @visibleForTesting Future<void> Function()? resumePausedDownloadsForTest,
    @visibleForTesting
    Future<bool> Function(BuildContext context)? chooseHostForTest,
    @visibleForTesting ValueListenable<bool>? downloadBusyForTest,
    @visibleForTesting ValueListenable<bool>? downloadWaitingForWifiForTest,
    @visibleForTesting VoidCallback? allowMobileDownloadsOnceForTest,
    @visibleForTesting Duration? progressThrottleForTest,
  }) : _loadDownloadsForTest = loadDownloadsForTest,
       _resetFailedDownloadsForTest = resetFailedDownloadsForTest,
       _retryFailedItemForTest = retryFailedItemForTest,
       _deleteDownloadForTest = deleteDownloadForTest,
       _deleteDownloadsForTest = deleteDownloadsForTest,
       _pauseDownloadForTest = pauseDownloadForTest,
       _resumeDownloadForTest = resumeDownloadForTest,
       _pauseAllDownloadsForTest = pauseAllDownloadsForTest,
       _resumePausedDownloadsForTest = resumePausedDownloadsForTest,
       _chooseHostForTest = chooseHostForTest,
       _downloadBusyForTest = downloadBusyForTest,
       _downloadWaitingForWifiForTest = downloadWaitingForWifiForTest,
       _allowMobileDownloadsOnceForTest = allowMobileDownloadsOnceForTest,
       _progressThrottleForTest = progressThrottleForTest;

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
  final ValueNotifier<_DownloadListSummary> _summaryNotifier =
      ValueNotifier<_DownloadListSummary>(_DownloadListSummary.empty);
  final ValueNotifier<Set<int>> _busyActionIdsNotifier =
      ValueNotifier<Set<int>>(const <int>{});
  bool _retryingAllFailed = false;
  bool _globalQueueActionBusy = false;

  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';
  DownloadStatusFilter _statusFilter = DownloadStatusFilter.all;

  bool _selectionMode = false;
  final Set<int> _selectedIds = <int>{};
  bool _bulkActionBusy = false;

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

  void _onHostChanged(_) {
    if (mounted) {
      setState(() {});
    }
  }

  bool _matchesFilter(ComicDownloadDto item) {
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
      case DownloadStatusFilter.failed:
        if (item.deleting ||
            item.status != downloads_backend.downloadStatusFailed) {
          return false;
        }
        break;
    }

    final query = _searchQuery.trim().toLowerCase();
    if (query.isNotEmpty) {
      if (!item.title.toLowerCase().contains(query)) {
        return false;
      }
    }
    return true;
  }

  List<int> _computeVisibleIds() {
    if (_statusFilter == DownloadStatusFilter.all &&
        _searchQuery.trim().isEmpty) {
      return _itemIds;
    }
    final result = <int>[];
    for (final id in _itemIds) {
      final dto = _itemNotifiers[id]?.value;
      if (dto != null && _matchesFilter(dto)) {
        result.add(id);
      }
    }
    return result;
  }

  bool _pruneSelection() {
    if (_selectedIds.isEmpty && !_selectionMode) {
      return false;
    }
    var changed = false;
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
    host_config.hostEvent.subscribe(_onHostChanged);
    unawaited(_loadInitial());
  }

  @override
  void dispose() {
    host_config.hostEvent.unsubscribe(_onHostChanged);
    _loadSeq++;
    for (final notifier in _itemNotifiers.values) {
      notifier.dispose();
    }
    _itemNotifiers.clear();
    _summaryNotifier.dispose();
    _busyActionIdsNotifier.dispose();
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

    final prevVisible = _computeVisibleIds();
    for (final dto in res.downloads) {
      final existing = _itemNotifiers[dto.id];
      if (existing != null && existing.value != dto) {
        existing.value = dto;
      }
    }
    _summaryNotifier.value = _DownloadListSummary.fromList(
      _itemNotifiers.values.map((n) => n.value),
    );
    final selectionChanged = _pruneSelection();
    final nextVisible = _computeVisibleIds();
    if ((selectionChanged || !listEquals(prevVisible, nextVisible)) &&
        mounted) {
      setState(() {});
    }
  }

  void _applyDownloadsDiff(
    List<ComicDownloadDto> downloads, {
    bool triggerSetStateOnStructureChange = true,
  }) {
    final prevVisible = _computeVisibleIds();
    final nextIds = downloads.map((e) => e.id).toList(growable: false);
    final nextIdSet = nextIds.toSet();
    final structureChanged = !listEquals(_itemIds, nextIds);

    final removedIds = _itemNotifiers.keys
        .where((id) => !nextIdSet.contains(id))
        .toList(growable: false);
    for (final id in removedIds) {
      _itemNotifiers.remove(id)?.dispose();
    }

    for (final dto in downloads) {
      final existing = _itemNotifiers[dto.id];
      if (existing == null) {
        _itemNotifiers[dto.id] = ValueNotifier<ComicDownloadDto>(dto);
      } else if (existing.value != dto) {
        existing.value = dto;
      }
    }

    _summaryNotifier.value = _DownloadListSummary.fromList(downloads);

    if (structureChanged) {
      _itemIds = nextIds;
    }
    final selectionChanged = _pruneSelection();
    final nextVisible = _computeVisibleIds();
    final visibleChanged = !listEquals(prevVisible, nextVisible);

    if ((structureChanged || selectionChanged || visibleChanged) &&
        triggerSetStateOnStructureChange &&
        mounted) {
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
      defaultToast(context, '已重试《${latest.title}》（保留已下页面）');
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

    final colorScheme = Theme.of(context).colorScheme;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) {
        return AlertDialog(
          title: const Text('确认删除下载'),
          content: Text('确定要删除《${latest.title}》的本地下载文件吗？删除后需重新下载才能离线阅读。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('取消'),
            ),
            TextButton(
              style: TextButton.styleFrom(foregroundColor: colorScheme.error),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('删除'),
            ),
          ],
        );
      },
    );

    if (confirmed != true || !mounted) {
      return;
    }

    _setItemActionBusy(latest.id, true);
    try {
      final deleteFn =
          widget._deleteDownloadForTest ??
          (int id) => methods.deleteDownloadById(id);
      await deleteFn(latest.id);
      if (!mounted) return;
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
      defaultToast(context, '已暂停《${latest.title}》');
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
      defaultToast(context, '已继续《${latest.title}》');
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

  Future<void> _bulkPauseSelected(List<int> targetIds) async {
    if (targetIds.isEmpty || _bulkActionBusy) return;
    setState(() {
      _bulkActionBusy = true;
    });
    try {
      final pauseFn =
          widget._pauseDownloadForTest ??
          (int id) => methods.pauseDownloadById(id);
      for (final id in targetIds) {
        await pauseFn(id);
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
          _bulkActionBusy = false;
        });
      }
    }
  }

  Future<void> _bulkResumeSelected(List<int> targetIds) async {
    if (targetIds.isEmpty || _bulkActionBusy) return;
    setState(() {
      _bulkActionBusy = true;
    });
    try {
      final resumeFn =
          widget._resumeDownloadForTest ??
          (int id) => methods.resumeDownloadById(id);
      for (final id in targetIds) {
        await resumeFn(id);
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
          _bulkActionBusy = false;
        });
      }
    }
  }

  Future<void> _bulkRetrySelected(List<ComicDownloadDto> targetItems) async {
    if (targetItems.isEmpty || _bulkActionBusy) return;
    setState(() {
      _bulkActionBusy = true;
    });
    try {
      final retryItem = widget._retryFailedItemForTest;
      final activeMirror = host_config.activeHostOrNull();
      for (final item in targetItems) {
        if (retryItem != null) {
          await retryItem(item);
        } else {
          await downloads_backend.pushToDownloads(
            host: activeMirror ?? item.host,
            comics: <ComicSimple>[
              ComicSimple(
                id: item.id,
                cover: item.cover,
                title: item.title,
                favouriteId: 0,
              ),
            ],
          );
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
          _bulkActionBusy = false;
        });
      }
    }
  }

  Future<void> _confirmAndBulkDeleteSelected(List<int> targetIds) async {
    if (targetIds.isEmpty || _bulkActionBusy) return;
    final colorScheme = Theme.of(context).colorScheme;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) {
        return AlertDialog(
          title: const Text('确认删除下载'),
          content: Text(
            '确定要删除选中的 ${targetIds.length} 项本地下载文件吗？删除后需重新下载才能离线阅读。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('取消'),
            ),
            TextButton(
              style: TextButton.styleFrom(foregroundColor: colorScheme.error),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('删除'),
            ),
          ],
        );
      },
    );

    if (confirmed != true || !mounted) {
      return;
    }

    setState(() {
      _bulkActionBusy = true;
    });
    try {
      final bulkDeleteFn = widget._deleteDownloadsForTest;
      if (bulkDeleteFn != null) {
        await bulkDeleteFn(targetIds);
      } else if (widget._deleteDownloadForTest != null) {
        for (final id in targetIds) {
          await widget._deleteDownloadForTest!(id);
        }
      } else {
        await methods.deleteDownloadsByIds(targetIds);
      }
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
          _bulkActionBusy = false;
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

  void _clearFilters() {
    _searchController.clear();
    setState(() {
      _searchQuery = '';
      _statusFilter = DownloadStatusFilter.all;
    });
  }

  @override
  Widget build(BuildContext context) {
    final visibleIds = _computeVisibleIds();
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
        bottomNavigationBar: _selectionMode ? _buildBulkActionBar() : null,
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
              icon: Icon(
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

  Widget _buildBulkActionBar() {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final pendingIds = <int>[];
    final pausedIds = <int>[];
    final failedItems = <ComicDownloadDto>[];
    final completedIds = <int>[];
    final deletableIds = <int>[];

    for (final id in _selectedIds) {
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
      required IconData icon,
      required String label,
      required VoidCallback? onPressed,
      Color? foregroundColor,
    }) {
      return Expanded(
        child: TextButton(
          key: buttonKey,
          onPressed: onPressed,
          style: TextButton.styleFrom(
            foregroundColor: foregroundColor,
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 20),
              const SizedBox(height: 2),
              Text(
                label,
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
        child: Container(
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: theme.dividerColor)),
          ),
          child: Row(
            children: [
              actionButton(
                buttonKey: downloadsBulkPauseButtonKey,
                icon: Icons.pause,
                label: '暂停',
                onPressed: _bulkActionBusy || pendingIds.isEmpty
                    ? null
                    : () => _bulkPauseSelected(pendingIds),
              ),
              actionButton(
                buttonKey: downloadsBulkResumeButtonKey,
                icon: Icons.play_arrow,
                label: '继续',
                onPressed: _bulkActionBusy || pausedIds.isEmpty
                    ? null
                    : () => _bulkResumeSelected(pausedIds),
              ),
              actionButton(
                buttonKey: downloadsBulkRetryButtonKey,
                icon: Icons.replay,
                label: '重试',
                onPressed: _bulkActionBusy || failedItems.isEmpty
                    ? null
                    : () => _bulkRetrySelected(failedItems),
              ),
              actionButton(
                buttonKey: downloadsBulkExportButtonKey,
                icon: Icons.sim_card_download_outlined,
                label: '导出',
                onPressed: _bulkActionBusy || completedIds.isEmpty
                    ? null
                    : () => _bulkExportSelected(
                        completedIds,
                        skippedForExportCount,
                      ),
              ),
              actionButton(
                buttonKey: downloadsBulkDeleteButtonKey,
                icon: Icons.delete_outline,
                label: '删除',
                foregroundColor: colorScheme.error,
                onPressed: _bulkActionBusy || deletableIds.isEmpty
                    ? null
                    : () => _confirmAndBulkDeleteSelected(deletableIds),
              ),
            ],
          ),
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

    final itemIndices = <Key, int>{
      for (var index = 0; index < visibleIds.length; index++)
        ValueKey<int>(visibleIds[index]): index,
    };
    return Column(
      children: [
        _buildSearchAndFilterBar(),
        ValueListenableBuilder<bool>(
          valueListenable: _waitingForWifiListenable,
          builder: (context, waitingForWifi, _) {
            if (!waitingForWifi) {
              return const SizedBox.shrink();
            }
            return _buildWifiWaitingBanner(context);
          },
        ),
        ValueListenableBuilder<_DownloadListSummary>(
          valueListenable: _summaryNotifier,
          builder: (context, summary, _) {
            if (summary.failedCount <= 0) {
              return const SizedBox.shrink();
            }
            return _buildFailedBanner(context, summary);
          },
        ),
        Expanded(
          child: visibleIds.isEmpty
              ? _buildFilteredEmptyState()
              : RefreshIndicator(
                  onRefresh: _refreshList,
                  child: ListView.builder(
                    physics: const AlwaysScrollableScrollPhysics(),
                    itemCount: visibleIds.length,
                    findChildIndexCallback: (key) => itemIndices[key],
                    itemBuilder: (BuildContext context, int index) {
                      final id = visibleIds[index];
                      final notifier = _itemNotifiers[id];
                      if (notifier == null) {
                        return const SizedBox.shrink();
                      }
                      return ValueListenableBuilder<ComicDownloadDto>(
                        key: ValueKey<int>(id),
                        valueListenable: notifier,
                        builder:
                            (BuildContext context, ComicDownloadDto dto, _) {
                              return _downloadCard(dto);
                            },
                      );
                    },
                  ),
                ),
        ),
      ],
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
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
              child: TextField(
                key: downloadsSearchFieldKey,
                controller: _searchController,
                onChanged: (value) {
                  setState(() {
                    _searchQuery = value;
                  });
                },
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(
                  isDense: true,
                  hintText: '搜索本地下载标题',
                  prefixIcon: const Icon(Icons.search, size: 20),
                  suffixIcon: _searchQuery.isEmpty
                      ? null
                      : IconButton(
                          key: downloadsSearchClearButtonKey,
                          tooltip: '清除搜索',
                          icon: const Icon(Icons.clear, size: 18),
                          onPressed: () {
                            _searchController.clear();
                            setState(() {
                              _searchQuery = '';
                            });
                          },
                        ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                ),
              ),
            ),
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
                      visualDensity: VisualDensity.compact,
                      onSelected: (selected) {
                        if (!selected && _statusFilter == filter) {
                          return;
                        }
                        setState(() {
                          _statusFilter = filter;
                        });
                      },
                    ),
                  );
                }

                return SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.fromLTRB(12, 2, 4, 8),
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
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          children: [
            Icon(Icons.wifi_off_outlined, color: colorScheme.primary, size: 20),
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
                  Text(
                    '已开启“仅在 Wi-Fi 下下载”，连接 Wi-Fi 后将自动继续',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSecondaryContainer.withAlpha(200),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            FilledButton.tonal(
              key: downloadsAllowMobileOnceButtonKey,
              onPressed: _allowMobileDownloadsOnce,
              child: const Text('本次使用移动数据'),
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
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Row(
          children: [
            Icon(Icons.error_outline, color: colorScheme.error, size: 20),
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
            const SizedBox(width: 6),
            OutlinedButton(
              key: downloadsSwitchMirrorButtonKey,
              onPressed: _retryingAllFailed ? null : _switchMirrorInline,
              style: OutlinedButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                foregroundColor: colorScheme.onErrorContainer,
                side: BorderSide(
                  color: colorScheme.error.withValues(alpha: 0.45),
                ),
              ),
              child: const Text('切换分流'),
            ),
            const SizedBox(width: 6),
            FilledButton.tonal(
              key: downloadsRetryAllFailedButtonKey,
              onPressed: _retryingAllFailed ? null : _confirmAndRetryAllFailed,
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 10),
              ),
              child: const Text('重试全部失败'),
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

  Widget _downloadCard(ComicDownloadDto e) {
    final isFailed = _isRetryableFailed(e);
    final isPausable = _isPausable(e);
    final isResumable = _isResumable(e);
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
              child: DownloadInfoCard(
                e,
                selected: isSelected,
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
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 4,
                                  ),
                                  minimumSize: const Size(0, 32),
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
                    : PopupMenuButton<_DownloadCardAction>(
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
                              _openOnlineDetail(e, coverHandle: coverHandle);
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
                                value: _DownloadCardAction.openOfflineDetail,
                                child: Text('离线详情'),
                              ),
                            const PopupMenuItem<_DownloadCardAction>(
                              value: _DownloadCardAction.openOnlineDetail,
                              child: Text('查看在线详情'),
                            ),
                            if (isPausable)
                              const PopupMenuItem<_DownloadCardAction>(
                                value: _DownloadCardAction.pauseDownload,
                                child: Text('暂停下载'),
                              ),
                            if (isResumable)
                              const PopupMenuItem<_DownloadCardAction>(
                                value: _DownloadCardAction.resumeDownload,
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
                                style: TextStyle(color: colorScheme.error),
                              ),
                            ),
                          ];
                        },
                      ),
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
