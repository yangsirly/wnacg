import 'dart:async' show unawaited;
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show Clipboard, ClipboardData, PlatformException;
import 'package:path/path.dart' as p;
import 'package:permission_handler/permission_handler.dart';
import 'package:wnacg/backend/export.dart'
    show
        ExportCancelToken,
        ExportCancelledException,
        ExportException,
        ExportProgress,
        ExportProgressCallback;
import 'package:wnacg/backend/export_path_policy.dart';
import 'package:wnacg/backend/saf_export.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
import '../basic/commons.dart';
import '../configs/android_version.dart';
import '../configs/content_convert.dart';
import 'download_info_screen.dart';

const Key exportingDestinationCardKey = Key('EXPORTING_DESTINATION_CARD');
const Key exportingPickFolderButtonKey = Key('EXPORTING_PICK_FOLDER_BUTTON');
const Key exportingZipFormatCardKey = Key('EXPORTING_FORMAT_ZIP_CARD');
const Key exportingCbzFormatCardKey = Key('EXPORTING_FORMAT_CBZ_CARD');
const Key exportingPdfFormatCardKey = Key('EXPORTING_FORMAT_PDF_CARD');
const Key exportingProgressBarKey = Key('EXPORTING_PROGRESS_BAR');
const Key exportingPreflightStatusKey = Key('EXPORTING_PREFLIGHT_STATUS');
const Key exportingCopyPathButtonKey = Key('EXPORTING_COPY_PATH_BUTTON');
const Key exportingDoneButtonKey = Key('EXPORTING_DONE_BUTTON');
const Key exportingRetryButtonKey = Key('EXPORTING_RETRY_BUTTON');
const Key exportingCheckIntegrityButtonKey = Key(
  'EXPORTING_CHECK_INTEGRITY_BUTTON',
);
const Key exportingChangeFolderButtonKey = Key(
  'EXPORTING_CHANGE_FOLDER_BUTTON',
);
const Key exportingErrorBackButtonKey = Key('EXPORTING_ERROR_BACK_BUTTON');
const Key exportingCancelledBackButtonKey = Key(
  'EXPORTING_CANCELLED_BACK_BUTTON',
);
const Key exportingPermissionSettingsDialogKey = Key(
  'EXPORTING_PERMISSION_SETTINGS_DIALOG',
);
const Key exportingOpenSettingsButtonKey = Key(
  'EXPORTING_OPEN_SETTINGS_BUTTON',
);

@visibleForTesting
bool? debugExportIsAndroidOverride;

@visibleForTesting
int? debugExportAndroidSdkIntOverride;

class _ExportFormatOption {
  final int type;
  final Key cardKey;
  final IconData icon;
  final String title;
  final String subtitle;

  const _ExportFormatOption({
    required this.type,
    required this.cardKey,
    required this.icon,
    required this.title,
    required this.subtitle,
  });
}

const List<_ExportFormatOption> _exportFormatOptions = <_ExportFormatOption>[
  _ExportFormatOption(
    type: 1,
    cardKey: exportingZipFormatCardKey,
    icon: Icons.folder_zip_outlined,
    title: 'ZIP 图片压缩包',
    subtitle: '通用图片压缩包，适合电脑解压或任意看图软件打开（.jpegs.zip）',
  ),
  _ExportFormatOption(
    type: 2,
    cardKey: exportingCbzFormatCardKey,
    icon: Icons.menu_book_outlined,
    title: 'CBZ 漫画包',
    subtitle: '标准漫画归档格式，兼容主流本地漫画阅读器（.cbz）',
  ),
  _ExportFormatOption(
    type: 3,
    cardKey: exportingPdfFormatCardKey,
    icon: Icons.picture_as_pdf_outlined,
    title: 'PDF 文档',
    subtitle: '单文件文档格式，便于跨设备阅读、归档与打印分享（.pdf）',
  ),
];

String _formatLabelForType(int? type) {
  for (final option in _exportFormatOptions) {
    if (option.type == type) {
      return option.title;
    }
  }
  return '导出文件';
}

double? _computeOverallExportProgress(ExportProgress? progress) {
  if (progress == null || progress.totalComics <= 0) {
    return null;
  }
  final double currentFraction = progress.totalPages > 0
      ? (progress.currentPage / progress.totalPages).clamp(0.0, 1.0)
      : 0.0;
  return ((progress.completedComics + currentFraction) / progress.totalComics)
      .clamp(0.0, 1.0);
}

const String _iosFilesLocationLabel = 'iOS “文件”应用（本应用目录）';

AndroidExportPermissionStatus _mapPermissionStatus(PermissionStatus status) {
  if (status.isGranted) {
    return AndroidExportPermissionStatus.granted;
  }
  if (status.isPermanentlyDenied || status.isRestricted) {
    return AndroidExportPermissionStatus.permanentlyDenied;
  }
  return AndroidExportPermissionStatus.denied;
}

