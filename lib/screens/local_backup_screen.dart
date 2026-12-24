import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/local_backup.dart';
import 'package:wnacg/basic/commons.dart' show chooseMapDialog;
import 'package:wnacg/configs/auto_backup.dart';
import 'package:wnacg/configs/themes.dart' show appShouldReduceMotion;

const Key localBackupEntryKey = Key('settings_local_backup');
const Key localBackupStatusBannerKey = Key('local_backup_status_banner');
const Key localBackupSafetyNoticeKey = Key('local_backup_safety_notice');
const Key localBackupExportButtonKey = Key('local_backup_export');
const Key localBackupImportButtonKey = Key('local_backup_import');
const Key localBackupRestoreButtonKey = Key('local_backup_restore');
const Key localBackupPreviewKey = Key('local_backup_preview');
const Key localBackupAutoIntervalKey = Key('local_backup_auto_interval');
const Key localBackupAutoRetentionKey = Key('local_backup_auto_retention');
const Key localBackupAutoSnapshotsKey = Key('local_backup_auto_snapshots');

Key localBackupExportCategoryKey(LocalBackupCategory category) =>
    Key('local_backup_export_cat_${category.name}');

Key localBackupRestoreCategoryKey(LocalBackupCategory category) =>
    Key('local_backup_restore_cat_${category.name}');

Key localBackupAutoPreviewKey(String fileName) =>
    Key('local_backup_auto_preview_$fileName');

Key localBackupAutoExportKey(String fileName) =>
    Key('local_backup_auto_export_$fileName');

const String _exclusions =
    '不包含：账号与凭据、站点收藏及收藏 ID 等私密远端数据、下载记录与文件、封面、网络地址、AI 配置、缓存及临时状态。';
const String _restoreWarning =
    '恢复只处理备份中包含且已勾选的内容；未勾选或缺少内容的本地设置不变，其他已包含设置可能被覆盖。';
const String _idleWarning = '请先停止阅读和其他页面的编辑；恢复期间不要修改设置或阅读记录。';
const String _restoreScope =
    '备份中的外观、阅读设置、书架标记、阅读列表和发现规则才会写入。'
    '推荐开关和样式谨慎合并；本地推荐反馈、文件夹和导入快照不导出，也不会被覆盖。'
    '不兼容冲突保留本地偏好；阅读历史只写入较新的记录。';
const String _autoBackupStorageNotice =
    '启动时自动备份保存在应用内部存储目录，卸载应用时会被一并删除。'
    '如需跨设备迁移或长期保存，请使用“导出副本”保存到外部本地位置。';

String _categoryTitle(LocalBackupCategory category) {
  switch (category) {
    case LocalBackupCategory.readingHistory:
      return '阅读历史';
    case LocalBackupCategory.localPreferences:
      return '本地偏好';
    case LocalBackupCategory.shelfMarkers:
      return '书架标记';
    case LocalBackupCategory.readingLists:
      return '阅读列表';
    case LocalBackupCategory.discoverRules:
      return '发现规则';
    case LocalBackupCategory.recommendStyles:
      return '推荐样式';
  }
}

String _previewCategoryLabel(
  LocalBackupCategory category,
  Map<String, int> counts,
) {
  switch (category) {
    case LocalBackupCategory.readingHistory:
      return '阅读历史：${counts['history'] ?? 0} 条';
    case LocalBackupCategory.localPreferences:
      return '本地偏好：${counts['properties'] ?? 0} 项';
    case LocalBackupCategory.shelfMarkers:
      return '书架标记：${counts['shelfItems'] ?? 0} 项';
    case LocalBackupCategory.readingLists:
      return '阅读列表：${counts['readingLists'] ?? 0} 项';
    case LocalBackupCategory.discoverRules:
      return '发现规则：${counts['discoverRules'] ?? 0} 条';
    case LocalBackupCategory.recommendStyles:
      return '推荐样式：${counts['recommendStyles'] ?? 0} 项';
  }
}

String _formatSnapshotTimestamp(DateTime timestamp) {
  final local = timestamp.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  final year = local.year.toString().padLeft(4, '0');
  return '$year-${two(local.month)}-${two(local.day)} '
      '${two(local.hour)}:${two(local.minute)}:${two(local.second)}';
}

