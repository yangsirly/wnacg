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
import 'components/detail_cover_motion.dart';
import 'components/download_info_card.dart';
import 'download_info_screen.dart';
import 'exports_screen.dart';

const Key downloadsRefreshButtonKey = Key('DOWNLOADS_REFRESH_BUTTON');
const Key downloadsExportButtonKey = Key('DOWNLOADS_EXPORT_BUTTON');
const Key downloadsRetryAllFailedButtonKey =
    Key('DOWNLOADS_RETRY_ALL_FAILED_BUTTON');
const Key downloadsEmptyStateKey = Key('DOWNLOADS_EMPTY_STATE');

enum _DownloadCardAction {
  openOfflineDetail,
  openOnlineDetail,
  retryFailed,
  deleteDownload,
}

class _DownloadListSummary {
  final int totalCount;
  final int activeCount;
  final int failedCount;

  const _DownloadListSummary({
    required this.totalCount,
    required this.activeCount,
    required this.failedCount,
  });

  static const _DownloadListSummary empty = _DownloadListSummary(
    totalCount: 0,
    activeCount: 0,
    failedCount: 0,
  );

  factory _DownloadListSummary.fromList(Iterable<ComicDownloadDto> list) {
    var total = 0;
    var active = 0;
    var failed = 0;
    for (final item in list) {
      total++;
      if (item.deleting) continue;
      if (item.status == downloads_backend.downloadStatusFailed) {
        failed++;
      } else if (item.status == downloads_backend.downloadStatusPending) {
        active++;
      }
    }
    return _DownloadListSummary(
      totalCount: total,
      activeCount: active,
      failedCount: failed,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _DownloadListSummary &&
          totalCount == other.totalCount &&
          activeCount == other.activeCount &&
          failedCount == other.failedCount;

  @override
  int get hashCode =>
      totalCount.hashCode ^ activeCount.hashCode ^ failedCount.hashCode;
}

class DownloadsScreen extends StatefulWidget {
  final Future<ComicDownloadsRes> Function()? _loadDownloadsForTest;
  final Future<void> Function()? _resetFailedDownloadsForTest;
  final Future<void> Function(ComicDownloadDto item)? _retryFailedItemForTest;
  final Future<void> Function(int comicId)? _deleteDownloadForTest;
  final ValueListenable<bool>? _downloadBusyForTest;
  final Duration? _progressThrottleForTest;

  const DownloadsScreen({
    super.key,
    @visibleForTesting
    Future<ComicDownloadsRes> Function()? loadDownloadsForTest,
    @visibleForTesting
    Future<void> Function()? resetFailedDownloadsForTest,
    @visibleForTesting
    Future<void> Function(ComicDownloadDto item)? retryFailedItemForTest,
    @visibleForTesting Future<void> Function(int comicId)? deleteDownloadForTest,
    @visibleForTesting ValueListenable<bool>? downloadBusyForTest,
    @visibleForTesting Duration? progressThrottleForTest,
  })  : _loadDownloadsForTest = loadDownloadsForTest,
        _resetFailedDownloadsForTest = resetFailedDownloadsForTest,
        _retryFailedItemForTest = retryFailedItemForTest,
        _deleteDownloadForTest = deleteDownloadForTest,
        _downloadBusyForTest = downloadBusyForTest,
        _progressThrottleForTest = progressThrottleForTest;

  @override
  State<StatefulWidget> createState() => _DownloadsScreenState();
}

class _DownloadsScreenState extends State<DownloadsScreen>
    with RouteAware, WidgetsBindingObserver {
  static const Duration _defaultProgressThrottle = Duration(milliseconds: 500);

  late ValueListenable<bool> _busyListenable;
  ModalRoute<void>? _subscribedRoute;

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

  bool _routeVisible = true;
  bool _appResumed = true;
  bool _tickerEnabled = true;
  bool _wasBusy = false;
  bool _syncInFlight = false;
  bool _pendingFullSync = false;
  Timer? _progressTimer;

  Duration get _progressThrottle =>
      widget._progressThrottleForTest ?? _defaultProgressThrottle;

  bool get _isPageVisible =>
      mounted && _routeVisible && _appResumed && _tickerEnabled;

  bool _isRetryableFailed(ComicDownloadDto item) {
    return !item.deleting &&
        item.status == downloads_backend.downloadStatusFailed;
  }

  @override
  void initState() {
    super.initState();
    final lifecycleState = WidgetsBinding.instance.lifecycleState;
    _appResumed =
        lifecycleState == null || lifecycleState == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);

    _busyListenable =
        widget._downloadBusyForTest ?? downloads_backend.downloadBusy;
    _wasBusy = _busyListenable.value;
    _busyListenable.addListener(_onDownloadBusyChanged);

    unawaited(_loadInitial());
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

    final nextTickerEnabled = TickerMode.of(context);
    if (_tickerEnabled != nextTickerEnabled) {
      _tickerEnabled = nextTickerEnabled;
      _handleVisibilityChanged();
    }
  }

  @override
  void didUpdateWidget(covariant DownloadsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextBusy =
        widget._downloadBusyForTest ?? downloads_backend.downloadBusy;
    if (!identical(nextBusy, _busyListenable)) {
      _busyListenable.removeListener(_onDownloadBusyChanged);
      _busyListenable = nextBusy;
      _wasBusy = _busyListenable.value;
      _busyListenable.addListener(_onDownloadBusyChanged);
      _syncSchedulerAfterData();
    }
  }

  @override
  void didPush() {
    _routeVisible = true;
    _handleVisibilityChanged();
  }

  @override
  void didPushNext() {
    _routeVisible = false;
    _handleVisibilityChanged();
  }

  @override
  void didPopNext() {
    _routeVisible = true;
    _pendingFullSync = true;
    _handleVisibilityChanged();
  }

  @override
  void didPop() {
    _routeVisible = false;
    _handleVisibilityChanged();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final nextResumed = state == AppLifecycleState.resumed;
    if (_appResumed != nextResumed) {
      _appResumed = nextResumed;
      _handleVisibilityChanged();
    }
  }

  @override
  void dispose() {
    _loadSeq++;
    _cancelProgressTimer();
    _busyListenable.removeListener(_onDownloadBusyChanged);
    WidgetsBinding.instance.removeObserver(this);
    if (_subscribedRoute != null) {
      routeObserver.unsubscribe(this);
      _subscribedRoute = null;
    }
    for (final notifier in _itemNotifiers.values) {
      notifier.dispose();
    }
    _itemNotifiers.clear();
    _summaryNotifier.dispose();
    _busyActionIdsNotifier.dispose();
    super.dispose();
  }

  void _cancelProgressTimer() {
    _progressTimer?.cancel();
    _progressTimer = null;
  }

  void _requestFullSync() {
    if (!mounted) return;
    _pendingFullSync = true;
    _drainPendingFullSync();
  }

  void _drainPendingFullSync() {
    if (!_pendingFullSync || !_isPageVisible || !_hasLoaded || _syncInFlight) {
      return;
    }
    _pendingFullSync = false;
    unawaited(_runSilentSync(fullSync: true));
  }

  void _handleVisibilityChanged() {
    if (!_isPageVisible) {
      _cancelProgressTimer();
      return;
    }
    if (!_hasLoaded) {
      return;
    }
    if (_pendingFullSync) {
      _drainPendingFullSync();
      return;
    }
    if (_busyListenable.value) {
      _scheduleThrottledProgressTick();
    }
  }

  void _onDownloadBusyChanged() {
    if (!mounted) return;
    final busy = _busyListenable.value;
    final becameIdle = _wasBusy && !busy;
    _wasBusy = busy;

    if (!busy) {
      _cancelProgressTimer();
      if (becameIdle) {
        _requestFullSync();
      }
      return;
    }

    if (_isPageVisible) {
      if (_hasLoaded) {
        _scheduleThrottledProgressTick();
      }
    } else {
      _pendingFullSync = true;
    }
  }

  void _syncSchedulerAfterData() {
    if (!_isPageVisible || !_hasLoaded || !_busyListenable.value) {
      _cancelProgressTimer();
      return;
    }
    _scheduleThrottledProgressTick();
  }

  void _scheduleThrottledProgressTick() {
    if (!_isPageVisible || !_busyListenable.value || _syncInFlight) {
      return;
    }
    if (_progressTimer != null) {
      return;
    }
    _progressTimer = Timer(_progressThrottle, () {
      _progressTimer = null;
      if (!_isPageVisible || !_busyListenable.value) {
        return;
      }
      unawaited(_runSilentSync());
    });
  }

  Future<ComicDownloadsRes> _loadDownloads() {
    final loader = widget._loadDownloadsForTest ?? methods.downloads;
    final future = loader();
    future.ignore();
    return future;
  }

  Future<void> _loadInitial() async {
    final seq = ++_loadSeq;
    _pendingFullSync = false;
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
      _applyDownloadsDiff(res.downloads, triggerSetStateOnStructureChange: false);
      setState(() {
        _hasLoaded = true;
        _loading = false;
        _loadError = null;
        _loadStackTrace = null;
      });
      if (_isPageVisible && _pendingFullSync) {
        _drainPendingFullSync();
      } else {
        _syncSchedulerAfterData();
      }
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
    _pendingFullSync = false;
    try {
      final res = await _loadDownloads();
      if (!mounted || seq != _loadSeq) return;
      _applyDownloadsDiff(res.downloads);
      if (_isPageVisible && _pendingFullSync) {
        _drainPendingFullSync();
      } else {
        _syncSchedulerAfterData();
      }
    } catch (error) {
      if (!mounted || seq != _loadSeq) return;
      defaultToast(context, '刷新下载列表失败');
    }
  }

  Future<void> _runSilentSync({bool fullSync = false}) async {
    if (!mounted || _syncInFlight) {
      if (fullSync && mounted) {
        _pendingFullSync = true;
      }
      return;
    }
    if (!fullSync && (!_isPageVisible || !_busyListenable.value)) {
      _cancelProgressTimer();
      return;
    }
    _cancelProgressTimer();
    _syncInFlight = true;
    final seq = ++_loadSeq;
    try {
      if (!fullSync && widget._loadDownloadsForTest == null) {
        await _runActiveProgressSync(seq);
      } else {
        final res = await _loadDownloads();
        if (!mounted || seq != _loadSeq) return;
        _applyDownloadsDiff(res.downloads);
      }
    } catch (_) {
      // Keep the currently visible download list on transient sync errors.
    } finally {
      _syncInFlight = false;
      if (mounted) {
        if (_pendingFullSync) {
          _drainPendingFullSync();
        } else if (_isPageVisible && _busyListenable.value) {
          _scheduleThrottledProgressTick();
        } else {
          _cancelProgressTimer();
        }
      }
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
    final activeFuture =
        downloads_backend.activeDownloads(includeIds: trackedIds);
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

    for (final dto in res.downloads) {
      final existing = _itemNotifiers[dto.id];
      if (existing != null && existing.value != dto) {
        existing.value = dto;
      }
    }
    _summaryNotifier.value = _DownloadListSummary.fromList(
      _itemNotifiers.values.map((n) => n.value),
    );
  }

  void _applyDownloadsDiff(
    List<ComicDownloadDto> downloads, {
    bool triggerSetStateOnStructureChange = true,
  }) {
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
      if (triggerSetStateOnStructureChange && mounted) {
        setState(() {});
      }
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
        await downloads_backend.pushToDownloads(
          host: latest.host,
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
          content: Text(
            '确定要删除《${latest.title}》的本地下载文件吗？删除后需重新下载才能离线阅读。',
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

    _setItemActionBusy(latest.id, true);
    try {
      final deleteFn = widget._deleteDownloadForTest ??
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
          ComicSimple(
            id: e.id,
            cover: e.cover,
            title: e.title,
            favouriteId: 0,
          ),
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

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text("下载"),
        actions: [
          exportScreenButton(),
          threadCountButton(),
          IconButton(
            key: downloadsRefreshButtonKey,
            tooltip: '刷新列表',
            onPressed: _refreshList,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (!_hasLoaded) {
      if (_loadError != null) {
        return ContentError(
          error: _loadError,
          stackTrace: _loadStackTrace,
          onRefresh: _loadInitial,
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
      for (var index = 0; index < _itemIds.length; index++)
        ValueKey<int>(_itemIds[index]): index,
    };
    return Column(
      children: [
        ValueListenableBuilder<_DownloadListSummary>(
          valueListenable: _summaryNotifier,
          builder: (context, summary, _) {
            if (summary.failedCount <= 0) {
              return const SizedBox.shrink();
            }
            return _buildFailedBanner(context, summary.failedCount);
          },
        ),
        Expanded(
          child: RefreshIndicator(
            onRefresh: _refreshList,
            child: ListView.builder(
              physics: const AlwaysScrollableScrollPhysics(),
              itemCount: _itemIds.length,
              findChildIndexCallback: (key) => itemIndices[key],
              itemBuilder: (BuildContext context, int index) {
                final id = _itemIds[index];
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
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildFailedBanner(BuildContext context, int failedCount) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Material(
      color: colorScheme.errorContainer.withAlpha(110),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          children: [
            Icon(
              Icons.error_outline,
              color: colorScheme.error,
              size: 20,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '有 $failedCount 项下载失败',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: colorScheme.onErrorContainer,
                    ),
                  ),
                  Text(
                    '仅重试失败项，已下载页面会保留',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.onErrorContainer.withAlpha(200),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            FilledButton.tonal(
              key: downloadsRetryAllFailedButtonKey,
              onPressed: _retryingAllFailed ? null : _confirmAndRetryAllFailed,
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
                      Text(
                        '暂无下载任务',
                        style: theme.textTheme.titleMedium,
                      ),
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
    final canOpenOffline = !e.deleting && e.fetchedInfo && e.fetchPage;
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return ComicDetailCoverProxySource(
      key: ValueKey<int>(e.id),
      borderRadius: kComicDetailCoverTargetRadius,
      builder: (
        BuildContext context,
        ComicDetailCoverSourceHandle coverHandle,
      ) {
        return InkWell(
          onTap: () => _openOfflineOrOnlineDetail(e, coverHandle: coverHandle),
          onLongPress: e.deleting ? null : () => _confirmAndDelete(e),
          child: DownloadInfoCard(
            e,
            footer: isFailed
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
        final foregroundColor = IconTheme.of(context).color ??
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
