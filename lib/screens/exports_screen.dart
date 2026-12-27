import 'dart:async';

import 'package:flutter/material.dart';
import 'package:wnacg/basic/commons.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/screens/components/content_error.dart';
import 'package:wnacg/screens/components/content_loading.dart';

import 'components/download_info_card.dart';
import 'exporting_screen.dart';

const Key exportsRefreshButtonKey = Key('EXPORTS_REFRESH_BUTTON');
const Key exportsConfirmButtonKey = Key('EXPORTS_CONFIRM_BUTTON');
const Key exportsSelectAllButtonKey = Key('EXPORTS_SELECT_ALL_BUTTON');
const Key exportsSelectionBarKey = Key('EXPORTS_SELECTION_BAR');
const Key exportsEmptyStateKey = Key('EXPORTS_EMPTY_STATE');

class ExportsScreen extends StatefulWidget {
  final Future<ComicDownloadsRes> Function()? _loadDownloadsForTest;
  final Future<Map<int, int>> Function(List<int> ids)?
  _loadDownloadSizesForTest;

  const ExportsScreen({
    super.key,
    @visibleForTesting
    Future<ComicDownloadsRes> Function()? loadDownloadsForTest,
    @visibleForTesting
    Future<Map<int, int>> Function(List<int> ids)? loadDownloadSizesForTest,
  }) : _loadDownloadsForTest = loadDownloadsForTest,
       _loadDownloadSizesForTest = loadDownloadSizesForTest;

  @override
  State<StatefulWidget> createState() => _ExportsScreenState();
}

class _ExportsScreenState extends State<ExportsScreen> {
  int _loadSeq = 0;
  int _sizeLoadSeq = 0;
  bool _loading = true;
  bool _hasLoaded = false;
  Object? _loadError;
  StackTrace? _loadStackTrace;

  int _totalDownloadCount = 0;
  List<ComicDownloadDto> _exportableItems = const <ComicDownloadDto>[];
  Map<int, int> _sizeBytesById = const <int, int>{};
  final List<int> _selected = <int>[];

  bool _isExportableDownload(ComicDownloadDto value) {
    return !value.deleting &&
        value.status == 1 &&
        value.pageCount > 0 &&
        value.pageDown >= value.pageCount;
  }

  Future<ComicDownloadsRes> _loadDownloads() {
    final loader = widget._loadDownloadsForTest ?? methods.downloads;
    final future = loader();
    future.ignore();
    return future;
  }

  void _applyDownloads(List<ComicDownloadDto> downloads) {
    final items = downloads
        .where(_isExportableDownload)
        .toList(growable: false);
    final validIds = items.map((e) => e.id).toSet();
    _selected.removeWhere((id) => !validIds.contains(id));
    _totalDownloadCount = downloads.length;
    _exportableItems = items;
  }

  Future<void> _loadDownloadSizes(
    List<int> ids, {
    bool forceRefresh = false,
  }) async {
    final seq = ++_sizeLoadSeq;
    if (ids.isEmpty) {
      if (mounted && _sizeBytesById.isNotEmpty) {
        setState(() {
          _sizeBytesById = const <int, int>{};
        });
      }
      return;
    }

    try {
      final Future<Map<int, int>> sizeFuture;
      if (widget._loadDownloadSizesForTest != null) {
        sizeFuture = widget._loadDownloadSizesForTest!(ids);
      } else if (widget._loadDownloadsForTest != null) {
        return;
      } else {
        sizeFuture = methods.downloadSizeBytesByIds(
          ids,
          forceRefresh: forceRefresh,
        );
      }
      sizeFuture.ignore();
      final sizeMap = await sizeFuture;
      if (!mounted || seq != _sizeLoadSeq) return;
      setState(() {
        _sizeBytesById = Map<int, int>.unmodifiable(sizeMap);
      });
    } catch (_) {
      // Keep UI responsive when storage is unavailable (e.g. isolated tests).
    }
  }