class LocalBackupScreen extends StatefulWidget {
  const LocalBackupScreen({
    super.key,
    this.engine = const LocalBackupEngine(),
    this.now,
  });

  // Construction is inert: no engine export/preview/restore runs automatically.
  final LocalBackupEngine engine;
  final DateTime Function()? now;

  @override
  State<LocalBackupScreen> createState() => _LocalBackupScreenState();
}

enum _BackupStatusTone { info, success, error }

class _LocalBackupScreenState extends State<LocalBackupScreen> {
  LocalBackupPreview? _preview;
  String? _message;
  _BackupStatusTone _statusTone = _BackupStatusTone.info;
  bool _busy = false;
  bool _inFlightWork = false;
  bool _previewSheetOpen = false;
  final Set<LocalBackupCategory> _exportCategories =
      Set<LocalBackupCategory>.of(LocalBackupCategory.values);
  final Set<LocalBackupCategory> _restoreCategories =
      Set<LocalBackupCategory>.of(LocalBackupCategory.values);
  AutoBackupInterval _autoInterval = autoBackupInterval;
  int _autoRetention = autoBackupRetention;
  List<AutoBackupSnapshotInfo> _snapshots = const <AutoBackupSnapshotInfo>[];

  bool get _canAct => !_busy;

  void _setStatus(
    String message, {
    _BackupStatusTone tone = _BackupStatusTone.info,
  }) {
    _message = message;
    _statusTone = tone;
  }

  @override
  void initState() {
    super.initState();
    _loadAutoBackupState();
  }

  Future<void> _loadAutoBackupState() async {
    try {
      await initAutoBackupConfig();
    } catch (_) {
      // Storage may be uninitialized in isolated widget tests; keep defaults.
    }
    List<AutoBackupSnapshotInfo> snapshots = const <AutoBackupSnapshotInfo>[];
    try {
      snapshots = await listAutoBackupSnapshots();
    } catch (_) {
      snapshots = const <AutoBackupSnapshotInfo>[];
    }
    if (!mounted) return;
    setState(() {
      _autoInterval = autoBackupInterval;
      _autoRetention = autoBackupRetention;
      _snapshots = snapshots;
    });
  }

  Future<void> _saveBytesWithPicker({
    required Uint8List bytes,
    required String fileName,
    required String dialogTitle,
    required String successMessage,
  }) async {
    final mobile =
        defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS;
    final path = await FilePicker.platform.saveFile(
      dialogTitle: dialogTitle,
      fileName: fileName,
      type: FileType.custom,
      allowedExtensions: const <String>['json'],
      // Android/iOS saveFile owns the single write through the system dialog.
      // Never open its returned path/URI or write these bytes a second time.
      bytes: mobile ? bytes : null,
    );
    if (!mounted) return;
    if (path == null || path.trim().isEmpty) {
      setState(() => _setStatus('已取消保存备份。'));
      return;
    }
    if (!mobile) {
      await _writeDesktopBackup(path, bytes);
    }
    if (mounted) {
      setState(
        () => _setStatus(successMessage, tone: _BackupStatusTone.success),
      );
    }
  }

