import 'dart:async';
import 'dart:io' show FileSystemException;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:wnacg/backend/downloads.dart' as downloads_backend;
import 'package:wnacg/basic/entities.dart';

import '../backend/offline.dart';
import '../basic/commons.dart';
import '../basic/methods.dart';
import '../configs/content_convert.dart';
import '../configs/host.dart' as host_config;
import '../configs/image_cache_clean.dart' show formatImageCacheSize;
import 'browser_screen.dart';
import 'comic_info_screen.dart';
import 'comic_reader_screen.dart';
import 'components/comic_description_card.dart';
import 'components/comic_detail_selectable_title.dart';
import 'components/comic_detail_tag_chip.dart';
import 'components/content_error.dart';
import 'components/content_loading.dart';
import 'components/download_delete_dialog.dart';
import 'components/download_live_sync_mixin.dart';
import 'components/images.dart';
import 'components/quick_resume.dart';
import 'components/search_exclusion_template_sheet.dart';
import 'exporting_screen.dart';

const Key downloadInfoStatusBannerKey = Key('DOWNLOAD_INFO_STATUS_BANNER');
const Key downloadInfoRetryButtonKey = Key('DOWNLOAD_INFO_RETRY_BUTTON');
const Key downloadInfoPauseButtonKey = Key('DOWNLOAD_INFO_PAUSE_BUTTON');
const Key downloadInfoSwitchMirrorButtonKey = Key(
  'DOWNLOAD_INFO_SWITCH_MIRROR_BUTTON',
);
const Key downloadInfoOnlineDetailButtonKey = Key(
  'DOWNLOAD_INFO_ONLINE_DETAIL_BUTTON',
);
const Key downloadInfoMoreMenuButtonKey = Key('DOWNLOAD_INFO_MORE_MENU_BUTTON');
const Key downloadInfoPauseMenuItemKey = Key('DOWNLOAD_INFO_PAUSE_MENU_ITEM');
const Key downloadInfoResumeMenuItemKey = Key('DOWNLOAD_INFO_RESUME_MENU_ITEM');
const Key downloadInfoExportMenuItemKey = Key('DOWNLOAD_INFO_EXPORT_MENU_ITEM');
const Key downloadInfoCheckIntegrityMenuItemKey = Key(
  'DOWNLOAD_INFO_CHECK_INTEGRITY_MENU_ITEM',
);
const Key downloadInfoDeleteMenuItemKey = Key('DOWNLOAD_INFO_DELETE_MENU_ITEM');
const Key downloadInfoIntegrityBannerKey = Key(
  'DOWNLOAD_INFO_INTEGRITY_BANNER',
);
const Key downloadInfoRepairIntegrityButtonKey = Key(
  'DOWNLOAD_INFO_REPAIR_INTEGRITY_BUTTON',
);
const Key downloadInfoIntegritySwitchMirrorButtonKey = Key(
  'DOWNLOAD_INFO_INTEGRITY_SWITCH_MIRROR_BUTTON',
);
const Key downloadInfoOfflineErrorCheckButtonKey = Key(
  'DOWNLOAD_INFO_OFFLINE_ERROR_CHECK_BUTTON',
);
const Key downloadInfoMetadataChipsKey = Key('DOWNLOAD_INFO_METADATA_CHIPS');
const Key downloadInfoSizeChipKey = Key('DOWNLOAD_INFO_SIZE_CHIP');
const Key downloadInfoLabelsKey = Key('DOWNLOAD_INFO_LABELS');
const Key downloadInfoDescriptionKey = Key('DOWNLOAD_INFO_DESCRIPTION');

enum _DownloadInfoMenuAction {
  pauseDownload,
  resumeDownload,
  checkIntegrity,
  exportComic,
  deleteDownload,
}

class DownloadInfoScreen extends StatefulWidget {
  final ComicDownloadDto e;
  final bool autoCheckIntegrity;
  final Future<ComicDownloadInfoDto> Function(int comicId)?
  _loadDownloadInfoForTest;
  final Future<void> Function(ComicDownloadInfoDto info)?
  _retryFailedDownloadForTest;
  final Future<void> Function(int comicId)? _pauseDownloadForTest;
  final Future<void> Function(int comicId)? _resumeDownloadForTest;
  final Future<downloads_backend.DownloadIntegrityReport> Function(int comicId)?
  _checkIntegrityForTest;
  final Future<downloads_backend.DownloadIntegrityReport> Function(
    int comicId, {
    String? host,
  })?
  _repairIntegrityForTest;
  final Future<ComicPagesResult> Function(int comicId)?
  _loadOfflinePagesForTest;
  final Future<bool> Function(BuildContext context)? _chooseHostForTest;
  final Future<int> Function(int comicId)? _loadDownloadSizeForTest;
  final Future<void> Function(int comicId)? _deleteDownloadForTest;
  final ValueListenable<bool>? _downloadBusyForTest;
  final Duration? _progressThrottleForTest;

  const DownloadInfoScreen(
    this.e, {
    super.key,
    this.autoCheckIntegrity = false,
    @visibleForTesting
    Future<ComicDownloadInfoDto> Function(int comicId)? loadDownloadInfoForTest,
    @visibleForTesting
    Future<void> Function(ComicDownloadInfoDto info)?
    retryFailedDownloadForTest,
    @visibleForTesting Future<void> Function(int comicId)? pauseDownloadForTest,
    @visibleForTesting
    Future<void> Function(int comicId)? resumeDownloadForTest,
    @visibleForTesting
    Future<downloads_backend.DownloadIntegrityReport> Function(int comicId)?
    checkIntegrityForTest,
    @visibleForTesting
    Future<downloads_backend.DownloadIntegrityReport> Function(
      int comicId, {
      String? host,
    })?
    repairIntegrityForTest,
    @visibleForTesting
    Future<ComicPagesResult> Function(int comicId)? loadOfflinePagesForTest,
    @visibleForTesting
    Future<bool> Function(BuildContext context)? chooseHostForTest,
    @visibleForTesting
    Future<int> Function(int comicId)? loadDownloadSizeForTest,
    @visibleForTesting
    Future<void> Function(int comicId)? deleteDownloadForTest,
    @visibleForTesting ValueListenable<bool>? downloadBusyForTest,
    @visibleForTesting Duration? progressThrottleForTest,
  }) : _loadDownloadInfoForTest = loadDownloadInfoForTest,
       _retryFailedDownloadForTest = retryFailedDownloadForTest,
       _pauseDownloadForTest = pauseDownloadForTest,
       _resumeDownloadForTest = resumeDownloadForTest,
       _checkIntegrityForTest = checkIntegrityForTest,
       _repairIntegrityForTest = repairIntegrityForTest,
       _loadOfflinePagesForTest = loadOfflinePagesForTest,
       _chooseHostForTest = chooseHostForTest,
       _loadDownloadSizeForTest = loadDownloadSizeForTest,
       _deleteDownloadForTest = deleteDownloadForTest,
       _downloadBusyForTest = downloadBusyForTest,
       _progressThrottleForTest = progressThrottleForTest;