String _displayCancelledFolderLabel(
  String folder, {
  String? savedLabel,
  required bool isIOS,
  required bool isAndroid,
}) {
  if (isIOS) {
    return _iosFilesLocationLabel;
  }
  final normalized = folder.trim().replaceAll(RegExp(r'[/\\]+$'), '');
  if (normalized.isEmpty) {
    return '';
  }
  if (normalized.startsWith('content://')) {
    return formatExportDestinationLabel(normalized, savedLabel: savedLabel);
  }
  if (isAndroid) {
    const primaryPrefixes = <String>[
      '/storage/emulated/0/',
      '/storage/self/primary/',
      '/sdcard/',
    ];
    for (final prefix in primaryPrefixes) {
      if (normalized.startsWith(prefix)) {
        final relative = normalized.substring(prefix.length);
        if (relative.isNotEmpty) {
          return relative;
        }
      }
    }
    if (normalized == '/storage/emulated/0' ||
        normalized == '/storage/self/primary' ||
        normalized == '/sdcard') {
      return '内部存储';
    }
  }
  final base = p.basename(normalized);
  return base.isNotEmpty ? base : normalized;
}

class ExportingScreen extends StatefulWidget {
  final List<int> selected;
  final bool? _isAndroidForTest;
  final bool? _isIOSForTest;
  final Future<AndroidExportPermissionOutcome> Function()?
  _requestAndroidPermissionForTest;
  final Future<bool> Function()? _openAppSettingsForTest;
  final Future<String> Function()? _iosGetDocumentDirForTest;
  final Future<void> Function(
    String folder,
    List<int> comicIds,
    int exportType, {
    ExportCancelToken? cancelToken,
    ExportProgressCallback? onProgress,
  })?
  _exportToDirForTest;
  final void Function(int comicId)? _onCheckIntegrityForTest;

  const ExportingScreen(
    this.selected, {
    super.key,
    @visibleForTesting bool? isAndroidForTest,
    @visibleForTesting bool? isIOSForTest,
    @visibleForTesting
    Future<AndroidExportPermissionOutcome> Function()?
    requestAndroidPermissionForTest,
    @visibleForTesting Future<bool> Function()? openAppSettingsForTest,
    @visibleForTesting Future<String> Function()? iosGetDocumentDirForTest,
    @visibleForTesting
    Future<void> Function(
      String folder,
      List<int> comicIds,
      int exportType, {
      ExportCancelToken? cancelToken,
      ExportProgressCallback? onProgress,
    })?
    exportToDirForTest,
    @visibleForTesting void Function(int comicId)? onCheckIntegrityForTest,
  }) : _isAndroidForTest = isAndroidForTest,
       _isIOSForTest = isIOSForTest,
       _requestAndroidPermissionForTest = requestAndroidPermissionForTest,
       _openAppSettingsForTest = openAppSettingsForTest,
       _iosGetDocumentDirForTest = iosGetDocumentDirForTest,
       _exportToDirForTest = exportToDirForTest,
       _onCheckIntegrityForTest = onCheckIntegrityForTest;

  @override
  State<StatefulWidget> createState() => _ExportingScreenState();
}

class _ExportingScreenState extends State<ExportingScreen> {
  static const int _statusIdle = 0;
  static const int _statusExporting = 1;
  static const int _statusFinished = 2;
  static const int _statusError = 3;
  static const int _statusCancelled = 4;

  bool get _isAndroid =>
      widget._isAndroidForTest ??
      debugExportIsAndroidOverride ??
      Platform.isAndroid;
  bool get _isIOS =>
      widget._isIOSForTest ??
      (debugExportIsAndroidOverride == true ? false : Platform.isIOS);

  int _exportStatus = _statusIdle;
  String _exportMessage = '';
  int? _failedComicId;
  int? _failedPageIndex;
  bool _failedIsIntegrityError = false;
  SavedExportDestination? _savedDestination;
  bool _savedDestinationExpired = false;
  String? _selectedFolder;
  String? _selectedFolderLabel;
  int? _selectedType;
  bool _choosingFolder = false;
  bool _cancelRequested = false;
  bool _popAfterCancel = false;
  int _cancelledCompletedCount = 0;
  bool _cancelledHasPendingTempCleanup = false;
  int _destinationLoadSeq = 0;
  ExportCancelToken? _cancelToken;
  ExportProgress? _progress;

  @override
  void initState() {
    super.initState();
    if (!_isIOS) {
      _loadRememberedDestination();
    }
  }

  Future<void> _loadRememberedDestination() async {
    final seq = ++_destinationLoadSeq;
    final loaded = await loadSavedExportDestination();
    if (!mounted || seq != _destinationLoadSeq) {
      return;
    }
    setState(() {
      _savedDestination = loaded;
      _savedDestinationExpired = false;
    });
  }

  @override
  void dispose() {
    _cancelToken?.cancel();
    super.dispose();
  }

  void _requestCancel({required bool popAfterCancel}) {
    if (_exportStatus != _statusExporting) {
      return;
    }
    if (popAfterCancel) {
      _popAfterCancel = true;
    }
    if (!_cancelRequested) {
      _cancelRequested = true;
      _cancelToken?.cancel();
    }
    if (mounted) {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: _exportStatus != _statusExporting,
      onPopInvokedWithResult: (bool didPop, Object? result) {
        if (didPop) {
          return;
        }
        if (_exportStatus == _statusExporting) {
          _requestCancel(popAfterCancel: true);
        }
      },
      child: Scaffold(
        appBar: AppBar(title: const Text('导出')),
        body: _buildBody(),
      ),
    );
  }

  Widget _buildBody() {
    switch (_exportStatus) {
      case _statusIdle:
        return _buildStart();
      case _statusExporting:
        return _buildExporting();
      case _statusFinished:
        return _buildFinish();
      case _statusError:
        return _buildError();
      case _statusCancelled:
        return _buildCancelled();
      default:
        return const SizedBox.shrink();
    }
  }

