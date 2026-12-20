import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:wnacg/backend/export.dart'
    show
        ExportCancelToken,
        ExportCancelledException,
        ExportException,
        ExportProgress;
import 'package:wnacg/backend/export_path_policy.dart';
import 'package:wnacg/basic/methods.dart';
import '../basic/commons.dart';
import '../configs/android_version.dart';

class ExportingScreen extends StatefulWidget {
  final List<int> selected;

  const ExportingScreen(this.selected, {super.key});

  @override
  State<StatefulWidget> createState() => _ExportingScreenState();
}

class _ExportingScreenState extends State<ExportingScreen> {
  static const int _statusIdle = 0;
  static const int _statusExporting = 1;
  static const int _statusFinished = 2;
  static const int _statusError = 3;
  static const int _statusCancelled = 4;

  int _exportStatus = _statusIdle;
  String _exportMessage = "";
  bool _choosingFolder = false;
  bool _cancelRequested = false;
  bool _popAfterCancel = false;
  int _cancelledCompletedCount = 0;
  bool _cancelledHasPendingTempCleanup = false;
  ExportCancelToken? _cancelToken;
  ExportProgress? _progress;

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
        appBar: AppBar(title: const Text("导出")),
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
        return Container();
    }
  }

  Widget _buildStart() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            margin: const EdgeInsets.only(left: 30, right: 30),
            child: const Text(
              "仅导出已完成下载的漫画，同名文件将自动编号避免覆盖",
              textAlign: TextAlign.center,
            ),
          ),
          if (Platform.isAndroid)
            Container(
              margin: const EdgeInsets.only(top: 10, left: 30, right: 30),
              child: const Text(
                "安卓11以上请选择或新建具体子文件夹（如 Download/wnacg），安卓13以上请使用拥有全局“文件管理”权限的“文件管理器”查看导出的文件",
                textAlign: TextAlign.center,
              ),
            ),
          if (Platform.isIOS)
            Container(
              margin: const EdgeInsets.only(top: 10, left: 30, right: 30),
              child: const Text(
                "iOS设备请在“文件”应用中查看导出的文件",
                textAlign: TextAlign.center,
              ),
            ),
          const SizedBox(height: 30),
          Text("您一共选择了 ${widget.selected.length} 部漫画"),
          const SizedBox(height: 20),
          exportToZipButton(),
          exportToCbzButton(),
          exportToPdfButton(),
        ],
      ),
    );
  }

  Widget _buildExporting() {
    final progress = _progress;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              _cancelRequested ? "正在取消导出，正在清理临时文件..." : "导出中...",
              textAlign: TextAlign.center,
            ),
            if (progress != null) ...[
              const SizedBox(height: 10),
              Text(
                "第 ${progress.completedComics + 1} / ${progress.totalComics} 部 · "
                "第 ${progress.currentPage} / ${progress.totalPages} 页",
                textAlign: TextAlign.center,
              ),
            ],
            const SizedBox(height: 20),
            const CupertinoActivityIndicator(),
            const SizedBox(height: 24),
            OutlinedButton(
              onPressed: _cancelRequested
                  ? null
                  : () => _requestCancel(popAfterCancel: false),
              child: Text(_cancelRequested ? "正在取消..." : "取消导出"),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFinish() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Text("导出完成"),
          const SizedBox(height: 20),
          ElevatedButton(
            onPressed: () {
              Navigator.pop(context);
            },
            child: const Text("返回"),
          ),
        ],
      ),
    );
  }

  Widget _buildCancelled() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Text("导出已取消"),
            const SizedBox(height: 10),
            Text(
              _cancelledHasPendingTempCleanup
                  ? (_cancelledCompletedCount > 0
                        ? "部分未完成的临时文件当前被占用，将在下次导出时自动清理，已保留 $_cancelledCompletedCount 部已完成导出的漫画"
                        : "部分未完成的临时文件当前被占用，将在下次导出时自动清理")
                  : (_cancelledCompletedCount > 0
                        ? "已清理未完成的临时文件，已保留 $_cancelledCompletedCount 部已完成导出的漫画"
                        : "已清理未完成的临时文件"),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 20),
            ElevatedButton(
              onPressed: () {
                Navigator.pop(context);
              },
              child: const Text("返回"),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildError() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Text("导出失败"),
            const SizedBox(height: 8),
            Text(_exportMessage, textAlign: TextAlign.center),
            const SizedBox(height: 20),
            ElevatedButton(
              onPressed: () {
                Navigator.pop(context);
              },
              child: const Text("返回"),
            ),
          ],
        ),
      ),
    );
  }

  Widget exportToZipButton() {
    return ElevatedButton(
      onPressed: _choosingFolder || widget.selected.isEmpty
          ? null
          : () => _export(1),
      child: const Text("导出到*.jpegs.zip"),
    );
  }

  Widget exportToCbzButton() {
    return ElevatedButton(
      onPressed: _choosingFolder || widget.selected.isEmpty
          ? null
          : () => _export(2),
      child: const Text("导出到*.cbz"),
    );
  }

  Widget exportToPdfButton() {
    return ElevatedButton(
      onPressed: _choosingFolder || widget.selected.isEmpty
          ? null
          : () => _export(3),
      child: const Text("导出到*.pdf"),
    );
  }

  Future<void> _export(int type) async {
    if (_choosingFolder || _exportStatus == _statusExporting) {
      return;
    }
    setState(() {
      _choosingFolder = true;
    });

    String? folder;
    try {
      folder = await chooseFolder();
    } catch (_) {
      if (mounted) {
        defaultToast(context, "无法选择文件夹，请重试");
      }
      return;
    } finally {
      if (mounted) {
        setState(() {
          _choosingFolder = false;
        });
      }
    }

    if (!mounted || folder == null) {
      return;
    }

    final token = ExportCancelToken();
    setState(() {
      _exportStatus = _statusExporting;
      _exportMessage = "";
      _cancelRequested = false;
      _popAfterCancel = false;
      _cancelledCompletedCount = 0;
      _cancelledHasPendingTempCleanup = false;
      _progress = null;
      _cancelToken = token;
    });

    try {
      await methods.exportToDir(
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
      setState(() {
        _cancelToken = null;
        _cancelRequested = false;
        _popAfterCancel = false;
        _exportStatus = _statusError;
        _exportMessage = formatExportError(e);
      });
    }
  }

  Future<String?> chooseFolder() async {
    if (Platform.isIOS) {
      if (await confirmDialog(
        context,
        "您确认导出吗",
        "将会导出到您iOS设备的\"文件\"应用中, 若存在同名文件将自动编号避免覆盖",
      )) {
        return methods.iosGetDocumentDir();
      }
      return null;
    }
    if (Platform.isAndroid) {
      // Never fall back to the broad storage permission just because the
      // version probe failed; ask the user to retry instead.
      final outcome = await requestAndroidExportStoragePermission(
        cachedSdkInt: androidVersion,
        readSdkInt: methods.androidGetVersion,
        requestLegacyStorage: () async =>
            (await Permission.storage.request()).isGranted,
        requestManageExternalStorage: () async =>
            (await Permission.manageExternalStorage.request()).isGranted,
      );
      if (outcome != AndroidExportPermissionOutcome.granted) {
        if (mounted) {
          defaultToast(
            context,
            outcome == AndroidExportPermissionOutcome.unknownVersion
                ? "无法确认系统版本，请重试"
                : "申请权限被拒绝",
          );
        }
        return null;
      }
    }
    final folder = await FilePicker.platform.getDirectoryPath(
      dialogTitle: "选择一个文件夹, 将文件保存到这里",
    );
    if (folder == null) {
      return null;
    }
    final problem = await describeUnsafeExportFolder(
      folder,
      isAndroid: Platform.isAndroid,
    );
    if (problem != null) {
      if (mounted) {
        defaultToast(context, problem);
      }
      return null;
    }
    return folder;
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
        return "所选文件夹不存在，请重新选择";
      case ExportFolderValidationResult.invalidOrUnsafe:
        return "所选位置无法直接写入，请选择手机存储里的具体文件夹（如 Download）后重试";
    }
  }
  if (!isSafeNonAndroidExportPath(folder)) {
    return "所选位置无效，请重新选择导出文件夹";
  }
  return null;
}