  @override
  State<StatefulWidget> createState() => _DownloadInfoScreenState();
}

class _DownloadInfoScreenState extends State<DownloadInfoScreen>
    with
        RouteAware,
        WidgetsBindingObserver,
        DownloadLiveSyncMixin<DownloadInfoScreen> {
  final ValueNotifier<int> _positionNotifier = ValueNotifier<int>(0);

  int _loadSeq = 0;
  bool _loading = true;
  bool _hasLoaded = false;
  ComicDownloadInfoDto? _info;
  Object? _loadError;
  StackTrace? _loadStackTrace;

  int _positionLoadSeq = 0;
  int _sizeLoadSeq = 0;
  int? _sizeBytes;
  bool _openingReader = false;
  int _openReaderSeq = 0;
  bool _retrying = false;
  bool _deleting = false;
  int _integrityCheckSeq = 0;
  bool _checkingIntegrity = false;
  bool _repairingIntegrity = false;
  bool _autoCheckTriggered = false;
  bool _offlineReadFailed = false;
  downloads_backend.DownloadIntegrityReport? _integrityReport;

  @override
  ValueListenable<bool> get liveSyncBusyListenable =>
      widget._downloadBusyForTest ?? downloads_backend.downloadBusy;

  @override
  Duration get liveSyncProgressThrottle =>
      widget._progressThrottleForTest ?? super.liveSyncProgressThrottle;

  @override
  bool get liveSyncHasLoaded => _hasLoaded;

  @override
  bool get shouldPollLiveSync => _shouldPollForItem(_info);

  bool _canReadOffline(ComicDownloadInfoDto? info) {
    return info != null &&
        !info.deleting &&
        info.status == downloads_backend.downloadStatusSuccess &&
        info.pageCount > 0 &&
        info.pageDown >= info.pageCount;
  }

  bool _shouldPollForItem(ComicDownloadInfoDto? info) {
    if (info == null) return true;
    if (_canReadOffline(info) || info.deleting) return false;
    if (info.status == downloads_backend.downloadStatusPaused) return false;
    return true;
  }

  bool _downloadInfoEquals(ComicDownloadInfoDto? a, ComicDownloadInfoDto b) {
    if (a == null) return false;
    if (identical(a, b)) return true;
    return a.host == b.host &&
        a.id == b.id &&
        a.cover == b.cover &&
        a.title == b.title &&
        a.status == b.status &&
        a.coverDownload == b.coverDownload &&
        a.pageCount == b.pageCount &&
        a.pageDown == b.pageDown &&
        a.deleting == b.deleting &&
        a.description == b.description &&
        a.lastErrorCode == b.lastErrorCode &&
        a.lastErrorMessage == b.lastErrorMessage &&
        a.lastErrorHost == b.lastErrorHost &&
        listEquals(a.labels, b.labels) &&
        listEquals(a.tags, b.tags);
  }

  void _onHostChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  @override
  void initState() {
    super.initState();
    host_config.hostEvent.addListener(_onHostChanged);
    unawaited(_loadInitial());
    unawaited(_reloadViewPosition());
  }

  @override
  void didUpdateWidget(covariant DownloadInfoScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.e.id != widget.e.id) {
      resetLiveSync();
      _openReaderSeq++;
      _sizeLoadSeq++;
      _sizeBytes = null;
      _openingReader = false;
      _retrying = false;
      _deleting = false;
      _integrityCheckSeq++;
      _checkingIntegrity = false;
      _repairingIntegrity = false;
      _autoCheckTriggered = false;
      _offlineReadFailed = false;
      _integrityReport = null;
      _info = null;
      _hasLoaded = false;
      _positionNotifier.value = 0;
      unawaited(_loadInitial());
      unawaited(_reloadViewPosition());
    }
  }

  @override
  void onLiveSyncRouteReturned() {
    unawaited(_reloadViewPosition());
  }

  Future<ComicDownloadInfoDto> _loadDownloadInfo(int comicId) {
    final loader = widget._loadDownloadInfoForTest ?? methods.downloadInfo;
    return loader(comicId);
  }

  Future<void> _loadInitial() async {
    final seq = ++_loadSeq;
    final comicId = widget.e.id;
    clearPendingLiveSync();
    if (mounted) {
      setState(() {
        _loading = true;
        _loadError = null;
        _loadStackTrace = null;
      });
    }
    try {
      final info = await _loadDownloadInfo(comicId);
      if (!mounted || seq != _loadSeq || comicId != widget.e.id) return;
      setState(() {
        _info = info;
        _hasLoaded = true;
        _loading = false;
        _loadError = null;
        _loadStackTrace = null;
      });
      if (_canReadOffline(info)) {
        unawaited(_loadDownloadSize(info.id));
        if (widget.autoCheckIntegrity && !_autoCheckTriggered) {
          _autoCheckTriggered = true;
          unawaited(_runIntegrityCheck(info));
        }
      }
      completeLiveSyncLoad();
    } catch (e, s) {
      if (!mounted || seq != _loadSeq || comicId != widget.e.id) return;
      setState(() {
        _loading = false;
        _loadError = e;
        _loadStackTrace = s;
      });
    }
  }

  @override
  Future<void> performLiveSync({required bool fullSync}) async {
    final seq = _loadSeq;
    final comicId = widget.e.id;
    final nextInfo = await _loadDownloadInfo(comicId);
    if (!mounted || seq != _loadSeq || comicId != widget.e.id) return;
    if (!_downloadInfoEquals(_info, nextInfo)) {
      final wasCompleted = _canReadOffline(_info);
      final isCompleted = _canReadOffline(nextInfo);
      setState(() {
        _info = nextInfo;
        if (!isCompleted) {
          _sizeBytes = null;
          _integrityReport = null;
          _offlineReadFailed = false;
        }
      });
      if (isCompleted && (!wasCompleted || _sizeBytes == null)) {
        unawaited(_loadDownloadSize(nextInfo.id));
      }
    }
  }

  Future<void> _loadDownloadSize(int comicId) async {
    final seq = ++_sizeLoadSeq;
    final testSizeLoader = widget._loadDownloadSizeForTest;
    if (testSizeLoader == null && widget._loadDownloadInfoForTest != null) {
      return;
    }
    try {
      final bytes = testSizeLoader != null
          ? await testSizeLoader(comicId)
          : await downloads_backend.downloadSizeBytesForComic(id: comicId);
      if (!mounted || seq != _sizeLoadSeq || comicId != widget.e.id) {
        return;
      }
      final normalized = bytes >= 0 ? bytes : null;
      if (_sizeBytes != normalized) {
        setState(() {
          _sizeBytes = normalized;
        });
      }
    } catch (_) {
      // Best-effort metadata lookup; keep screen usable if size scan fails.
    }
  }

  Future<void> _reloadViewPosition() async {
    final requestSeq = ++_positionLoadSeq;
    final comicId = widget.e.id;
    try {
      final nextPosition = await methods.loadViewLog(comicId);
      if (!mounted ||
          requestSeq != _positionLoadSeq ||
          comicId != widget.e.id) {
        return;
      }
      if (_positionNotifier.value != nextPosition) {
        _positionNotifier.value = nextPosition;
      }
    } catch (_) {
      // Best-effort read-progress refresh; ignore errors when unmounted or
      // storage is unavailable.
    }
  }

  @override
  void dispose() {
    host_config.hostEvent.removeListener(_onHostChanged);
    _loadSeq++;
    _positionLoadSeq++;
    _sizeLoadSeq++;
    _openReaderSeq++;
    _integrityCheckSeq++;
    _openingReader = false;
    _positionNotifier.dispose();
    super.dispose();
  }

  Future<void> _switchMirror() async {
    final picker = widget._chooseHostForTest ?? host_config.chooseHost;
    final changed = await picker(context);
    if (!mounted) return;
    if (changed) {
      setState(() {});
    }
  }

  Future<void> _retryFailedDownload(ComicDownloadInfoDto info) async {
    if (_retrying ||
        info.deleting ||
        info.status != downloads_backend.downloadStatusFailed) {
      return;
    }
    setState(() {
      _retrying = true;
    });
    try {
      final retryFn = widget._retryFailedDownloadForTest;
      if (retryFn != null) {
        await retryFn(info);
      } else {
        final targetHost = host_config.activeHostOrNull() ?? info.host;
        await downloads_backend.pushToDownloads(
          host: targetHost,
          comics: <ComicSimple>[
            ComicSimple(
              id: info.id,
              cover: info.cover,
              title: info.title,
              favouriteId: 0,
            ),
          ],
        );
      }
      if (!mounted) return;
      final displayTitle = info.title.isNotEmpty ? info.title : widget.e.title;
      defaultToast(context, '已重试《${ccConvert(displayTitle)}》（保留已下页面）');
      await runLiveSync(fullSync: true);
    } catch (_) {
      if (!mounted) return;
      defaultToast(context, '重试失败，请稍后再试');
    } finally {
      if (mounted) {
        setState(() {
          _retrying = false;
        });
      }
    }
  }

  Future<void> _pauseActiveDownload(ComicDownloadInfoDto info) async {
    if (_retrying ||
        info.deleting ||
        info.status != downloads_backend.downloadStatusPending) {
      return;
    }
    setState(() {
      _retrying = true;
    });
    try {
      final pauseFn =
          widget._pauseDownloadForTest ??
          (int id) => methods.pauseDownloadById(id);
      await pauseFn(info.id);
      if (!mounted) return;
      final displayTitle = info.title.isNotEmpty ? info.title : widget.e.title;
      defaultToast(context, '已暂停下载《${ccConvert(displayTitle)}》');
      await runLiveSync(fullSync: true);
    } catch (_) {
      if (!mounted) return;
      defaultToast(context, '暂停下载失败，请稍后再试');
    } finally {
      if (mounted) {
        setState(() {
          _retrying = false;
        });
      }
    }
  }

  Future<void> _resumePausedDownload(ComicDownloadInfoDto info) async {
    if (_retrying ||
        info.deleting ||
        info.status != downloads_backend.downloadStatusPaused) {
      return;
    }
    setState(() {
      _retrying = true;
    });
    try {
      final resumeFn =
          widget._resumeDownloadForTest ??
          (int id) => methods.resumeDownloadById(id);
      await resumeFn(info.id);
      if (!mounted) return;
      final displayTitle = info.title.isNotEmpty ? info.title : widget.e.title;
      defaultToast(context, '已继续下载《${ccConvert(displayTitle)}》');
      await runLiveSync(fullSync: true);
    } catch (_) {
      if (!mounted) return;
      defaultToast(context, '继续下载失败，请稍后再试');
    } finally {
      if (mounted) {
        setState(() {
          _retrying = false;
        });
      }
    }
  }

  void _openOnlineDetail(ComicDownloadInfoDto info) {
    if (info.deleting || _deleting) {
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) {
          return ComicInfoScreen(
            ComicSimple(
              id: info.id,
              cover: info.cover,
              title: info.title.isNotEmpty ? info.title : widget.e.title,
              favouriteId: 0,
            ),
          );
        },
      ),
    );
  }

  void _openExport(ComicDownloadInfoDto info) {
    if (!_canReadOffline(info) || _deleting) {
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) {
          return ExportingScreen(<int>[info.id]);
        },
      ),
    );
  }

  Future<void> _runIntegrityCheck(ComicDownloadInfoDto info) async {
    if (_checkingIntegrity ||
        _repairingIntegrity ||
        _deleting ||
        !_canReadOffline(info)) {
      return;
    }
    final seq = ++_integrityCheckSeq;
    final comicId = info.id;
    setState(() {
      _checkingIntegrity = true;
      _offlineReadFailed = false;
    });
    try {
      final checkFn =
          widget._checkIntegrityForTest ?? methods.checkDownloadIntegrity;
      final report = await checkFn(comicId);
      if (!mounted || seq != _integrityCheckSeq || comicId != widget.e.id) {
        return;
      }
      setState(() {
        _checkingIntegrity = false;
        _integrityReport = report;
      });
      if (report.isHealthy) {
        defaultToast(context, '本地页面校验通过：全部 ${report.totalPages} 页完好');
      }
    } catch (_) {
      if (!mounted || seq != _integrityCheckSeq || comicId != widget.e.id) {
        return;
      }
      setState(() {
        _checkingIntegrity = false;
      });
      defaultToast(context, '校验本地文件失败，请稍后再试');
    }
  }

  Future<void> _repairIntegrity(ComicDownloadInfoDto info) async {
    if (_repairingIntegrity ||
        _checkingIntegrity ||
        _deleting ||
        !_canReadOffline(info)) {
      return;
    }
    final comicId = info.id;
    setState(() {
      _repairingIntegrity = true;
    });
    try {
      final targetHost = host_config.activeHostOrNull() ?? info.host;
      final repairForTest = widget._repairIntegrityForTest;
      final report = repairForTest != null
          ? await repairForTest(comicId, host: targetHost)
          : await methods.repairDownloadIntegrity(
              comicId,
              host: targetHost,
              report: _integrityReport,
            );
      if (!mounted || comicId != widget.e.id) {
        return;
      }
      if (report.isHealthy) {
        setState(() {
          _repairingIntegrity = false;
          _integrityReport = report;
        });
        defaultToast(context, '本地页面校验通过：全部 ${report.totalPages} 页完好');
        return;
      }
      setState(() {
        _repairingIntegrity = false;
        _integrityReport = null;
        _offlineReadFailed = false;
      });
      final repairCount = report.damagedPageCount;
      final toastText = repairCount > 0
          ? '已开始仅修复 $repairCount 个受损页面（保留完好文件）'
          : '已开始修复受损封面（保留完好页面）';
      defaultToast(context, toastText);
      await runLiveSync(fullSync: true);
    } catch (_) {
      if (!mounted || comicId != widget.e.id) {
        return;
      }
      setState(() {
        _repairingIntegrity = false;
      });
      defaultToast(context, '启动缺页修复失败，请稍后再试');
    }
  }

  Future<void> _confirmAndDelete(ComicDownloadInfoDto info) async {
    if (info.deleting || _deleting) {
      return;
    }
    final displayTitle = info.title.isNotEmpty ? info.title : widget.e.title;
    final confirmed = await confirmDeleteDownloadDialog(
      context,
      message: '确定要删除《${ccConvert(displayTitle)}》的本地下载文件吗？删除后需重新下载才能离线阅读。',
    );

    if (!confirmed || !mounted) {
      return;
    }

    setState(() {
      _deleting = true;
    });
    var deleted = false;
    try {
      final deleteFn =
          widget._deleteDownloadForTest ??
          (int id) => methods.deleteDownloadById(id);
      await deleteFn(info.id);
      deleted = true;
      if (!mounted) return;
      defaultToast(context, '已删除《${ccConvert(displayTitle)}》');
      await Navigator.of(context).maybePop();
    } catch (_) {
      if (!mounted) return;
      defaultToast(context, '删除下载失败，请稍后再试');
    } finally {
      if (mounted && !deleted) {
        setState(() {
          _deleting = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final info = _info;
    final appBarTitle = (info != null && info.title.isNotEmpty)
        ? info.title
        : widget.e.title;
    final colorScheme = Theme.of(context).colorScheme;
    final actionsEnabled = info != null && !info.deleting && !_deleting;
    final canExport = info != null && _canReadOffline(info) && !_deleting;
    final isPending =
        info != null &&
        !info.deleting &&
        info.status == downloads_backend.downloadStatusPending;
    final isPaused =
        info != null &&
        !info.deleting &&
        info.status == downloads_backend.downloadStatusPaused;
    return Scaffold(
      appBar: AppBar(
        title: CcText(appBarTitle),
        actions: info == null
            ? null
            : <Widget>[
                IconButton(
                  key: downloadInfoOnlineDetailButtonKey,
                  tooltip: '查看在线详情',
                  icon: const Icon(Icons.public),
                  onPressed: actionsEnabled
                      ? () => _openOnlineDetail(info)
                      : null,
                ),
                PopupMenuButton<_DownloadInfoMenuAction>(
                  key: downloadInfoMoreMenuButtonKey,
                  tooltip: '更多操作',
                  enabled: actionsEnabled,
                  onSelected: (action) {
                    switch (action) {
                      case _DownloadInfoMenuAction.pauseDownload:
                        unawaited(_pauseActiveDownload(info));
                        break;
                      case _DownloadInfoMenuAction.resumeDownload:
                        unawaited(_resumePausedDownload(info));
                        break;
                      case _DownloadInfoMenuAction.checkIntegrity:
                        unawaited(_runIntegrityCheck(info));
                        break;
                      case _DownloadInfoMenuAction.exportComic:
                        _openExport(info);
                        break;
                      case _DownloadInfoMenuAction.deleteDownload:
                        unawaited(_confirmAndDelete(info));
                        break;
                    }
                  },
                  itemBuilder: (context) {
                    return <PopupMenuEntry<_DownloadInfoMenuAction>>[
                      if (isPending)
                        PopupMenuItem<_DownloadInfoMenuAction>(
                          key: downloadInfoPauseMenuItemKey,
                          value: _DownloadInfoMenuAction.pauseDownload,
                          enabled: actionsEnabled && !_retrying,
                          child: Row(
                            children: [
                              Icon(
                                Icons.pause_circle_outline,
                                size: 20,
                                color: colorScheme.onSurfaceVariant,
                              ),
                              const SizedBox(width: 12),
                              const Text('暂停下载'),
                            ],
                          ),
                        ),
                      if (isPaused)
                        PopupMenuItem<_DownloadInfoMenuAction>(
                          key: downloadInfoResumeMenuItemKey,
                          value: _DownloadInfoMenuAction.resumeDownload,
                          enabled: actionsEnabled && !_retrying,
                          child: Row(
                            children: [
                              Icon(
                                Icons.play_circle_outline,
                                size: 20,
                                color: colorScheme.onSurfaceVariant,
                              ),
                              const SizedBox(width: 12),
                              const Text('继续下载'),
                            ],
                          ),
                        ),
                      if (canExport)
                        PopupMenuItem<_DownloadInfoMenuAction>(
                          key: downloadInfoCheckIntegrityMenuItemKey,
                          value: _DownloadInfoMenuAction.checkIntegrity,
                          enabled:
                              actionsEnabled &&
                              !_checkingIntegrity &&
                              !_repairingIntegrity,
                          child: Row(
                            children: [
                              Icon(
                                Icons.verified_outlined,
                                size: 20,
                                color: colorScheme.onSurfaceVariant,
                              ),
                              const SizedBox(width: 12),
                              const Text('校验本地文件'),
                            ],
                          ),
                        ),
                      PopupMenuItem<_DownloadInfoMenuAction>(
                        key: downloadInfoExportMenuItemKey,
                        value: _DownloadInfoMenuAction.exportComic,
                        enabled: canExport,
                        child: Row(
                          children: [
                            Icon(
                              Icons.sim_card_download_outlined,
                              size: 20,
                              color: canExport
                                  ? colorScheme.onSurfaceVariant
                                  : colorScheme.onSurface.withValues(
                                      alpha: 0.38,
                                    ),
                            ),
                            const SizedBox(width: 12),
                            const Text('导出漫画'),
                          ],
                        ),
                      ),
                      PopupMenuItem<_DownloadInfoMenuAction>(
                        key: downloadInfoDeleteMenuItemKey,
                        value: _DownloadInfoMenuAction.deleteDownload,
                        enabled: actionsEnabled,
                        child: Row(
                          children: [
                            Icon(
                              Icons.delete_outline,
                              size: 20,
                              color: colorScheme.error,
                            ),
                            const SizedBox(width: 12),
                            Text(
                              '删除下载',
                              style: TextStyle(color: colorScheme.error),
                            ),
                          ],
                        ),
                      ),
                    ];
                  },
                ),
              ],
      ),
      body: Stack(
        children: [
          _buildBody(context),
          if (info != null) _buildReadingActions(context, info),
        ],
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_loading && _info == null) {
      return const ContentLoading(label: '加载中');
    }
    if (_loadError != null && _info == null) {
      return ContentError(
        error: _loadError,
        stackTrace: _loadStackTrace,
        onRefresh: _loadInitial,
        allowSwitchMirror: false,
      );
    }
    final item = _info!;
    final mq = MediaQuery.of(context);
    var imageWidth = (mq.size.width < mq.size.height)
        ? mq.size.width
        : mq.size.height;
    imageWidth = imageWidth / 2;

    final displayTitle = item.title.isNotEmpty ? item.title : widget.e.title;
    final visibleLabels = item.labels
        .map((label) => label.trim())
        .where((label) => label.isNotEmpty)
        .toList(growable: false);
    final description = item.description.trim();
    final showStatusSection = !_canReadOffline(item);

    return ListView(
      children: [
        const SizedBox(height: 20),
        Align(
          alignment: Alignment.center,
          child: SizedBox(
            width: imageWidth,
            child: ClipRRect(
              borderRadius: const BorderRadius.all(Radius.circular(4.0)),
              child: HorizontalStretchComicImage(
                key: ValueKey(
                  'download_info_cover_${item.id}_${item.coverDownload}',
                ),
                url: methods.offlineDownloadCoverUri(item.id),
                originSize: Size(coverWidth.toDouble(), coverHeight.toDouble()),
              ),
            ),
          ),
        ),
        const SizedBox(height: 20),
        Container(
          margin: const EdgeInsets.symmetric(horizontal: 20),
          child: CcBuilder(
            (_) => ComicDetailSelectableTitle(ccConvert(displayTitle)),
          ),
        ),
        if (visibleLabels.isNotEmpty) ...[
          const SizedBox(height: 8),
          Container(
            key: downloadInfoLabelsKey,
            margin: const EdgeInsets.symmetric(horizontal: 20),
            child: _buildLabels(context, visibleLabels),
          ),
        ],
        if (!showStatusSection) ...[
          const SizedBox(height: 10),
          Container(
            margin: const EdgeInsets.symmetric(horizontal: 20),
            child: _buildMetadataChips(context, item),
          ),
          if (_checkingIntegrity ||
              _integrityReport != null ||
              _offlineReadFailed) ...[
            const SizedBox(height: 12),
            Container(
              margin: const EdgeInsets.symmetric(horizontal: 20),
              child: _buildIntegritySection(context, item),
            ),
          ],
        ],
        if (showStatusSection) ...[
          const SizedBox(height: 12),
          Container(
            margin: const EdgeInsets.symmetric(horizontal: 20),
            child: _buildStatusSection(context, item),
          ),
        ],
        if (item.tags.isNotEmpty) ...[
          const SizedBox(height: 10),
          Container(
            margin: const EdgeInsets.symmetric(horizontal: 20),
            child: Wrap(
              children: item.tags.map(_buildTag).toList(growable: false),
            ),
          ),
        ],
        if (description.isNotEmpty) ...[
          const SizedBox(height: 12),
          _buildDescription(context, description),
        ],
        const SizedBox(height: 132),
      ],
    );
  }

  Widget _buildLabels(BuildContext context, List<String> labels) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Wrap(
      spacing: 8,
      runSpacing: 6,
      children: labels
          .map(
            (label) => Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(6),
              ),
              child: CcText(
                label,
                style: TextStyle(
                  fontSize: 12,
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          )
          .toList(growable: false),
    );
  }

  Widget _buildMetadataChips(BuildContext context, ComicDownloadInfoDto item) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final downloadedBg = isDark
        ? Colors.green.shade900.withValues(alpha: 0.45)
        : Colors.green.shade50;
    final downloadedFg = isDark ? Colors.green.shade300 : Colors.green.shade800;
    final neutralBg = colorScheme.surfaceContainerHighest;
    final neutralFg = colorScheme.onSurfaceVariant;
    final chipTextStyle =
        theme.textTheme.labelMedium?.copyWith(
          fontWeight: FontWeight.w500,
          fontFeatures: const [FontFeature.tabularFigures()],
        ) ??
        const TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w500,
          fontFeatures: [FontFeature.tabularFigures()],
        );

    return Wrap(
      key: downloadInfoMetadataChipsKey,
      spacing: 8,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            color: downloadedBg,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.check_circle_outline, size: 14, color: downloadedFg),
              const SizedBox(width: 4),
              Text('已下载', style: chipTextStyle.copyWith(color: downloadedFg)),
            ],
          ),
        ),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            color: neutralBg,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Text(
            '${item.pageCount} 页',
            style: chipTextStyle.copyWith(color: neutralFg),
          ),
        ),
        if (_sizeBytes != null)
          Container(
            key: downloadInfoSizeChipKey,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: neutralBg,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              formatImageCacheSize(_sizeBytes!),
              style: chipTextStyle.copyWith(color: neutralFg),
            ),
          ),
      ],
    );
  }

  Widget _buildDescription(BuildContext context, String description) {
    return ComicDescriptionCard(
      key: downloadInfoDescriptionKey,
      description: description,
      margin: const EdgeInsets.symmetric(horizontal: 20),
    );
  }

  String _formatIntegrityDamageSummary(
    downloads_backend.DownloadIntegrityReport report,
  ) {
    final damaged = report.missingOrCorruptPageIndices;
    if (damaged.isEmpty && report.coverDamaged) {
      return '封面文件缺失或损坏。修复将仅重新下载封面，保留完好页面文件。';
    }
    if (damaged.isEmpty) {
      return '本地下载记录不完整。修复将仅重新下载受损部分，保留完好文件。';
    }
    const maxListed = 8;
    final displayed = damaged
        .take(maxListed)
        .map((index) => '${index + 1}')
        .join('、');
    final pagesPart = damaged.length > maxListed
        ? '缺失页码：第 $displayed 页等共 ${damaged.length} 页。'
        : '缺失页码：第 $displayed 页。';
    final coverSuffix = report.coverDamaged ? '封面文件亦需重新下载。' : '';
    return '$pagesPart$coverSuffix修复将仅重新下载受损页面，保留完好文件。';
  }

  Widget _buildIntegritySection(
    BuildContext context,
    ComicDownloadInfoDto info,
  ) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    if (_checkingIntegrity) {
      return Container(
        key: downloadInfoIntegrityBannerKey,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: colorScheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: colorScheme.outlineVariant),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: colorScheme.primary,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '正在校验本地页面…',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: const LinearProgressIndicator(minHeight: 5),
            ),
          ],
        ),
      );
    }

    final report = _integrityReport;
    if (report != null) {
      if (report.isHealthy) {
        final okBg = isDark
            ? Colors.green.shade900.withValues(alpha: 0.28)
            : Colors.green.shade50;
        final okBorder = isDark
            ? Colors.green.shade700.withValues(alpha: 0.6)
            : Colors.green.shade300;
        final okAccent = isDark ? Colors.green.shade300 : Colors.green.shade800;
        return Container(
          key: downloadInfoIntegrityBannerKey,
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: okBg,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: okBorder),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.verified_outlined, size: 18, color: okAccent),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '本地页面校验通过',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: okAccent,
                      ),
                    ),
                  ),
                  Text(
                    '${report.intactPages} / ${report.totalPages} 页完好',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: okAccent,
                      fontWeight: FontWeight.w600,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                '所有本地文件均已通过完整性校验。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: isDark ? colorScheme.onSurface : Colors.green.shade900,
                ),
              ),
            ],
          ),
        );
      }

      final amberBg = isDark
          ? Colors.amber.shade900.withValues(alpha: 0.25)
          : const Color(0xFFFFF4E3);
      final amberBorder = isDark
          ? Colors.amber.shade700.withValues(alpha: 0.65)
          : const Color(0xFFFFB95F);
      final amberAccent = isDark
          ? Colors.amber.shade200
          : const Color(0xFF653E00);
      final amberBody = isDark
          ? colorScheme.onSurface
          : const Color(0xFF2A1700);
      final amberProgressColor = isDark
          ? Colors.amber.shade400
          : const Color(0xFF805000);
      final progressValue = report.totalPages > 0
          ? (report.intactPages / report.totalPages).clamp(0.0, 1.0)
          : 0.0;
      final title = report.damagedPageCount > 0
          ? (report.coverDamaged
                ? '检测到 ${report.damagedPageCount} 页及封面缺失或损坏'
                : '检测到 ${report.damagedPageCount} 页缺失或损坏')
          : (report.coverDamaged ? '检测到封面文件缺失或损坏' : '检测到本地文件不完整');
      final repairLabel = _repairingIntegrity
          ? '正在修复…'
          : (report.damagedPageCount > 0 ? '仅修复缺失页' : '仅修复封面');

      return Container(
        key: downloadInfoIntegrityBannerKey,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: amberBg,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: amberBorder),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.warning_amber_rounded, size: 20, color: amberAccent),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    title,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: amberAccent,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '${report.intactPages} / ${report.totalPages} 页完好',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: amberAccent,
                    fontWeight: FontWeight.w600,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              _formatIntegrityDamageSummary(report),
              style: theme.textTheme.bodySmall?.copyWith(
                color: amberBody,
                height: 1.45,
              ),
            ),
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: progressValue,
                minHeight: 6,
                color: amberProgressColor,
                backgroundColor: isDark
                    ? colorScheme.surfaceContainerHighest
                    : Colors.white.withValues(alpha: 0.8),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    key: downloadInfoRepairIntegrityButtonKey,
                    onPressed: _repairingIntegrity
                        ? null
                        : () => _repairIntegrity(info),
                    icon: _repairingIntegrity
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.build_outlined, size: 18),
                    label: Text(repairLabel),
                  ),
                ),
                const SizedBox(width: 10),
                OutlinedButton(
                  key: downloadInfoIntegritySwitchMirrorButtonKey,
                  onPressed: _repairingIntegrity ? null : _switchMirror,
                  child: const Text('切换分流'),
                ),
              ],
            ),
          ],
        ),
      );
    }

    // Inline recovery prompt after an offline read failure.
    return Container(
      key: downloadInfoIntegrityBannerKey,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colorScheme.errorContainer.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colorScheme.error.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.error_outline, size: 18, color: colorScheme.error),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '离线阅读打开失败',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: colorScheme.error,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '本地页面文件可能缺失或损坏，可检查完整性并仅修复受损页面。',
            style: theme.textTheme.bodySmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 10),
          FilledButton.icon(
            key: downloadInfoOfflineErrorCheckButtonKey,
            onPressed: () => _runIntegrityCheck(info),
            icon: const Icon(Icons.verified_outlined, size: 18),
            label: const Text('检查完整性'),
          ),
        ],
      ),
    );
  }

  Widget _buildStatusSection(BuildContext context, ComicDownloadInfoDto info) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final bool isDeleting = info.deleting;
    final bool isFailed =
        !isDeleting && info.status == downloads_backend.downloadStatusFailed;
    final bool isPaused =
        !isDeleting && info.status == downloads_backend.downloadStatusPaused;
    final bool isPending =
        !isDeleting && info.status == downloads_backend.downloadStatusPending;

    final Color pausedColor = theme.brightness == Brightness.dark
        ? Colors.amber.shade300
        : Colors.amber.shade800;
    final Color accentColor = (isDeleting || isFailed)
        ? colorScheme.error
        : isPaused
        ? pausedColor
        : colorScheme.primary;
    final Color backgroundColor = (isDeleting || isFailed)
        ? colorScheme.errorContainer.withValues(alpha: 0.45)
        : isPaused
        ? pausedColor.withValues(alpha: 0.14)
        : colorScheme.primaryContainer.withValues(alpha: 0.45);
    final Color borderColor = accentColor.withValues(alpha: 0.32);

    final IconData statusIcon = isDeleting
        ? Icons.delete_outline
        : isFailed
        ? Icons.error_outline
        : isPaused
        ? Icons.pause_circle_outline
        : isPending
        ? Icons.downloading
        : Icons.warning_amber_rounded;
    final String statusTitle = isDeleting
        ? '正在删除中'
        : isFailed
        ? '下载失败'
        : isPaused
        ? '已暂停'
        : isPending
        ? '下载中'
        : '下载未完成';
    final String errorReason = isFailed ? info.lastErrorMessage.trim() : '';
    final String failingHostLabel = isFailed
        ? host_config.formatMirrorHostLabel(
            info.lastErrorHost.trim().isNotEmpty
                ? info.lastErrorHost
                : info.host,
          )
        : '';
    final String activeMirrorLabel = host_config.currentHost();

    final String statusHint = isDeleting
        ? '该下载正在删除中，暂不可离线阅读或重试'
        : isFailed
        ? (errorReason.isNotEmpty ? errorReason : '部分页面下载失败，重试将保留已下载的页面')
        : isPaused
        ? '下载已暂停，已下载的页面会保留，点击继续下载可恢复任务'
        : isPending
        ? '下载完成后即可离线阅读'
        : '本地页面尚未完整下载，暂不可离线阅读';

    final bool showProgressBar =
        !isDeleting && (isPending || info.pageCount > 0);
    final double? progressValue = info.pageCount > 0
        ? (info.pageDown / info.pageCount).clamp(0.0, 1.0)
        : (isPending ? null : 0.0);

    return Container(
      key: downloadInfoStatusBannerKey,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(statusIcon, size: 18, color: accentColor),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  statusTitle,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: accentColor,
                  ),
                ),
              ),
              if (!isDeleting)
                Text(
                  '${info.pageDown} / ${info.pageCount}',
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            statusHint,
            style: theme.textTheme.bodySmall?.copyWith(
              color: isFailed
                  ? colorScheme.error
                  : colorScheme.onSurfaceVariant,
            ),
          ),
          if (isFailed) ...[
            if (failingHostLabel.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                '失败分流：$failingHostLabel',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            const SizedBox(height: 2),
            Text(
              '当前分流：$activeMirrorLabel（重试将自动使用当前分流并保留已下页面）',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ],
          if (showProgressBar) ...[
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: LinearProgressIndicator(
                value: progressValue,
                minHeight: 5,
                color: accentColor,
                backgroundColor: colorScheme.surfaceContainerHighest,
              ),
            ),
          ],
          if (!isDeleting && (isFailed || isPaused || isPending)) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (isFailed)
                  FilledButton.icon(
                    key: downloadInfoRetryButtonKey,
                    onPressed: _retrying
                        ? null
                        : () => _retryFailedDownload(info),
                    icon: _retrying
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.refresh, size: 18),
                    label: Text(_retrying ? '正在重试…' : '重试下载'),
                  ),
                if (isFailed)
                  OutlinedButton.icon(
                    key: downloadInfoSwitchMirrorButtonKey,
                    onPressed: _retrying ? null : _switchMirror,
                    icon: const Icon(Icons.swap_horiz, size: 18),
                    label: const Text('切换分流'),
                  ),
                if (isPaused)
                  FilledButton.icon(
                    key: downloadInfoRetryButtonKey,
                    onPressed: _retrying
                        ? null
                        : () => _resumePausedDownload(info),
                    icon: _retrying
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.play_arrow, size: 18),
                    label: Text(_retrying ? '正在继续…' : '继续下载'),
                  ),
                if (isPending)
                  OutlinedButton.icon(
                    key: downloadInfoPauseButtonKey,
                    onPressed: _retrying
                        ? null
                        : () => _pauseActiveDownload(info),
                    icon: _retrying
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.pause, size: 18),
                    label: Text(_retrying ? '正在暂停…' : '暂停下载'),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildReadingActions(BuildContext context, ComicDownloadInfoDto info) {
    final canRead = _canReadOffline(info);
    return ValueListenableBuilder<int>(
      valueListenable: _positionNotifier,
      builder: (BuildContext context, int position, _) {
        final hasProgress = position > 0;
        final pageCount = info.pageCount;
        final displayPage =
            (pageCount > 0 ? position.clamp(0, pageCount - 1) : position) + 1;
        return SafeArea(
          child: Align(
            alignment: Alignment.bottomRight,
            child: Padding(
              padding: const EdgeInsets.only(right: 20, bottom: 24),
              child: DetailReadingActionGroup(
                hasProgress: hasProgress,
                primaryLabel: hasProgress ? '继续第 $displayPage 页' : '开始阅读',
                heroTag: hasProgress
                    ? 'download_info_continue_read'
                    : 'download_info_read',
                enabled: canRead,
                loading: _openingReader,
                onPrimaryPressed: () {
                  _openOfflineReader(
                    info: info,
                    initRank: hasProgress ? position : 0,
                  );
                },
                onRestartPressed: hasProgress
                    ? () {
                        _openOfflineReader(info: info, initRank: 0);
                      }
                    : null,
              ),
            ),
          ),
        );
      },
    );
  }

  bool _isCurrentRoute() {
    final route = liveSyncSubscribedRoute ?? ModalRoute.of(context);
    return route == null || route.isCurrent;
  }

  Future<void> _openOfflineReader({
    ComicDownloadInfoDto? info,
    int initRank = 0,
  }) async {
    if (_openingReader || !_isCurrentRoute()) {
      return;
    }
    final openSeq = ++_openReaderSeq;
    setState(() {
      _openingReader = true;
    });
    final comicId = widget.e.id;
    final title = (info != null && info.title.isNotEmpty)
        ? info.title
        : widget.e.title;
    try {
      final pagesLoader =
          widget._loadOfflinePagesForTest ?? methods.offlineDownloadPages;
      final pagesResult = await pagesLoader(comicId);
      if (!mounted ||
          openSeq != _openReaderSeq ||
          comicId != widget.e.id ||
          !_isCurrentRoute()) {
        return;
      }
      final safeInitRank = pagesResult.pages.isEmpty || initRank < 0
          ? 0
          : (initRank >= pagesResult.pages.length
                ? pagesResult.pages.length - 1
                : initRank);
      final comicInfo = info == null
          ? null
          : ComicInfo(
              labels: info.labels,
              tags: info.tags,
              description: info.description,
            );
      ComicPagesResult? prefetched = pagesResult;
      Future<ComicPagesResult> loadResult() {
        final initial = prefetched;
        if (initial != null) {
          prefetched = null;
          return Future<ComicPagesResult>.value(initial);
        }
        return pagesLoader(comicId);
      }

      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (BuildContext context) {
            return ComicReaderScreen(
              comic: ComicSimple(
                id: comicId,
                cover: methods.offlineDownloadCoverUri(comicId),
                title: title,
                favouriteId: 0,
              ),
              comicInfo: comicInfo,
              initRank: safeInitRank,
              loadResult: loadResult,
            );
          },
        ),
      );
    } catch (e) {
      if (!mounted ||
          openSeq != _openReaderSeq ||
          comicId != widget.e.id ||
          !_isCurrentRoute()) {
        return;
      }
      defaultToast(context, _formatOfflineReadError(e));
      if (_canReadOffline(_info) && !_offlineReadFailed) {
        setState(() {
          _offlineReadFailed = true;
        });
      }
    } finally {
      if (openSeq == _openReaderSeq) {
        if (mounted) {
          setState(() {
            _openingReader = false;
          });
        } else {
          _openingReader = false;
        }
      }
    }
  }

  String _formatOfflineReadError(Object error) {
    if (error is OfflineDownloadImageException) {
      final msg = error.message;
      if (msg.contains('is being deleted')) {
        return '无法离线阅读：该漫画正在删除中';
      }
      if (msg.contains('was not found')) {
        return '无法离线阅读：未找到该下载记录';
      }
      if (msg.contains('is incomplete') ||
          msg.contains('is not completed') ||
          msg.contains('page records are incomplete')) {
        return '无法离线阅读：该漫画尚未下载完成，请等待或重新下载';
      }
      if (msg.contains('no available pages')) {
        return '无法离线阅读：该漫画没有可阅读的页面';
      }
      if (msg.contains('empty local path') ||
          msg.contains('invalid page_index')) {
        return '无法离线阅读：本地页面记录异常，请尝试重新下载';
      }
      return '无法离线阅读：本地下载数据异常，请稍后重试或重新下载';
    }
    if (error is FileSystemException) {
      return '无法离线阅读：本地文件暂不可访问，请检查存储空间或权限后重试';
    }
    return '暂时无法打开已下载的内容，请稍后重试';
  }

  Widget _buildTag(String tag) {
    return CcBuilder(
      (context) => ComicDetailTagChip(
        tag: tag,
        label: ccConvert(tag),
        onSearch: (rawTag) {
          Navigator.of(context).push(
            MaterialPageRoute(
              builder: (BuildContext context) {
                return BrowserScreen(tag: rawTag);
              },
            ),
          );
        },
        onAddToExclusionTemplate: (rawTag) {
          unawaited(
            showAddTagToExclusionTemplateDialog(
              context,
              tag: rawTag,
              displayLabel: ccConvert(rawTag),
            ),
          );
        },
      ),
    );
  }
}