  Widget _buildStart() {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final disabled = _choosingFolder || widget.selected.isEmpty;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Card(
            margin: EdgeInsets.zero,
            color: colorScheme.primaryContainer.withValues(alpha: 0.45),
            elevation: 0,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(
                color: colorScheme.primary.withValues(alpha: 0.2),
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  Icon(
                    Icons.collections_bookmark_outlined,
                    color: colorScheme.primary,
                    size: 28,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '您一共选择了 ${widget.selected.length} 部漫画',
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '仅导出已完成下载的漫画，同名文件将自动编号避免覆盖',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 20),
          if (!_isIOS) ...[
            Text(
              '导出文件夹',
              style: theme.textTheme.titleSmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 10),
            _buildDestinationCard(context),
            const SizedBox(height: 20),
          ],
          Text(
            '选择导出格式',
            style: theme.textTheme.titleSmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
          if (!_isIOS &&
              _savedDestination != null &&
              !_savedDestinationExpired) ...[
            const SizedBox(height: 4),
            Text(
              '点击格式即可直接导出到上方文件夹',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.outline,
              ),
            ),
          ],
          const SizedBox(height: 10),
          for (var i = 0; i < _exportFormatOptions.length; i++) ...[
            if (i > 0) const SizedBox(height: 12),
            _buildFormatCard(
              context,
              _exportFormatOptions[i],
              disabled: disabled,
            ),
          ],
          if (_isAndroid || _isIOS) ...[
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: colorScheme.surfaceContainerLow,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.info_outline,
                    size: 18,
                    color: colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _isAndroid
                          ? '通过系统文件夹授权安全写入，随时可在上方更换目标位置'
                          : 'iOS设备请在“文件”应用中查看导出的文件',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildDestinationCard(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final saved = _savedDestination;
    final hasSaved = saved != null;

    final String titleText = hasSaved ? saved.readableLabel : '未选择导出文件夹';
    final String subtitleText;
    final Color subtitleColor;
    if (hasSaved && _savedDestinationExpired) {
      subtitleText = '文件夹授权已失效，请重新选择';
      subtitleColor = colorScheme.error;
    } else if (hasSaved && (saved.isSafTree || _isAndroid)) {
      subtitleText = '已记住此文件夹 · 无需全部文件访问权限';
      subtitleColor = colorScheme.onSurfaceVariant;
    } else if (hasSaved) {
      subtitleText = '已记住此文件夹';
      subtitleColor = colorScheme.onSurfaceVariant;
    } else {
      subtitleText = '首次导出时将打开系统文件夹选择器';
      subtitleColor = colorScheme.onSurfaceVariant;
    }

    return Card(
      key: exportingDestinationCardKey,
      margin: EdgeInsets.zero,
      elevation: 0,
      color: colorScheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: _savedDestinationExpired
              ? colorScheme.error.withValues(alpha: 0.45)
              : colorScheme.outlineVariant,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: _savedDestinationExpired
                    ? colorScheme.errorContainer
                    : colorScheme.primaryContainer.withValues(alpha: 0.65),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(
                _savedDestinationExpired
                    ? Icons.folder_off_outlined
                    : Icons.folder,
                color: _savedDestinationExpired
                    ? colorScheme.error
                    : colorScheme.primary,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    titleText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitleText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: subtitleColor,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            OutlinedButton(
              key: exportingPickFolderButtonKey,
              onPressed: _choosingFolder ? null : _pickAndSaveFolderOnly,
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                minimumSize: const Size(0, 36),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
              child: Text(hasSaved ? '更换文件夹' : '选择文件夹'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFormatCard(
    BuildContext context,
    _ExportFormatOption option, {
    required bool disabled,
  }) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Card(
      key: option.cardKey,
      margin: EdgeInsets.zero,
      elevation: 0,
      color: colorScheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: theme.dividerColor),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: disabled ? null : () => _onFormatSelected(option.type),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: colorScheme.secondaryContainer,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(
                  option.icon,
                  color: colorScheme.onSecondaryContainer,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      option.title,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      option.subtitle,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Icon(
                Icons.chevron_right,
                color: disabled
                    ? colorScheme.onSurface.withValues(alpha: 0.3)
                    : colorScheme.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildExporting() {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final progress = _progress;
    final overallProgress = _computeOverallExportProgress(progress);
    final percentText = overallProgress != null
        ? '${(overallProgress * 100).round()}%'
        : null;
    final currentTitle = progress?.currentComicTitle.trim() ?? '';
    final int currentComicNumber = progress != null && progress.totalComics > 0
        ? (progress.completedComics + 1).clamp(1, progress.totalComics)
        : 0;

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              _cancelRequested ? '正在取消导出，正在清理临时文件...' : '导出中...',
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            if (_selectedType != null) ...[
              const SizedBox(height: 6),
              Text(
                _formatLabelForType(_selectedType),
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            if (currentTitle.isNotEmpty) ...[
              const SizedBox(height: 16),
              CcText(
                currentTitle,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
            const SizedBox(height: 16),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                key: exportingProgressBarKey,
                value: overallProgress,
                minHeight: 8,
              ),
            ),
            const SizedBox(height: 10),
            if (progress != null)
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Text(
                      '第 $currentComicNumber / ${progress.totalComics} 部 · '
                      '第 ${progress.currentPage} / ${progress.totalPages} 页',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  if (percentText != null)
                    Text(
                      percentText,
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: colorScheme.primary,
                      ),
                    ),
                ],
              )
            else if (!_cancelRequested)
              Text(
                '正在校验本地漫画文件与目标目录，准备开始导出（共 ${widget.selected.length} 部）...',
                key: exportingPreflightStatusKey,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            const SizedBox(height: 24),
            Center(
              child: OutlinedButton(
                onPressed: _cancelRequested
                    ? null
                    : () => _requestCancel(popAfterCancel: false),
                child: Text(_cancelRequested ? '正在取消...' : '取消导出'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFinish() {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final folder = formatExportDestinationLabel(
      _selectedFolder ?? '',
      savedLabel: _selectedFolderLabel,
    );
    final formatLabel = _formatLabelForType(_selectedType);
    final exportedCount = widget.selected.length;

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Icon(
              Icons.check_circle_outline,
              size: 56,
              color: theme.brightness == Brightness.dark
                  ? Colors.green.shade300
                  : Colors.green.shade700,
            ),
            const SizedBox(height: 12),
            Text(
              '导出完成',
              textAlign: TextAlign.center,
              style: theme.textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 16),
            Card(
              margin: EdgeInsets.zero,
              elevation: 0,
              color: colorScheme.surfaceContainerLow,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: BorderSide(color: theme.dividerColor),
              ),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '已导出 $exportedCount 部漫画 · $formatLabel',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (_isIOS) ...[
                      const SizedBox(height: 10),
                      Text(
                        '保存位置',
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '已保存到 $_iosFilesLocationLabel，请打开“文件”应用查看导出的漫画',
                        style: theme.textTheme.bodySmall,
                      ),
                    ] else if (folder.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Text(
                        '保存路径',
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 4),
                      SelectableText(folder, style: theme.textTheme.bodySmall),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(height: 20),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 12,
              runSpacing: 10,
              children: [
                if (folder.isNotEmpty && !_isIOS)
                  OutlinedButton.icon(
                    key: exportingCopyPathButtonKey,
                    onPressed: () async {
                      await Clipboard.setData(ClipboardData(text: folder));
                      if (mounted) {
                        defaultToast(context, '已复制导出路径');
                      }
                    },
                    icon: const Icon(Icons.copy_outlined, size: 18),
                    label: const Text('复制路径'),
                  ),
                FilledButton(
                  key: exportingDoneButtonKey,
                  onPressed: () {
                    Navigator.pop(context);
                  },
                  child: const Text('完成'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCancelled() {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final formatLabel = _formatLabelForType(_selectedType);
    final folder = _selectedFolder ?? '';
    final locationLabel = _displayCancelledFolderLabel(
      folder,
      savedLabel: _selectedFolderLabel,
      isIOS: _isIOS,
      isAndroid: _isAndroid,
    );
    final canRetrySameFolder = folder.isNotEmpty && _selectedType != null;
    final canChangeFolder = _selectedType != null;
    final statusSummary = _cancelledHasPendingTempCleanup
        ? (_cancelledCompletedCount > 0
              ? '部分未完成的临时文件当前被占用，将在下次导出时自动清理，已保留 $_cancelledCompletedCount 部已完成导出的漫画'
              : '部分未完成的临时文件当前被占用，将在下次导出时自动清理')
        : (_cancelledCompletedCount > 0
              ? '已清理未完成的临时文件，已保留 $_cancelledCompletedCount 部已完成导出的漫画'
              : '已清理未完成的临时文件');

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Icon(
              Icons.cancel_outlined,
              size: 56,
              color: theme.brightness == Brightness.dark
                  ? Colors.amber.shade300
                  : Colors.amber.shade800,
            ),
            const SizedBox(height: 12),
            Text(
              '导出已取消',
              textAlign: TextAlign.center,
              style: theme.textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 16),
            Card(
              margin: EdgeInsets.zero,
              elevation: 0,
              color: colorScheme.surfaceContainerLow,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: BorderSide(color: theme.dividerColor),
              ),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '已取消 · $formatLabel',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      statusSummary,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                    if (locationLabel.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Divider(height: 1, color: theme.dividerColor),
                      const SizedBox(height: 10),
                      Text(
                        '保存位置：$locationLabel',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(height: 20),
            if (canRetrySameFolder) ...[
              FilledButton.icon(
                key: exportingRetryButtonKey,
                onPressed: _choosingFolder
                    ? null
                    : () => _runExport(
                        folder: folder,
                        displayLabel: _selectedFolderLabel,
                        type: _selectedType!,
                      ),
                icon: const Icon(Icons.refresh, size: 18),
                label: const Text('重新导出'),
              ),
              const SizedBox(height: 10),
            ],
            if (canChangeFolder) ...[
              OutlinedButton.icon(
                key: exportingChangeFolderButtonKey,
                onPressed: _choosingFolder
                    ? null
                    : () => _pickFolderAndExport(_selectedType!),
                icon: const Icon(Icons.folder_open_outlined, size: 18),
                label: const Text('更换文件夹'),
              ),
              const SizedBox(height: 6),
            ],
            TextButton(
              key: exportingCancelledBackButtonKey,
              onPressed: () {
                Navigator.pop(context);
              },
              child: const Text('返回'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildError() {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final canRetrySameFolder =
        _selectedFolder != null &&
        _selectedFolder!.isNotEmpty &&
        _selectedType != null;
    final canChangeFolder = _selectedType != null;
    final progress = _progress;
    final String? failedTitle =
        (_failedComicId != null &&
            progress != null &&
            progress.currentComicId == _failedComicId &&
            progress.currentComicTitle.trim().isNotEmpty)
        ? progress.currentComicTitle.trim()
        : null;
    final int? integrityTargetComicId = _failedIsIntegrityError
        ? (_failedComicId ??
              (widget.selected.length == 1 ? widget.selected.first : null))
        : null;

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Icon(Icons.error_outline, size: 52, color: colorScheme.error),
            const SizedBox(height: 12),
            Text(
              '导出失败',
              textAlign: TextAlign.center,
              style: theme.textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 14),
            Card(
              margin: EdgeInsets.zero,
              elevation: 0,
              color: colorScheme.errorContainer.withValues(alpha: 0.4),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: BorderSide(
                  color: colorScheme.error.withValues(alpha: 0.3),
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _exportMessage,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: colorScheme.onSurface,
                      ),
                    ),
                    if (_failedComicId != null || failedTitle != null) ...[
                      const SizedBox(height: 8),
                      CcText(
                        _formatFailedItemDetails(
                          comicId: _failedComicId,
                          comicTitle: failedTitle,
                          pageIndex: _failedPageIndex,
                        ),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(height: 20),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 10,
              runSpacing: 10,
              children: [
                if (integrityTargetComicId != null)
                  FilledButton.icon(
                    key: exportingCheckIntegrityButtonKey,
                    onPressed: _choosingFolder
                        ? null
                        : () => _openIntegrityCheck(
                            comicId: integrityTargetComicId,
                            title: failedTitle ?? '',
                          ),
                    icon: const Icon(Icons.verified_outlined, size: 18),
                    label: const Text('检查并修复完整性'),
                  ),
                if (canRetrySameFolder)
                  FilledButton.icon(
                    key: exportingRetryButtonKey,
                    onPressed: _choosingFolder
                        ? null
                        : () => _runExport(
                            folder: _selectedFolder!,
                            displayLabel: _selectedFolderLabel,
                            type: _selectedType!,
                          ),
                    icon: const Icon(Icons.refresh, size: 18),
                    label: const Text('重试'),
                  ),
                if (canChangeFolder)
                  OutlinedButton.icon(
                    key: exportingChangeFolderButtonKey,
                    onPressed: _choosingFolder
                        ? null
                        : () => _pickFolderAndExport(_selectedType!),
                    icon: const Icon(Icons.folder_open_outlined, size: 18),
                    label: const Text('更换文件夹'),
                  ),
                TextButton(
                  key: exportingErrorBackButtonKey,
                  onPressed: () {
                    Navigator.pop(context);
                  },
                  child: const Text('返回'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  void _openIntegrityCheck({required int comicId, required String title}) {
    final testHook = widget._onCheckIntegrityForTest;
    if (testHook != null) {
      testHook(comicId);
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) {
          return DownloadInfoScreen(
            ComicDownloadDto(
              host: '',
              id: comicId,
              cover: '',
              title: title,
              status: 1,
              coverDownload: false,
              fetchedInfo: true,
              fetchPage: true,
              pageCount: 0,
              pageDown: 0,
              deleting: false,
              coverPath: '',
            ),
            autoCheckIntegrity: true,
          );
        },
      ),
    );
  }

  String _formatFailedItemDetails({
    required int? comicId,
    required String? comicTitle,
    required int? pageIndex,
  }) {
    final parts = <String>[];
    if (comicTitle != null && comicTitle.isNotEmpty) {
      parts.add('《$comicTitle》');
    }
    if (comicId != null) {
      parts.add('漫画 ID: $comicId');
    }
    if (pageIndex != null) {
      parts.add('第 ${pageIndex + 1} 页');
    }
    return '出错位置：${parts.join(' · ')}';
  }

  Future<void> _pickAndSaveFolderOnly() async {
    if (_choosingFolder || _exportStatus == _statusExporting) {
      return;
    }
    setState(() {
      _choosingFolder = true;
    });

    SavedExportDestination? picked;
    try {
      picked = await _chooseDestination(
        previousTarget: _savedDestination?.target,
      );
    } catch (_) {
      if (mounted) {
        defaultToast(context, '无法选择文件夹，请重试');
      }
      return;
    } finally {
      if (mounted) {
        setState(() {
          _choosingFolder = false;
        });
      }
    }

    if (!mounted || picked == null) {
      return;
    }

    await _persistDestination(picked);
  }

  Future<void> _onFormatSelected(int type) async {
    if (_choosingFolder || _exportStatus == _statusExporting) {
      return;
    }
    if (_isIOS) {
      await _pickFolderAndExport(type);
      return;
    }

    final saved = _savedDestination;
    if (saved == null || _savedDestinationExpired) {
      await _pickFolderAndExport(type);
      return;
    }

    if (saved.isSafTree) {
      setState(() {
        _choosingFolder = true;
      });
      SafTreeAccessResult access;
      try {
        access = await safExportBridge.checkTreeAccess(saved.target);
      } catch (_) {
        access = const SafTreeAccessResult(accessible: false, reason: 'error');
      } finally {
        if (mounted) {
          setState(() {
            _choosingFolder = false;
          });
        }
      }
      if (!mounted) {
        return;
      }
      if (!access.accessible) {
        await _clearBrokenDestination('原导出文件夹授权已失效或已被删除，请重新选择');
        if (!mounted) {
          return;
        }
        await _pickFolderAndExport(type);
        return;
      }
      final label = formatExportDestinationLabel(
        saved.target,
        savedLabel: access.displayLabel ?? saved.displayLabel,
      );
      if (label != saved.displayLabel) {
        await _persistDestination(
          SavedExportDestination(
            mode: saved.mode,
            target: saved.target,
            displayLabel: label,
          ),
        );
      }
      await _runExport(folder: saved.target, displayLabel: label, type: type);
      return;
    }

    // Direct filesystem path (desktop or legacy Android): verify it still exists.
    final problem = await describeUnsafeExportFolder(
      saved.target,
      isAndroid: _isAndroid,
    );
    var exists = false;
    if (problem == null) {
      try {
        exists = await Directory(saved.target).exists();
      } catch (_) {
        exists = false;
      }
    }
    if (!mounted) {
      return;
    }
    if (problem != null || !exists) {
      await _clearBrokenDestination('原导出文件夹不存在或不可访问，请重新选择');
      if (!mounted) {
        return;
      }
      await _pickFolderAndExport(type);
      return;
    }

    await _runExport(
      folder: saved.target,
      displayLabel: saved.readableLabel,
      type: type,
    );
  }

  Future<void> _persistDestination(
    SavedExportDestination destination, {
    bool awaitWrite = true,
  }) async {
    _destinationLoadSeq++;
    if (mounted) {
      setState(() {
        _savedDestination = destination;
        _savedDestinationExpired = false;
      });
    }
    final writeFuture = saveExportDestination(destination).catchError((_) {});
    if (awaitWrite) {
      await writeFuture;
    } else {
      unawaited(writeFuture);
    }
  }

  Future<void> _clearBrokenDestination(String message) async {
    _destinationLoadSeq++;
    try {
      await clearSavedExportDestination();
    } catch (_) {
      // Best-effort cleanup.
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _savedDestination = null;
      _savedDestinationExpired = false;
    });
    defaultToast(context, message);
  }

  Future<void> _pickFolderAndExport(int type) async {
    if (_choosingFolder || _exportStatus == _statusExporting) {
      return;
    }
    setState(() {
      _choosingFolder = true;
    });

    SavedExportDestination? picked;
    try {
      picked = await _chooseDestination(
        previousTarget: _savedDestination?.target,
      );
    } catch (_) {
      if (mounted) {
        defaultToast(context, '无法选择文件夹，请重试');
      }
      return;
    } finally {
      if (mounted) {
        setState(() {
          _choosingFolder = false;
        });
      }
    }

    if (!mounted || picked == null) {
      return;
    }

    if (!_isIOS) {
      await _persistDestination(picked, awaitWrite: false);
    }

    await _runExport(
      folder: picked.target,
      displayLabel: picked.readableLabel,
      type: type,
    );
  }

  Future<void> _runExport({
    required String folder,
    String? displayLabel,
    required int type,
  }) async {
    if (_exportStatus == _statusExporting) {
      return;
    }
    final resolvedLabel = formatExportDestinationLabel(
      folder,
      savedLabel: displayLabel,
    );
    final token = ExportCancelToken();
    setState(() {
      _selectedFolder = folder;
      _selectedFolderLabel = resolvedLabel;
      _selectedType = type;
      _exportStatus = _statusExporting;
      _exportMessage = '';
      _failedComicId = null;
      _failedPageIndex = null;
      _failedIsIntegrityError = false;
      _cancelRequested = false;
      _popAfterCancel = false;
      _cancelledCompletedCount = 0;
      _cancelledHasPendingTempCleanup = false;
      _progress = null;
      _cancelToken = token;
    });

    try {
      final exportFn = widget._exportToDirForTest ?? methods.exportToDir;
      await exportFn(
        folder,
        widget.selected,
        type,
        cancelToken: token,
        onProgress: (ExportProgress progress) {
          if (!mounted) {
            return;
          }
          setState(() {
            _progress = progress;
          });
        },
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _cancelToken = null;
        _cancelRequested = false;
        _popAfterCancel = false;
        _exportStatus = _statusFinished;
      });
    } on ExportCancelledException catch (e) {
      if (!mounted) {
        return;
      }
      final shouldPop = _popAfterCancel;
      setState(() {
        _cancelToken = null;
        _cancelRequested = false;
        _popAfterCancel = false;
        _cancelledCompletedCount = e.completedCount;
        _cancelledHasPendingTempCleanup = e.hasPendingTempCleanup;
        _exportStatus = _statusCancelled;
      });
      if (shouldPop && Navigator.of(context).canPop()) {
        Navigator.of(context).pop();
      }
    } catch (e) {
      if (!mounted) {
        return;
      }
      final isSafExpired =
          e is ExportException &&
          (e.message.contains('Android SAF export folder access revoked') ||
              e.message.contains(
                'Android SAF export folder is not accessible',
              ));
      if (isSafExpired) {
        _destinationLoadSeq++;
        try {
          await clearSavedExportDestination();
        } catch (_) {}
      }
      if (!mounted) {
        return;
      }
      final location = _extractExportErrorLocation(e);
      setState(() {
        _cancelToken = null;
        _cancelRequested = false;
        _popAfterCancel = false;
        if (isSafExpired) {
          _savedDestination = null;
          _savedDestinationExpired = true;
        }
        _exportStatus = _statusError;
        _exportMessage = formatExportError(e);
        _failedComicId = location.comicId;
        _failedPageIndex = location.pageIndex;
        _failedIsIntegrityError = isExportIntegrityError(e);
      });
    }
  }

  Future<void> _showPermissionSettingsDialog() async {
    final shouldOpenSettings = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) {
        return AlertDialog(
          key: exportingPermissionSettingsDialogKey,
          title: const Text('需要存储权限'),
          content: const Text(
            '导出漫画需要访问设备存储空间。当前存储权限已被系统拒绝且不再提示，请前往系统应用设置中手动开启权限后再试。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              key: exportingOpenSettingsButtonKey,
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('前往设置'),
            ),
          ],
        );
      },
    );
    if (shouldOpenSettings == true) {
      final openSettingsFn = widget._openAppSettingsForTest ?? openAppSettings;
      try {
        await openSettingsFn();
      } catch (_) {
        // Ignore platform errors if settings cannot be opened.
      }
    }
  }

  Future<SavedExportDestination?> _chooseDestination({
    String? previousTarget,
  }) async {
    if (_isIOS) {
      if (await confirmDialog(
        context,
        '您确认导出吗',
        '将会导出到您iOS设备的"文件"应用中, 若存在同名文件将自动编号避免覆盖',
      )) {
        final getDocDir =
            widget._iosGetDocumentDirForTest ?? methods.iosGetDocumentDir;
        final dir = await getDocDir();
        return SavedExportDestination(
          mode: ExportDestinationMode.directPath,
          target: dir,
          displayLabel: dir,
        );
      }
      return null;
    }
    if (_isAndroid) {
      if (widget._requestAndroidPermissionForTest != null) {
        final outcome = await widget._requestAndroidPermissionForTest!();
        if (outcome != AndroidExportPermissionOutcome.granted) {
          if (mounted) {
            if (outcome == AndroidExportPermissionOutcome.permanentlyDenied) {
              await _showPermissionSettingsDialog();
            } else {
              defaultToast(
                context,
                outcome == AndroidExportPermissionOutcome.unknownVersion
                    ? '无法确认系统版本，请重试'
                    : '申请权限被拒绝',
              );
            }
          }
          return null;
        }
      } else {
        var sdkInt = debugExportAndroidSdkIntOverride ?? androidVersion;
        if (sdkInt <= 0) {
          try {
            sdkInt = await methods.androidGetVersion();
          } catch (_) {
            sdkInt = 0;
          }
        }
        if (sdkInt <= 0) {
          if (mounted) {
            defaultToast(context, '无法确认系统版本，请重试');
          }
          return null;
        }
        if (shouldUseAndroidSafExport(sdkInt)) {
          try {
            final picked = await safExportBridge.pickTree(
              previousTreeUri:
                  previousTarget != null && isAndroidSafTreeUri(previousTarget)
                  ? previousTarget
                  : null,
            );
            if (picked == null) {
              return null;
            }
            return SavedExportDestination(
              mode: ExportDestinationMode.safTree,
              target: picked.treeUri,
              displayLabel: picked.displayLabel,
            );
          } on PlatformException catch (e) {
            if (mounted) {
              final msg = e.code == 'SAF_NOT_WRITABLE'
                  ? '所选文件夹不可写入，请选择其他文件夹后重试'
                  : '无法授权所选文件夹，请重试';
              defaultToast(context, msg);
            }
            return null;
          }
        }
        // Legacy Android (< API 30): request legacy storage permission only.
        final outcome = await requestAndroidExportStoragePermission(
          cachedSdkInt: sdkInt,
          readSdkInt: methods.androidGetVersion,
          requestLegacyStorage: () async =>
              _mapPermissionStatus(await Permission.storage.request()),
        );
        if (outcome != AndroidExportPermissionOutcome.granted) {
          if (mounted) {
            if (outcome == AndroidExportPermissionOutcome.permanentlyDenied) {
              await _showPermissionSettingsDialog();
            } else {
              defaultToast(
                context,
                outcome == AndroidExportPermissionOutcome.unknownVersion
                    ? '无法确认系统版本，请重试'
                    : '申请权限被拒绝',
              );
            }
          }
          return null;
        }
      }
    }
    final initialDirectory =
        previousTarget != null &&
            previousTarget.isNotEmpty &&
            !previousTarget.startsWith('content://')
        ? previousTarget
        : null;
    final folder = await FilePicker.platform.getDirectoryPath(
      dialogTitle: '选择一个文件夹, 将文件保存到这里',
      initialDirectory: initialDirectory,
    );
    if (folder == null) {
      return null;
    }
    final problem = await describeUnsafeExportFolder(
      folder,
      isAndroid: _isAndroid,
    );
    if (problem != null) {
      if (mounted) {
        defaultToast(context, problem);
      }
      return null;
    }
    return SavedExportDestination(
      mode: ExportDestinationMode.directPath,
      target: folder,
      displayLabel: folder,
    );
  }
}

/// Returns a user-facing reason when [folder] (from the folder picker) must
/// not be used as an export destination, or `null` when it is safe.
@visibleForTesting
Future<String?> describeUnsafeExportFolder(
  String folder, {
  required bool isAndroid,
  Future<bool> Function(String path)? directoryExists,
  Future<String> Function(String path)? resolveSymbolicLinks,
}) async {
  if (isAndroid) {
    switch (await validateAndroidExportDirectory(
      folder,
      directoryExists: directoryExists,
      resolveSymbolicLinks: resolveSymbolicLinks,
    )) {
      case ExportFolderValidationResult.valid:
        return null;
      case ExportFolderValidationResult.notFound:
        return '所选文件夹不存在，请重新选择';
      case ExportFolderValidationResult.invalidOrUnsafe:
        return '所选位置无法直接写入，请选择手机存储里的具体文件夹（如 Download）后重试';
    }
  }
  if (!isSafeNonAndroidExportPath(folder)) {
    return '所选位置无效，请重新选择导出文件夹';
  }
  return null;
}

final RegExp _exportErrorLocationPattern = RegExp(
  r'\bcomic\s+(\d+)(?:\s+page\s+(\d+))?',
  caseSensitive: false,
);

({int? comicId, int? pageIndex}) _extractExportErrorLocation(Object error) {
  if (error is! ExportException) {
    return (comicId: null, pageIndex: null);
  }
  final match = _exportErrorLocationPattern.firstMatch(error.message);
  if (match == null) {
    return (comicId: null, pageIndex: null);
  }
  final comicId = int.tryParse(match.group(1) ?? '');
  final pageIndex = match.group(2) != null
      ? int.tryParse(match.group(2)!)
      : null;
  return (comicId: comicId, pageIndex: pageIndex);
}

String _appendExportErrorLocation(
  String baseMessage,
  ({int? comicId, int? pageIndex}) location,
) {
  if (location.comicId == null) {
    return baseMessage;
  }
  final suffix = location.pageIndex != null
      ? '（漫画 #${location.comicId} 第 ${location.pageIndex! + 1} 页）'
      : '（漫画 #${location.comicId}）';
  return '$baseMessage$suffix';
}

@visibleForTesting
bool isExportIntegrityError(Object error) {
  if (error is! ExportException) {
    return false;
  }
  final msg = error.message;
  return msg.contains('file is missing or not a regular file') ||
      msg.contains('file is empty') ||
      msg.contains('outside app storage') ||
      msg.contains('internal database file') ||
      msg.contains('empty or invalid path') ||
      msg.contains('Failed to decode image') ||
      msg.contains('Failed to compress image') ||
      msg.contains('unsupported or corrupt image data') ||
      msg.contains('invalid dimensions') ||
      msg.contains('failed to extract pixel data') ||
      msg.contains('failed to encode fallback PNG') ||
      msg.contains('RGBA buffer');
}

@visibleForTesting
String formatExportError(Object error) {
  const genericFallback = '未能完成导出。所选文件夹中可能已有部分文件，请先核对；确认文件夹可写且空间充足后，再返回重试。';
  if (error is ExportException) {
    final msg = error.message;
    final location = _extractExportErrorLocation(error);
    if (msg.contains('Android SAF export folder access revoked')) {
      return '导出文件夹授权已失效，请点击“更换文件夹”重新授权后再试。';
    }
    if (msg.contains('Android SAF export folder is not accessible')) {
      return '所选导出文件夹不存在或不可写入，请点击“更换文件夹”重新选择后再试。';
    }
    if (msg.contains('Failed to write export file to Android SAF folder')) {
      return '写入导出文件到目标文件夹失败，请检查剩余空间或更换文件夹后重试。';
    }
    if (msg.contains('Android SAF content URI')) {
      return '所选位置暂不支持直接写入，请选择本地具体子文件夹（如 Download/wnacg）后重试。';
    }
    if (msg.contains('existing file, not a directory') ||
        msg.contains('symlink does not point to a directory')) {
      return '所选位置不是有效文件夹，请重新选择导出文件夹。';
    }
    if (msg.contains('not accessible or writable') ||
        msg.contains('Unable to create temporary export file') ||
        msg.contains('Unable to acquire export session lock')) {
      return '所选文件夹不可写入或空间不足，请检查权限、可用空间或更换子文件夹后重试。';
    }
    if (msg.contains('was not found in downloads') ||
        msg.contains('is marked for deletion')) {
      return _appendExportErrorLocation(
        '所选漫画已删除或不在下载列表中，请返回下载列表刷新后重试。',
        location,
      );
    }
    if (msg.contains('download is incomplete') ||
        msg.contains('page list is incomplete') ||
        msg.contains('not completely downloaded') ||
        msg.contains('no downloadable pages')) {
      return _appendExportErrorLocation('所选漫画尚未下载完成，仅支持导出已完整下载的漫画。', location);
    }
    if (msg.contains('file is missing or not a regular file') ||
        msg.contains('file is empty') ||
        msg.contains('outside app storage') ||
        msg.contains('internal database file') ||
        msg.contains('empty or invalid path')) {
      return _appendExportErrorLocation('本地下载文件缺失或损坏，请重新下载该漫画后再导出。', location);
    }
    if (msg.contains('Failed to decode image') ||
        msg.contains('Failed to compress image') ||
        msg.contains('unsupported or corrupt image data') ||
        msg.contains('invalid dimensions') ||
        msg.contains('failed to extract pixel data') ||
        msg.contains('failed to encode fallback PNG') ||
        msg.contains('RGBA buffer')) {
      return _appendExportErrorLocation(
        '导出过程中发现图片格式异常或损坏，无法完成转换。所选文件夹中可能已有部分文件，请先核对。',
        location,
      );
    }
    if (msg.contains('Unable to allocate a unique output filename')) {
      return _appendExportErrorLocation(
        '目标文件夹中同名文件过多，请清理旧文件或更换文件夹后重试。',
        location,
      );
    }
    return _appendExportErrorLocation(genericFallback, location);
  }
  if (error is FileSystemException) {
    return '写入导出文件失败。所选文件夹中可能已有部分文件，请检查文件夹权限与剩余空间后再试。';
  }
  return genericFallback;
}
