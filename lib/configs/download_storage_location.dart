import 'dart:async';

import 'package:flutter/material.dart';

import '../backend/download_storage.dart';
import '../backend/downloads.dart'
    show invalidateDownloadSizeCache, pauseAllDownloads;
import '../basic/commons.dart';
import 'download_read_auto_clean.dart' show DownloadStorageSizeController;
import 'image_cache_clean.dart' show formatImageCacheSize;

const Key downloadStorageLocationTileKey = Key(
  'download_storage_location_tile',
);
const Key downloadStorageVolumeSheetKey = Key('download_storage_volume_sheet');
const Key downloadStorageSwitchDialogKey = Key(
  'download_storage_switch_dialog',
);
const Key downloadStorageKeepButtonKey = Key('download_storage_keep_button');
const Key downloadStorageMoveButtonKey = Key('download_storage_move_button');
const Key downloadStorageMigrationDialogKey = Key(
  'download_storage_migration_dialog',
);

Key downloadStorageVolumeCardKey(String volumeId) =>
    Key('download_storage_volume_card_$volumeId');

Widget downloadStorageLocationSetting({
  DownloadStorageSizeController? downloadSizeController,
  Future<List<DownloadStorageVolume>> Function()? loadVolumes,
  Future<int> Function(DownloadStorageVolume volume)? loadVolumeDownloadsSize,
  Future<void> Function()? onPauseDownloads,
}) {
  return DownloadStorageLocationTile(
    downloadSizeController: downloadSizeController,
    loadVolumes: loadVolumes,
    loadVolumeDownloadsSize: loadVolumeDownloadsSize,
    onPauseDownloads: onPauseDownloads,
  );
}

class DownloadStorageLocationTile extends StatefulWidget {
  final DownloadStorageSizeController? downloadSizeController;
  final Future<List<DownloadStorageVolume>> Function()? loadVolumes;
  final Future<int> Function(DownloadStorageVolume volume)?
  loadVolumeDownloadsSize;
  final Future<void> Function()? onPauseDownloads;

  const DownloadStorageLocationTile({
    super.key,
    this.downloadSizeController,
    this.loadVolumes,
    this.loadVolumeDownloadsSize,
    this.onPauseDownloads,
  });

  @override
  State<DownloadStorageLocationTile> createState() =>
      _DownloadStorageLocationTileState();
}