  Future<void> _exportBackup() async {
    if (!_canAct || _exportCategories.isEmpty) return;
    setState(() {
      _busy = true;
      _inFlightWork = true;
      _setStatus('正在准备备份…');
    });
    try {
      final selected = Set<LocalBackupCategory>.of(_exportCategories);
      final bytes = await widget.engine.exportBackup(categories: selected);
      if (!mounted) return;
      if (bytes.isEmpty || bytes.length > LocalBackupEngine.maxBackupBytes) {
        throw const FormatException('备份大小无效');
      }
      final fileName = formatLocalBackupFilename(
        (widget.now ?? DateTime.now)(),
      );
      await _saveBytesWithPicker(
        bytes: bytes,
        fileName: fileName,
        dialogTitle: '保存本地备份（未加密）',
        successMessage: '备份已保存。文件未加密，请妥善保管。',
      );
    } catch (_) {
      _showFailure('保存失败，请确认文件大小及所选本地位置是否可用。');
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _inFlightWork = false;
        });
      }
    }
  }

  Future<void> _chooseBackup() async {
    if (!_canAct) return;
    setState(() {
      _busy = true;
      _inFlightWork = true;
      // A cancelled/failed new selection must not leave a stale restore token.
      _preview = null;
      _setStatus('正在选择并检查备份…');
    });
    LocalBackupPreview? readyPreview;
    try {
      final result = await FilePicker.platform.pickFiles(
        dialogTitle: '选择本地 JSON 备份（不超过 8 MiB）',
        type: FileType.custom,
        allowedExtensions: const <String>['json'],
        allowMultiple: false,
        withData: false,
        withReadStream: true,
      );
      if (!mounted) return;
      if (result == null || result.files.isEmpty) {
        setState(() => _setStatus('已取消选择；未修改本地数据。'));
        return;
      }
      if (result.files.length != 1) {
        throw const FormatException('只能选择一个备份');
      }
      final bytes = await _readBoundedBackup(result.files.single);
      if (!mounted) return;
      final preview = await widget.engine.previewBackup(bytes);
      if (mounted) {
        readyPreview = preview;
        setState(() {
          _preview = preview;
          _restoreCategories
            ..clear()
            ..addAll(LocalBackupCategory.values);
          _setStatus('备份预览已就绪；尚未修改本地数据。', tone: _BackupStatusTone.success);
        });
      }
    } catch (_) {
      _showFailure('无法读取备份。请选择有效且不超过 8 MiB 的本地 JSON 备份；未执行恢复。');
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _inFlightWork = false;
        });
      }
    }
    if (mounted && readyPreview != null) {
      await _showPreviewSheet(readyPreview);
    }
  }

  Future<void> _previewAutoSnapshot(AutoBackupSnapshotInfo snapshot) async {
    if (!_canAct) return;
    setState(() {
      _busy = true;
      _inFlightWork = true;
      _preview = null;
      _setStatus('正在读取自动备份快照…');
    });
    LocalBackupPreview? readyPreview;
    try {
      final bytes = await readAutoBackupSnapshotBytes(snapshot);
      if (!mounted) return;
      final preview = await widget.engine.previewBackup(bytes);
      if (mounted) {
        readyPreview = preview;
        setState(() {
          _preview = preview;
          _restoreCategories
            ..clear()
            ..addAll(LocalBackupCategory.values);
          _setStatus('自动备份预览已就绪；尚未修改本地数据。', tone: _BackupStatusTone.success);
        });
      }
    } catch (_) {
      _showFailure('无法读取该自动备份快照；未执行恢复。');
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _inFlightWork = false;
        });
      }
    }
    if (mounted && readyPreview != null) {
      await _showPreviewSheet(readyPreview);
    }
  }

  Future<void> _exportAutoSnapshot(AutoBackupSnapshotInfo snapshot) async {
    if (!_canAct) return;
    setState(() {
      _busy = true;
      _inFlightWork = true;
      _setStatus('正在准备导出自动备份副本…');
    });
    try {
      final bytes = await readAutoBackupSnapshotBytes(snapshot);
      if (!mounted) return;
      await _saveBytesWithPicker(
        bytes: bytes,
        fileName: snapshot.fileName,
        dialogTitle: '导出自动备份副本（未加密）',
        successMessage: '自动备份副本已导出。文件未加密，请妥善保管。',
      );
    } catch (_) {
      _showFailure('导出副本失败，请确认文件及所选本地位置是否可用。');
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _inFlightWork = false;
        });
      }
    }
  }

  Future<void> _chooseAutoInterval() async {
    if (!_canAct) return;
    final picked = await chooseMapDialog<AutoBackupInterval>(
      context,
      title: '自动备份频率',
      values: <String, AutoBackupInterval>{
        for (final interval in AutoBackupInterval.values)
          interval.label: interval,
      },
      currentValue: _autoInterval,
    );
    if (!mounted || picked == null || picked == _autoInterval) return;
    try {
      await setAutoBackupInterval(picked);
      if (mounted) {
        setState(() {
          _autoInterval = picked;
          _setStatus(
            picked == AutoBackupInterval.off
                ? '已关闭启动时自动备份。'
                : '已设置启动时自动备份频率：${picked.label}。',
            tone: _BackupStatusTone.success,
          );
        });
      }
    } catch (_) {
      _showFailure('保存自动备份频率失败，请稍后重试。');
    }
  }

  Future<void> _chooseAutoRetention() async {
    if (!_canAct) return;
    final picked = await chooseMapDialog<int>(
      context,
      title: '自动备份保留份数',
      values: <String, int>{
        for (final count in autoBackupRetentionOptions) '$count 份': count,
      },
      currentValue: _autoRetention,
    );
    if (!mounted || picked == null || picked == _autoRetention) return;
    try {
      await setAutoBackupRetention(picked);
      final snapshots = await listAutoBackupSnapshots();
      if (mounted) {
        setState(() {
          _autoRetention = picked;
          _snapshots = snapshots;
          _setStatus(
            '已设置自动备份保留份数：最多 $picked 份。',
            tone: _BackupStatusTone.success,
          );
        });
      }
    } catch (_) {
      _showFailure('保存自动备份保留份数失败，请稍后重试。');
    }
  }

  Future<Uint8List> _readBoundedBackup(PlatformFile file) async {
    // Metadata is bounded BEFORE constructing any payload buffer/subscribing.
    // Never request withData or read a picker path/URI with unbounded readAsBytes.
    final size = file.size;
    final stream = file.readStream;
    if (size <= 0 ||
        size > LocalBackupEngine.maxBackupBytes ||
        stream == null) {
      throw const FormatException('备份大小或读取方式无效');
    }
    final builder = BytesBuilder(copy: false);
    var received = 0;
    await for (final chunk in stream) {
      if (!mounted ||
          chunk.length > size - received ||
          chunk.length > LocalBackupEngine.maxBackupBytes - received) {
        throw const FormatException('备份已变化或超过大小限制');
      }
      received += chunk.length;
      builder.add(chunk);
    }
    if (received != size) {
      throw const FormatException('备份读取不完整');
    }
    return builder.takeBytes();
  }

  Future<void> _writeDesktopBackup(String path, Uint8List bytes) async {
    // Desktop saveFile selects a filename but does not write bytes. Only use
    // that exact absolute JSON filename, never a URI, share, traversal or device.
    final slashPath = path.replaceAll('\\', '/');
    final parts = slashPath.split('/');
    final device = RegExp(
      r'^(con|prn|aux|nul|com[1-9]|lpt[1-9])(?:\.|$)',
      caseSensitive: false,
    );
    if (!p.isAbsolute(path) ||
        slashPath.startsWith('//') ||
        path.contains('\u0000') ||
        p.extension(path).toLowerCase() != '.json' ||
        parts.any(
          (part) => part == '.' || part == '..' || device.hasMatch(part),
        ) ||
        RegExp(r'^/(dev|proc|sys)(/|$)').hasMatch(slashPath) ||
        (Platform.isWindows &&
            (!RegExp(r'^[a-zA-Z]:/').hasMatch(slashPath) ||
                slashPath.substring(2).contains(':') ||
                parts.any(
                  (part) => part.endsWith('.') || part.endsWith(' '),
                )))) {
      throw const FormatException('保存位置不受支持');
    }
    final parent = await Directory(p.dirname(path)).resolveSymbolicLinks();
    if (!p.equals(path, p.join(parent, p.basename(path)))) {
      throw const FormatException('不支持链接或重定向的保存位置');
    }
    final type = await FileSystemEntity.type(path, followLinks: false);
    if (type != FileSystemEntityType.notFound &&
        type != FileSystemEntityType.file) {
      throw const FormatException('保存目标不是普通文件');
    }
    await File(path).writeAsBytes(bytes, flush: true);
  }

  Future<void> _showPreviewSheet(LocalBackupPreview preview) async {
    if (!mounted) return;
    setState(() => _previewSheetOpen = true);
    try {
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        showDragHandle: true,
        sheetAnimationStyle: appShouldReduceMotion(context)
            ? AnimationStyle.noAnimation
            : null,
        builder: (BuildContext sheetContext) {
          return StatefulBuilder(
            builder: (BuildContext innerContext, StateSetter sheetSetState) {
              final theme = Theme.of(innerContext);
              final maxHeight = MediaQuery.sizeOf(innerContext).height * 0.85;
              return ConstrainedBox(
                constraints: BoxConstraints(maxHeight: maxHeight),
                child: Column(
                  key: localBackupPreviewKey,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 8, 4),
                      child: Row(
                        children: <Widget>[
                          Expanded(
                            child: Text(
                              '备份预览',
                              style: theme.textTheme.titleMedium,
                            ),
                          ),
                          IconButton(
                            tooltip: '关闭',
                            onPressed: _canAct
                                ? () => Navigator.of(innerContext).pop()
                                : null,
                            icon: const Icon(Icons.close),
                          ),
                        ],
                      ),
                    ),
                    Flexible(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            if (_message != null &&
                                (_inFlightWork ||
                                    _statusTone ==
                                        _BackupStatusTone.error)) ...<Widget>[
                              _buildStatusBanner(innerContext),
                              const SizedBox(height: 8),
                            ],
                            Text('格式版本：${preview.formatVersion}'),
                            Text(
                              '创建时间：${_formatSnapshotTimestamp(preview.createdAt)}',
                            ),
                            const SizedBox(height: 4),
                            for (final category in LocalBackupCategory.values)
                              CheckboxListTile(
                                key: localBackupRestoreCategoryKey(category),
                                dense: true,
                                contentPadding: EdgeInsets.zero,
                                controlAffinity:
                                    ListTileControlAffinity.leading,
                                title: Text(
                                  _previewCategoryLabel(
                                    category,
                                    preview.counts,
                                  ),
                                ),
                                value: _restoreCategories.contains(category),
                                onChanged: _canAct
                                    ? (value) {
                                        _toggleRestoreCategory(category, value);
                                        sheetSetState(() {});
                                      }
                                    : null,
                              ),
                            const SizedBox(height: 8),
                            const Text(_restoreScope),
                            const SizedBox(height: 8),
                            Text(preview.refreshNotice),
                            const SizedBox(height: 12),
                            SizedBox(
                              width: double.infinity,
                              child: FilledButton(
                                key: localBackupRestoreButtonKey,
                                onPressed:
                                    _canAct && _restoreCategories.isNotEmpty
                                    ? () => _restoreBackup(
                                        sheetContext: innerContext,
                                        sheetSetState: sheetSetState,
                                      )
                                    : null,
                                child: const Text('确认恢复此备份'),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              );
            },
          );
        },
      );
    } finally {
      if (mounted) {
        setState(() {
          _previewSheetOpen = false;
          if (identical(_preview, preview)) {
            _preview = null;
          }
        });
      }
    }
  }

  Future<void> _restoreBackup({
    BuildContext? sheetContext,
    StateSetter? sheetSetState,
  }) async {
    final preview = _preview;
    if (preview == null || !_canAct || _restoreCategories.isEmpty) return;
    void refreshSheet() {
      if (sheetContext != null && sheetContext.mounted) {
        sheetSetState?.call(() {});
      }
    }

    // Lock before the dialog, not just before storage, to prevent double sends.
    setState(() => _busy = true);
    refreshSheet();
    var dialogAnswered = false;
    void answerDialog(BuildContext dialogContext, bool answer) {
      if (dialogAnswered) return;
      dialogAnswered = true;
      Navigator.of(dialogContext).pop(answer);
    }

    var restored = false;
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        animationStyle: appShouldReduceMotion(context)
            ? AnimationStyle.noAnimation
            : null,
        builder: (BuildContext dialogContext) => AlertDialog(
          title: const Text('确认恢复本地备份？'),
          scrollable: true,
          content: const Text(_idleWarning),
          actions: <Widget>[
            TextButton(
              onPressed: () => answerDialog(dialogContext, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => answerDialog(dialogContext, true),
              child: const Text('已停止阅读和编辑，确认恢复'),
            ),
          ],
        ),
      );
      if (!mounted) return;
      if (confirmed != true) {
        setState(() => _setStatus('已取消恢复；未修改本地数据。'));
        refreshSheet();
        return;
      }
      setState(() {
        _inFlightWork = true;
        _setStatus('正在恢复，请勿离开或编辑其他页面…');
      });
      refreshSheet();
      final selected = Set<LocalBackupCategory>.of(_restoreCategories);
      final result = await widget.engine.restoreBackup(
        preview,
        confirmed: true,
        categories: selected,
      );
      if (mounted) {
        restored = true;
        setState(() {
          _preview = null;
          _setStatus(
            '历史导入 ${result.historyImported} 条，保留 ${result.historyPreserved} 条；'
            '写入 ${result.propertiesReplaced} 项本地设置（含合并项，不含跳过项）。\n'
            '${result.refreshNotice}',
            tone: _BackupStatusTone.success,
          );
        });
      }
    } catch (_) {
      _showFailure('恢复失败，未确认完成。请检查备份后重试。');
      refreshSheet();
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _inFlightWork = false;
        });
        refreshSheet();
      }
    }
    if (restored && sheetContext != null && sheetContext.mounted) {
      Navigator.of(sheetContext).pop();
    }
  }

  void _showFailure(String message) {
    // Do not expose plugin exceptions, file paths, payloads or storage details.
    if (mounted) {
      setState(() => _setStatus(message, tone: _BackupStatusTone.error));
    }
  }

  void _toggleExportCategory(LocalBackupCategory category, bool? checked) {
    if (!_canAct) return;
    setState(() {
      if (checked == true) {
        _exportCategories.add(category);
      } else {
        _exportCategories.remove(category);
      }
    });
  }

  void _toggleRestoreCategory(LocalBackupCategory category, bool? checked) {
    if (!_canAct) return;
    setState(() {
      if (checked == true) {
        _restoreCategories.add(category);
      } else {
        _restoreCategories.remove(category);
      }
    });
  }

  Widget _buildStatusBanner(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final isError = !_inFlightWork && _statusTone == _BackupStatusTone.error;
    final isSuccess =
        !_inFlightWork && _statusTone == _BackupStatusTone.success;
    final backgroundColor = isError
        ? colorScheme.errorContainer
        : colorScheme.surfaceContainerLow;
    final foregroundColor = isError
        ? colorScheme.onErrorContainer
        : colorScheme.onSurface;
    final borderColor = isError
        ? colorScheme.error.withValues(alpha: 0.4)
        : colorScheme.outlineVariant;

    final Widget leading;
    if (_inFlightWork) {
      leading = SizedBox(
        width: 18,
        height: 18,
        child: CircularProgressIndicator(
          strokeWidth: 2,
          color: colorScheme.primary,
        ),
      );
    } else if (isError) {
      leading = Icon(Icons.error_outline, size: 20, color: foregroundColor);
    } else if (isSuccess) {
      leading = Icon(
        Icons.check_circle_outline,
        size: 20,
        color: colorScheme.primary,
      );
    } else {
      leading = Icon(
        Icons.info_outline,
        size: 20,
        color: colorScheme.onSurfaceVariant,
      );
    }

    return Semantics(
      liveRegion: true,
      child: Container(
        key: localBackupStatusBannerKey,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: backgroundColor,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: borderColor),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Padding(padding: const EdgeInsets.only(top: 1), child: leading),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                _message!,
                style: Theme.of(
                  context,
                ).textTheme.bodyMedium?.copyWith(color: foregroundColor),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return PopScope(
      canPop: !_busy,
      child: Scaffold(
        appBar: AppBar(title: const Text('本地备份与恢复')),
        body: SafeArea(
          child: Column(
            children: <Widget>[
              if (_message != null && !_previewSheetOpen)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                  child: _buildStatusBanner(context),
                ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.all(16),
                  children: <Widget>[
                    Card(
                      clipBehavior: Clip.antiAlias,
                      child: ExpansionTile(
                        key: localBackupSafetyNoticeKey,
                        shape: const Border(),
                        collapsedShape: const Border(),
                        leading: Icon(
                          Icons.shield_outlined,
                          color: colorScheme.onSurfaceVariant,
                        ),
                        title: const Text('安全与备份说明'),
                        subtitle: const Text('仅保存在本地，备份未加密、无密码保护，请勿分享。'),
                        childrenPadding: const EdgeInsets.fromLTRB(
                          16,
                          0,
                          16,
                          16,
                        ),
                        expandedCrossAxisAlignment: CrossAxisAlignment.start,
                        children: const <Widget>[
                          Text(
                            '仅保存在本地，不会上传或联网同步。备份是未加密、无密码保护的本地文件，'
                            '可能暴露阅读历史与偏好，请勿分享。系统文件选择器中的云端位置由系统提供，请仅选择本地位置。',
                          ),
                          SizedBox(height: 10),
                          Text(
                            '包含：阅读历史、本地书架标记、阅读列表、发现规则、本地推荐开关和样式，以及部分外观与阅读偏好。',
                          ),
                          SizedBox(height: 8),
                          Text(_exclusions),
                          SizedBox(height: 8),
                          Text(_restoreWarning),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      key: localBackupExportButtonKey,
                      onPressed: _canAct && _exportCategories.isNotEmpty
                          ? _exportBackup
                          : null,
                      icon: const Icon(Icons.upload_file),
                      label: const Text('导出本地备份'),
                    ),
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      key: localBackupImportButtonKey,
                      onPressed: _canAct ? _chooseBackup : null,
                      icon: const Icon(Icons.folder_open),
                      label: const Text('选择备份并预览'),
                    ),
                    const SizedBox(height: 12),
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              '导出内容选择',
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                            const SizedBox(height: 4),
                            for (final category in LocalBackupCategory.values)
                              CheckboxListTile(
                                key: localBackupExportCategoryKey(category),
                                dense: true,
                                contentPadding: EdgeInsets.zero,
                                controlAffinity:
                                    ListTileControlAffinity.leading,
                                title: Text(_categoryTitle(category)),
                                value: _exportCategories.contains(category),
                                onChanged: _canAct
                                    ? (value) =>
                                          _toggleExportCategory(category, value)
                                    : null,
                              ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              '启动时自动备份',
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                            const SizedBox(height: 8),
                            const Text(_autoBackupStorageNotice),
                            const SizedBox(height: 8),
                            ListTile(
                              key: localBackupAutoIntervalKey,
                              contentPadding: EdgeInsets.zero,
                              title: const Text('自动备份频率'),
                              subtitle: Text(_autoInterval.label),
                              trailing: const Icon(Icons.chevron_right),
                              onTap: _canAct ? _chooseAutoInterval : null,
                            ),
                            ListTile(
                              key: localBackupAutoRetentionKey,
                              contentPadding: EdgeInsets.zero,
                              title: const Text('保留快照份数'),
                              subtitle: Text('最多 $_autoRetention 份'),
                              trailing: const Icon(Icons.chevron_right),
                              onTap: _canAct ? _chooseAutoRetention : null,
                            ),
                            const Divider(),
                            Text(
                              '本地自动备份快照',
                              style: Theme.of(context).textTheme.titleSmall,
                            ),
                            const SizedBox(height: 8),
                            Column(
                              key: localBackupAutoSnapshotsKey,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: _snapshots.isEmpty
                                  ? const <Widget>[
                                      Text('暂无自动备份快照。开启后将在满足间隔的下次启动时自动保存。'),
                                    ]
                                  : <Widget>[
                                      for (final snapshot in _snapshots)
                                        Padding(
                                          padding: const EdgeInsets.only(
                                            bottom: 12,
                                          ),
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: <Widget>[
                                              Text(
                                                _formatSnapshotTimestamp(
                                                  snapshot.createdAt,
                                                ),
                                                style: Theme.of(
                                                  context,
                                                ).textTheme.bodyMedium,
                                              ),
                                              Text(
                                                '${snapshot.fileName} · '
                                                '${formatBackupFileSize(snapshot.sizeBytes)}',
                                                style: Theme.of(
                                                  context,
                                                ).textTheme.bodySmall,
                                              ),
                                              const SizedBox(height: 4),
                                              Wrap(
                                                spacing: 8,
                                                runSpacing: 4,
                                                children: <Widget>[
                                                  OutlinedButton(
                                                    key:
                                                        localBackupAutoPreviewKey(
                                                          snapshot.fileName,
                                                        ),
                                                    onPressed: _canAct
                                                        ? () =>
                                                              _previewAutoSnapshot(
                                                                snapshot,
                                                              )
                                                        : null,
                                                    child: const Text('预览恢复'),
                                                  ),
                                                  TextButton(
                                                    key:
                                                        localBackupAutoExportKey(
                                                          snapshot.fileName,
                                                        ),
                                                    onPressed: _canAct
                                                        ? () =>
                                                              _exportAutoSnapshot(
                                                                snapshot,
                                                              )
                                                        : null,
                                                    child: const Text('导出副本'),
                                                  ),
                                                ],
                                              ),
                                            ],
                                          ),
                                        ),
                                    ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