  Future<void> _loadInitial() async {
    final seq = ++_loadSeq;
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
      setState(() {
        _applyDownloads(res.downloads);
        _hasLoaded = true;
        _loading = false;
        _loadError = null;
        _loadStackTrace = null;
      });
      unawaited(
        _loadDownloadSizes(
          _exportableItems.map((e) => e.id).toList(growable: false),
        ),
      );
    } catch (error, stackTrace) {
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        _loading = false;
        _loadError = error;
        _loadStackTrace = stackTrace;
      });
    }
  }

  /// Refreshes the exportable list ONLY. Never resets or restarts download tasks.
  Future<void> _refreshDownloads() async {
    if (!_hasLoaded) {
      await _loadInitial();
      return;
    }
    final seq = ++_loadSeq;
    try {
      final res = await _loadDownloads();
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        _applyDownloads(res.downloads);
      });
      unawaited(
        _loadDownloadSizes(
          _exportableItems.map((e) => e.id).toList(growable: false),
          forceRefresh: false,
        ),
      );
    } catch (_) {
      if (!mounted || seq != _loadSeq) return;
      defaultToast(context, '刷新可导出列表失败');
    }
  }

  void _toggleItem(int id) {
    setState(() {
      if (_selected.contains(id)) {
        _selected.remove(id);
      } else {
        _selected.add(id);
      }
    });
  }

  void _toggleSelectAll() {
    if (_exportableItems.isEmpty) return;
    setState(() {
      if (_selected.length == _exportableItems.length) {
        _selected.clear();
      } else {
        _selected
          ..clear()
          ..addAll(_exportableItems.map((e) => e.id));
      }
    });
  }

  @override
  void initState() {
    super.initState();
    unawaited(_loadInitial());
  }

  @override
  void dispose() {
    _loadSeq++;
    _sizeLoadSeq++;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('导出'),
        actions: [
          IconButton(
            key: exportsRefreshButtonKey,
            tooltip: '刷新列表',
            onPressed: _refreshDownloads,
            icon: const Icon(Icons.refresh),
          ),
          IconButton(
            key: exportsConfirmButtonKey,
            tooltip: '开始导出',
            onPressed: _selected.isEmpty
                ? null
                : () {
                    final selectedSnapshot = List<int>.of(_selected);
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (context) {
                          return ExportingScreen(selectedSnapshot);
                        },
                      ),
                    );
                  },
            icon: const Icon(Icons.check),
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
          allowSwitchMirror: false,
        );
      }
      if (_loading) {
        return const ContentLoading(label: '加载中');
      }
    }

    if (_exportableItems.isEmpty) {
      return _buildEmptyState();
    }

    final allSelected = _selected.length == _exportableItems.length;
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Column(
      children: [
        Material(
          key: exportsSelectionBarKey,
          color: colorScheme.surfaceContainerLowest,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: theme.dividerColor)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '已选 ${_selected.length} / ${_exportableItems.length} 部可导出漫画',
                    style: theme.textTheme.bodyMedium,
                  ),
                ),
                TextButton(
                  key: exportsSelectAllButtonKey,
                  onPressed: _toggleSelectAll,
                  child: Text(allSelected ? '取消全选' : '全选'),
                ),
              ],
            ),
          ),
        ),
        Expanded(
          child: RefreshIndicator(
            onRefresh: _refreshDownloads,
            child: ListView.builder(
              physics: const AlwaysScrollableScrollPhysics(),
              itemCount: _exportableItems.length,
              itemBuilder: (BuildContext context, int index) {
                return _downloadCard(_exportableItems[index]);
              },
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildEmptyState() {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final String subtitle = _totalDownloadCount > 0
        ? '当前有 $_totalDownloadCount 项未完成或已失败的下载，仅已完成下载的漫画支持导出'
        : '下载完成后即可在此勾选并导出';

    return RefreshIndicator(
      onRefresh: _refreshDownloads,
      child: LayoutBuilder(
        builder: (context, constraints) {
          return SingleChildScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: constraints.maxHeight),
              child: Center(
                key: exportsEmptyStateKey,
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.inventory_2_outlined,
                        size: 56,
                        color: colorScheme.onSurfaceVariant.withAlpha(150),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        "暂无已完成下载的可导出漫画",
                        style: theme.textTheme.titleMedium,
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 6),
                      Text(
                        subtitle,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                        textAlign: TextAlign.center,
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
    final isSelected = _selected.contains(e.id);
    final colorScheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: () => _toggleItem(e.id),
      child: DownloadInfoCard(
        e,
        selected: isSelected,
        showProgressBar: false,
        sizeBytes: _sizeBytesById[e.id],
        trailing: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: Icon(
            isSelected ? Icons.check_box : Icons.check_box_outline_blank,
            color: isSelected
                ? colorScheme.primary
                : colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}