class _DownloadStorageLocationTileState
    extends State<DownloadStorageLocationTile> {
  List<DownloadStorageVolume> _volumes = const <DownloadStorageVolume>[];
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    downloadStorageRevisionNotifier.addListener(_handleRevisionChanged);
    unawaited(_refreshVolumes());
  }

  @override
  void dispose() {
    downloadStorageRevisionNotifier.removeListener(_handleRevisionChanged);
    super.dispose();
  }

  void _handleRevisionChanged() {
    unawaited(_refreshVolumes());
  }

  Future<void> _refreshVolumes() async {
    try {
      final volumes = widget.loadVolumes != null
          ? await widget.loadVolumes!()
          : await listDownloadStorageVolumes(refresh: true);
      if (!mounted) {
        return;
      }
      setState(() {
        _volumes = volumes;
        _loaded = true;
      });
    } catch (_) {
      if (!mounted) {
        return;
      }
      setState(() {
        _loaded = true;
      });
    }
  }

  String _subtitleForActiveVolume(DownloadStorageVolume active) {
    if (!active.isMounted) {
      return '${active.label} · 点击切换存储位置';
    }
    if (active.availableBytes > 0) {
      return '${active.label} · 可用 ${formatImageCacheSize(active.availableBytes)}';
    }
    return active.label;
  }

  Future<void> _openVolumeSheet() async {
    await _refreshVolumes();
    if (!mounted || _volumes.isEmpty) {
      return;
    }
    final active = resolveActiveDownloadVolume(_volumes);
    final selected = await showDownloadStorageVolumeSheet(
      context,
      volumes: _volumes,
      activeVolume: active,
      loadVolumeDownloadsSize:
          widget.loadVolumeDownloadsSize ?? volumeDownloadsSizeBytes,
    );
    if (!mounted || selected == null) {
      return;
    }
    if (selected.id == active.id && active.isMounted) {
      return;
    }
    if (!selected.writable || !selected.isMounted) {
      defaultToast(context, '所选存储位置不可写入，请检查 SD 卡状态');
      return;
    }

    final choice = await _showSwitchConfirmationDialog(
      context,
      fromVolume: active,
      toVolume: selected,
    );
    if (!mounted || choice == null) {
      return;
    }

    await _applyVolumeSwitch(
      target: selected,
      moveExisting: choice == _SwitchStorageAction.moveExisting,
    );
  }

  Future<void> _pauseActiveDownloadsSafely() async {
    try {
      await (widget.onPauseDownloads ?? pauseAllDownloads)();
    } catch (_) {
      // Continue safely if no active downloads or storage is idle.
    }
  }

  Future<void> _applyVolumeSwitch({
    required DownloadStorageVolume target,
    required bool moveExisting,
  }) async {
    if (!moveExisting) {
      try {
        await switchDownloadStorageVolume(
          target: target,
          moveExisting: false,
          pauseActiveDownloads: _pauseActiveDownloadsSafely,
        );
        invalidateDownloadSizeCache();
        unawaited(
          widget.downloadSizeController?.refreshSize(forceRefresh: true),
        );
        await _refreshVolumes();
        if (mounted) {
          defaultToast(context, '已切换下载存储位置至 ${target.label}');
        }
      } on DownloadStorageException catch (e) {
        if (mounted) {
          defaultToast(context, e.message);
        }
      } catch (_) {
        if (mounted) {
          defaultToast(context, '切换下载存储位置失败，请稍后重试');
        }
      }
      return;
    }

    final progressNotifier = ValueNotifier<DownloadMigrationProgress?>(null);
    var dialogOpen = true;
    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (BuildContext dialogContext) {
          return PopScope(
            canPop: false,
            child: AlertDialog(
              key: downloadStorageMigrationDialogKey,
              title: const Text('正在迁移下载文件'),
              content: ValueListenableBuilder<DownloadMigrationProgress?>(
                valueListenable: progressNotifier,
                builder: (BuildContext ctx, DownloadMigrationProgress? p, _) {
                  final hasProgress = p != null && p.totalComics > 0;
                  final statusText = hasProgress
                      ? '已完成 ${p.completedComics} / ${p.totalComics} 部漫画'
                            '（${formatImageCacheSize(p.copiedBytes)} / ${formatImageCacheSize(p.totalBytes)}）'
                      : '正在校验目标空间并准备迁移...';
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(statusText),
                      const SizedBox(height: 12),
                      LinearProgressIndicator(
                        value: hasProgress ? p.fraction : null,
                      ),
                    ],
                  );
                },
              ),
            ),
          );
        },
      ).whenComplete(() {
        dialogOpen = false;
      }),
    );

    try {
      final result = await switchDownloadStorageVolume(
        target: target,
        moveExisting: true,
        pauseActiveDownloads: _pauseActiveDownloadsSafely,
        onProgress: (DownloadMigrationProgress progress) {
          progressNotifier.value = progress;
        },
      );
      invalidateDownloadSizeCache();
      unawaited(widget.downloadSizeController?.refreshSize(forceRefresh: true));
      await _refreshVolumes();
      if (mounted && dialogOpen) {
        Navigator.of(context, rootNavigator: true).pop();
      }
      if (mounted) {
        final msg = result.migratedComics > 0
            ? '已迁移 ${result.migratedComics} 部漫画至 ${target.label}'
            : '已切换下载存储位置至 ${target.label}';
        defaultToast(context, msg);
      }
    } on DownloadStorageException catch (e) {
      if (mounted && dialogOpen) {
        Navigator.of(context, rootNavigator: true).pop();
      }
      if (mounted) {
        defaultToast(context, e.message);
      }
    } catch (_) {
      if (mounted && dialogOpen) {
        Navigator.of(context, rootNavigator: true).pop();
      }
      if (mounted) {
        defaultToast(context, '迁移下载文件失败，已保留原文件');
      }
    } finally {
      progressNotifier.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_loaded) {
      return const SizedBox.shrink();
    }
    final activeMissing = isActiveDownloadVolumeMissing;
    if (_volumes.length < 2 && !activeMissing) {
      return const SizedBox.shrink();
    }
    final active = resolveActiveDownloadVolume(_volumes);
    return ListTile(
      key: downloadStorageLocationTileKey,
      title: const Text('下载存储位置'),
      subtitle: Text(_subtitleForActiveVolume(active)),
      trailing: const Icon(Icons.chevron_right),
      onTap: _openVolumeSheet,
    );
  }
}

enum _SwitchStorageAction { keepExisting, moveExisting }

Future<_SwitchStorageAction?> _showSwitchConfirmationDialog(
  BuildContext context, {
  required DownloadStorageVolume fromVolume,
  required DownloadStorageVolume toVolume,
}) {
  return showDialog<_SwitchStorageAction>(
    context: context,
    builder: (BuildContext dialogContext) {
      return AlertDialog(
        key: downloadStorageSwitchDialogKey,
        title: const Text('切换下载存储位置'),
        content: Text(
          '即将把新下载保存至「${toVolume.label}」（确认后将暂停当前进行中的下载任务）。\n\n'
          '• 保留现有下载：原位置「${fromVolume.label}」中的已下载漫画保持不动，仍可正常离线阅读。\n'
          '• 迁移现有下载：校验空间后安全复制并验证文件，完成后再清理原位置文件。',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          TextButton(
            key: downloadStorageKeepButtonKey,
            onPressed: () => Navigator.of(
              dialogContext,
            ).pop(_SwitchStorageAction.keepExisting),
            child: const Text('保留现有下载'),
          ),
          FilledButton(
            key: downloadStorageMoveButtonKey,
            onPressed: () => Navigator.of(
              dialogContext,
            ).pop(_SwitchStorageAction.moveExisting),
            child: const Text('迁移现有下载'),
          ),
        ],
      );
    },
  );
}