@visibleForTesting
String formatExportError(Object error) {
  const genericFallback = '未能完成导出。所选文件夹中可能已有部分文件，请先核对；确认文件夹可写且空间充足后，再返回重试。';
  if (error is ExportException) {
    final msg = error.message;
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
      return '所选漫画已删除或不在下载列表中，请返回下载列表刷新后重试。';
    }
    if (msg.contains('download is incomplete') ||
        msg.contains('page list is incomplete') ||
        msg.contains('not completely downloaded') ||
        msg.contains('no downloadable pages')) {
      return '所选漫画尚未下载完成，仅支持导出已完整下载的漫画。';
    }
    if (msg.contains('file is missing or not a regular file') ||
        msg.contains('file is empty') ||
        msg.contains('outside app storage') ||
        msg.contains('internal database file') ||
        msg.contains('empty or invalid path')) {
      return '本地下载文件缺失或损坏，请重新下载该漫画后再导出。';
    }
    if (msg.contains('Failed to decode image') ||
        msg.contains('Failed to compress image') ||
        msg.contains('unsupported or corrupt image data') ||
        msg.contains('invalid dimensions') ||
        msg.contains('failed to extract pixel data') ||
        msg.contains('failed to encode fallback PNG') ||
        msg.contains('RGBA buffer')) {
      return '导出过程中发现图片格式异常或损坏，无法完成转换。所选文件夹中可能已有部分文件，请先核对。';
    }
    if (msg.contains('Unable to allocate a unique output filename')) {
      return '目标文件夹中同名文件过多，请清理旧文件或更换文件夹后重试。';
    }
    return genericFallback;
  }
  if (error is FileSystemException) {
    return '写入导出文件失败。所选文件夹中可能已有部分文件，请检查文件夹权限与剩余空间后再试。';
  }
  return genericFallback;
}