/// Presents a modal bottom sheet listing detected storage volumes with radio
/// selection, capacity bar, available space, and current download size on each
/// volume.
Future<DownloadStorageVolume?> showDownloadStorageVolumeSheet(
  BuildContext context, {
  required List<DownloadStorageVolume> volumes,
  required DownloadStorageVolume activeVolume,
  Future<int> Function(DownloadStorageVolume volume)? loadVolumeDownloadsSize,
}) {
  return showModalBottomSheet<DownloadStorageVolume>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (BuildContext sheetContext) {
      return _DownloadStorageVolumeSheet(
        volumes: volumes,
        activeVolume: activeVolume,
        loadVolumeDownloadsSize:
            loadVolumeDownloadsSize ?? volumeDownloadsSizeBytes,
      );
    },
  );
}

class _DownloadStorageVolumeSheet extends StatefulWidget {
  final List<DownloadStorageVolume> volumes;
  final DownloadStorageVolume activeVolume;
  final Future<int> Function(DownloadStorageVolume volume)
  loadVolumeDownloadsSize;

  const _DownloadStorageVolumeSheet({
    required this.volumes,
    required this.activeVolume,
    required this.loadVolumeDownloadsSize,
  });

  @override
  State<_DownloadStorageVolumeSheet> createState() =>
      _DownloadStorageVolumeSheetState();
}

class _DownloadStorageVolumeSheetState
    extends State<_DownloadStorageVolumeSheet> {
  final Map<String, int> _volumeSizes = <String, int>{};

  @override
  void initState() {
    super.initState();
    unawaited(_loadAllSizes());
  }

  Future<void> _loadAllSizes() async {
    for (final volume in widget.volumes) {
      try {
        final bytes = await widget.loadVolumeDownloadsSize(volume);
        if (!mounted) {
          return;
        }
        setState(() {
          _volumeSizes[volume.id] = bytes;
        });
      } catch (_) {}
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Padding(
      key: downloadStorageVolumeSheetKey,
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  '下载存储位置',
                  style: theme.textTheme.titleLarge?.copyWith(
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
          const SizedBox(height: 8),
          Flexible(
            child: ListView.separated(
              shrinkWrap: true,
              itemCount: widget.volumes.length,
              separatorBuilder: (_, _) => const SizedBox(height: 10),
              itemBuilder: (BuildContext itemContext, int index) {
                final volume = widget.volumes[index];
                final isSelected =
                    widget.activeVolume.isMounted &&
                    volume.id == widget.activeVolume.id;
                final downloadBytes = _volumeSizes[volume.id];
                final borderColor = isSelected
                    ? colorScheme.primary
                    : colorScheme.outlineVariant;
                final cardColor = isSelected
                    ? colorScheme.primaryContainer.withValues(alpha: 0.25)
                    : colorScheme.surfaceContainerLow;

                return Material(
                  color: cardColor,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                    side: BorderSide(
                      color: borderColor,
                      width: isSelected ? 1.5 : 1,
                    ),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    key: downloadStorageVolumeCardKey(volume.id),
                    onTap: volume.writable && volume.isMounted
                        ? () => Navigator.of(context).pop(volume)
                        : null,
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Row(
                            children: <Widget>[
                              Icon(
                                volume.isInternal
                                    ? Icons.phone_android_outlined
                                    : Icons.sd_storage_outlined,
                                color: isSelected
                                    ? colorScheme.primary
                                    : colorScheme.onSurfaceVariant,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  volume.label,
                                  style: theme.textTheme.titleMedium?.copyWith(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              if (!volume.writable)
                                Padding(
                                  padding: const EdgeInsets.only(right: 8),
                                  child: Text(
                                    '只读',
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: colorScheme.error,
                                    ),
                                  ),
                                ),
                              Icon(
                                isSelected
                                    ? Icons.radio_button_checked
                                    : Icons.radio_button_unchecked,
                                color: isSelected
                                    ? colorScheme.primary
                                    : colorScheme.outline,
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          if (volume.totalBytes > 0) ...[
                            ClipRRect(
                              borderRadius: BorderRadius.circular(4),
                              child: LinearProgressIndicator(
                                value: volume.usedFraction,
                                minHeight: 6,
                                backgroundColor:
                                    colorScheme.surfaceContainerHighest,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              '可用 ${formatImageCacheSize(volume.availableBytes)}'
                              ' / 共 ${formatImageCacheSize(volume.totalBytes)}',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                          const SizedBox(height: 4),
                          Text(
                            downloadBytes != null
                                ? '当前下载占用：${formatImageCacheSize(downloadBytes)}'
                                : '当前下载占用：计算中...',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Icon(
                Icons.info_outline,
                size: 16,
                color: colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '切换存储位置不会自动删除已有下载；你可以选择保留在原位置或迁移到新位置。',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
