import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/lab/shelf/shelf_models.dart';
import 'package:wnacg/screens/comic_info_screen.dart';
import 'package:wnacg/screens/download_info_screen.dart';

import '../share/reading_list_codec.dart';
import '../share/reading_lists_screen.dart';
import 'discovery_screen.dart' show RecommendDiscoveryScreen;
import 'folder_analysis_task.dart';
import 'jm_import.dart';
import 'preference_insights.dart' show PreferenceInsightsScreen;
import 'recommend_controller.dart';
import 'recommend_import_bridge.dart';
import 'recommend_models.dart';
import 'recommend_store.dart';
import 'tag_engine.dart';
import 'tag_import.dart' show TagImport;

const Key recommendEnableSwitchKey = Key('RECOMMEND_ENABLE_SWITCH');
const Key recommendOptInEnableButtonKey = Key('RECOMMEND_OPT_IN_ENABLE_BUTTON');
const Key recommendOptInCardKey = Key('RECOMMEND_OPT_IN_CARD');
const Key recommendSummaryCardKey = Key('RECOMMEND_SUMMARY_CARD');
const Key recommendRefreshButtonKey = Key('RECOMMEND_REFRESH_BUTTON');
const Key recommendDiscoveryButtonKey = Key('RECOMMEND_DISCOVERY_BUTTON');
const Key recommendInsightsButtonKey = Key('RECOMMEND_INSIGHTS_BUTTON');
const Key recommendOfficialFolderButtonKey = Key(
  'RECOMMEND_OFFICIAL_FOLDER_BUTTON',
);
const Key recommendPasteImportButtonKey = Key('RECOMMEND_PASTE_IMPORT_BUTTON');
const Key recommendClearDisableButtonKey = Key(
  'RECOMMEND_CLEAR_DISABLE_BUTTON',
);
const Key recommendClearDisableConfirmKey = Key(
  'RECOMMEND_CLEAR_DISABLE_CONFIRM',
);
const Key recommendFolderSnapshotCardKey = Key(
  'RECOMMEND_FOLDER_SNAPSHOT_CARD',
);
const Key recommendFolderNextPageButtonKey = Key(
  'RECOMMEND_FOLDER_NEXT_PAGE_BUTTON',
);
const Key recommendFolderClearButtonKey = Key('RECOMMEND_FOLDER_CLEAR_BUTTON');
const Key recommendImportedTagsCardKey = Key('RECOMMEND_IMPORTED_TAGS_CARD');
const Key recommendImportClearButtonKey = Key('RECOMMEND_IMPORT_CLEAR_BUTTON');
const Key recommendRankedListKey = Key('RECOMMEND_RANKED_LIST');
const Key recommendEmptyListKey = Key('RECOMMEND_EMPTY_LIST');
const Key recommendStorageIssueBannerKey = Key(
  'RECOMMEND_STORAGE_ISSUE_BANNER',
);

// Local style switcher (7B-02) and reading-list sharing (7B-03).
const Key recommendStylePickerKey = Key('RECOMMEND_STYLE_PICKER');
const Key recommendStyleDropdownKey = Key('RECOMMEND_STYLE_DROPDOWN');
const Key recommendStyleCreateButtonKey = Key('RECOMMEND_STYLE_CREATE_BUTTON');
const Key recommendStyleRenameButtonKey = Key('RECOMMEND_STYLE_RENAME_BUTTON');
const Key recommendStyleDeleteButtonKey = Key('RECOMMEND_STYLE_DELETE_BUTTON');
const Key recommendStyleNameFieldKey = Key('RECOMMEND_STYLE_NAME_FIELD');
const Key recommendStyleNameConfirmKey = Key('RECOMMEND_STYLE_NAME_CONFIRM');
const Key recommendStyleDeleteConfirmKey = Key(
  'RECOMMEND_STYLE_DELETE_CONFIRM',
);
const Key recommendShareCopyButtonKey = Key('RECOMMEND_SHARE_COPY_BUTTON');
const Key recommendShareImportButtonKey = Key('RECOMMEND_SHARE_IMPORT_BUTTON');
const Key recommendManageSheetButtonKey = Key('RECOMMEND_MANAGE_SHEET_BUTTON');

const String _defaultStyleId = 'default';
const int _maxStyleNameCodePoints = 24;
const int _maxStyleCount = 12;

final RoundedRectangleBorder _preferenceDialogShape = RoundedRectangleBorder(
  borderRadius: BorderRadius.circular(20),
  side: BorderSide.none,
);

/// Keeps dialog content inside the visible viewport, including when the IME is
/// open, without imposing the same arbitrary height on every device.
double _responsiveDialogContentMaxHeight(BuildContext context) {
  final media = MediaQuery.of(context);
  final visibleHeight =
      media.size.height -
      media.viewInsets.vertical -
      media.viewPadding.vertical;
  return (visibleHeight - 200).clamp(128.0, 560.0).toDouble();
}

const int recommendFolderBatchMaxPages = 5;

const Key recommendFolderDialogKey = Key('RECOMMEND_FOLDER_DIALOG');
const Key recommendFolderChooseNextKey = Key('RECOMMEND_FOLDER_CHOOSE_NEXT');
const Key recommendFolderConfirmViewKey = Key('RECOMMEND_FOLDER_CONFIRM_VIEW');
const Key recommendFolderConfirmFetchKey = Key(
  'RECOMMEND_FOLDER_CONFIRM_FETCH',
);
const Key recommendFolderModeAllKey = Key('RECOMMEND_FOLDER_MODE_ALL');
const Key recommendFolderModeSingleKey = Key('RECOMMEND_FOLDER_MODE_SINGLE');
const Key recommendFolderModeBatchKey = Key('RECOMMEND_FOLDER_MODE_BATCH');
const Key recommendFolderRangeAllKey = Key('RECOMMEND_FOLDER_RANGE_ALL');
const Key recommendFolderRangeLatestKey = Key('RECOMMEND_FOLDER_RANGE_LATEST');
const Key recommendFolderLatestCountFieldKey = Key(
  'RECOMMEND_FOLDER_LATEST_COUNT',
);
const Key recommendFolderFetchTagsKey = Key('RECOMMEND_FOLDER_FETCH_TAGS');
const Key recommendFolderContinueToggleKey = Key(
  'RECOMMEND_FOLDER_CONTINUE_TOGGLE',
);
const Key recommendFolderProgressKey = Key('RECOMMEND_FOLDER_PROGRESS');
const Key recommendFolderCancelCaptureKey = Key(
  'RECOMMEND_FOLDER_CANCEL_CAPTURE',
);
const Key recommendFolderTaskCardKey = Key('RECOMMEND_FOLDER_TASK_CARD');
const Key recommendFolderTaskRateLimitNoticeKey = Key(
  'RECOMMEND_FOLDER_TASK_RATE_LIMIT_NOTICE',
);
const Key recommendFolderTaskCancelKey = Key('RECOMMEND_FOLDER_TASK_CANCEL');
const Key recommendFolderTaskResumeKey = Key('RECOMMEND_FOLDER_TASK_RESUME');
const Key recommendFolderTaskRetryKey = Key('RECOMMEND_FOLDER_TASK_RETRY');
const Key recommendFolderTaskDismissKey = Key('RECOMMEND_FOLDER_TASK_DISMISS');
const Key recommendFolderTaskConfirmTagsKey = Key(
  'RECOMMEND_FOLDER_TASK_CONFIRM_TAGS',
);
const Key recommendFolderTaskSkipTagsKey = Key(
  'RECOMMEND_FOLDER_TASK_SKIP_TAGS',
);

const Key recommendImportDialogKey = Key('RECOMMEND_IMPORT_DIALOG');
const Key recommendImportTextFieldKey = Key('RECOMMEND_IMPORT_TEXT_FIELD');
const Key recommendImportPreviewButtonKey = Key(
  'RECOMMEND_IMPORT_PREVIEW_BUTTON',
);
const Key recommendImportPreviewSectionKey = Key(
  'RECOMMEND_IMPORT_PREVIEW_SECTION',
);
const Key recommendImportConfirmButtonKey = Key(
  'RECOMMEND_IMPORT_CONFIRM_BUTTON',
);
const Key recommendPasteImportMergeOptionKey = Key(
  'RECOMMEND_PASTE_IMPORT_MERGE',
);
const Key recommendPasteImportReplaceOptionKey = Key(
  'RECOMMEND_PASTE_IMPORT_REPLACE',
);

// Compact "import from jmcomic-next" entry (Android-only, inside the enabled
// import flow next to the paste-import button).
const Key recommendJmImportButtonKey = Key('RECOMMEND_JM_IMPORT_BUTTON');
const Key recommendJmImportDialogKey = Key('RECOMMEND_JM_IMPORT_DIALOG');
const Key recommendJmImportMergeOptionKey = Key('RECOMMEND_JM_IMPORT_MERGE');
const Key recommendJmImportReplaceOptionKey = Key(
  'RECOMMEND_JM_IMPORT_REPLACE',
);
const Key recommendJmImportCancelKey = Key('RECOMMEND_JM_IMPORT_CANCEL');
const Key recommendJmImportConfirmKey = Key('RECOMMEND_JM_IMPORT_CONFIRM');

/// Compact opt-in local reading preference experiment screen (`EXP-04` +
/// minimal `EXP-05`).
///
/// Attribution:
/// - Independent Dart UI/workflow implementation for wnacg Lab.
/// - Conceptual UI organization (preference insights & feedback overview)
///   acknowledges `HongShi2333/jmcomic-next`
///   (`50428f13efd23e359897972442afb0ebdd0c7dfd`, GPL-3.0, read-only reference
///   `ReadingPreferenceScreen.kt` / `RecommendationFeedbackPane.kt`); zero
///   upstream source code was copied.
///
/// Guarantees:
/// - Default OFF with zero local history/download/shelf reads and zero network
///   requests until enabled.
/// - Local ranking stays offline and only uses tagged local records/candidates
///   (joining real `view_log` history by ID with existing shelf/download tags);
///   missing-tag counts are shown explicitly and never treated as negative.
/// - Optional discovery (`RecommendDiscoveryScreen`) sends tag searches only
///   for user-confirmed labels, never automatically.
/// - Official folder snapshots require explicit selection + confirmation via
///   existing read-only APIs (default whole-folder scan from page 1 to last,
///   with optional quick single-page / batch up to 5 pages), with progress and
///   cancel. Per-work public tag requests occur only in whole-folder mode when
///   the user keeps "补充官网标签" enabled (the default, no images).
///   Never stores account data, titles, URLs, or untagged ID lists.
/// - Tag paste/import previews normalized tags before confirmation and never
///   stores raw pasted text.
class RecommendScreen extends StatefulWidget {
  final TagRecommendController? controller;
  final TagRecommendController? _controllerForTest;
  final RecommendTagImportParser? _importParserForTest;
  final JmPreferenceImporter? _jmImporterForTest;
  final void Function(BuildContext context, ShelfItem item)? _onOpenItemForTest;

  const RecommendScreen({
    super.key,
    this.controller,
    @visibleForTesting TagRecommendController? controllerForTest,
    @visibleForTesting RecommendTagImportParser? importParserForTest,
    @visibleForTesting JmPreferenceImporter? jmImporterForTest,
    @visibleForTesting
    void Function(BuildContext context, ShelfItem item)? onOpenItemForTest,
  }) : _controllerForTest = controllerForTest,
       _importParserForTest = importParserForTest,
       _jmImporterForTest = jmImporterForTest,
       _onOpenItemForTest = onOpenItemForTest;

  @override
  State<RecommendScreen> createState() => _RecommendScreenState();
}

class _RecommendScreenState extends State<RecommendScreen>
    with WidgetsBindingObserver {
  late TagRecommendController _controller;
  bool _loading = true;
  bool _busyFolderPage = false;
  bool _folderDialogOpen = false;
  bool _jmImportInProgress = false;
  final ValueNotifier<int> _manageSheetRevision = ValueNotifier<int>(0);
  Object? _loadError;

  JmPreferenceImporter get _jmImporter =>
      widget._jmImporterForTest ?? const JmPreferenceImporter();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _controller =
        widget.controller ??
        widget._controllerForTest ??
        labTagRecommendController;
    _controller.addListener(_onControllerChanged);
    unawaited(_initialLoad());
    unawaited(_controller.loadFolderAnalysisTask());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.detached) {
      unawaited(_controller.flushFolderAnalysisTaskBestEffort());
    } else if (state == AppLifecycleState.resumed) {
      unawaited(_controller.loadFolderAnalysisTask(forceReload: true));
    }
  }

  @override
  void didUpdateWidget(covariant RecommendScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    final next = widget._controllerForTest ?? labTagRecommendController;
    if (!identical(next, _controller)) {
      _controller.removeListener(_onControllerChanged);
      _controller = next;
      _controller.addListener(_onControllerChanged);
      unawaited(_initialLoad());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller.removeListener(_onControllerChanged);
    _manageSheetRevision.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _initialLoad() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      await _controller.loadView(forceReloadStore: true);
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadError = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadError = error;
      });
    }
  }

  Future<void> _refreshLocal() async {
    if (!_controller.isEnabled || _controller.isSwitchingStyle) {
      return;
    }
    final styleEpoch = _controller.styleEpoch;
    try {
      await _controller.loadView(forceReloadLocal: true);
      if (!mounted || _controller.styleEpoch != styleEpoch) return;
      _showToast('已刷新本地排序');
    } catch (_) {
      if (!mounted || _controller.styleEpoch != styleEpoch) return;
      _showToast('刷新本地数据失败，请重试');
    }
  }

  Future<void> _setEnabled(bool value) async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      await _controller.setEnabled(value);
      if (!mounted) return;
      setState(() {
        _loading = false;
      });
      _showToast(value ? '已开启本地阅读偏好' : '已关闭本地阅读偏好');
    } on RecommendStorageException catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
      });
      _showToast(error.userMessage, duration: const Duration(seconds: 4));
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
      });
      _showToast('切换阅读偏好状态失败，请重试');
    }
  }

  Future<void> _confirmClearAndDisable() async {
    final styleEpoch = _controller.isEnabled ? _controller.styleEpoch : null;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        shape: _preferenceDialogShape,
        backgroundColor: Theme.of(dialogContext).colorScheme.surface,
        elevation: 6,
        title: const Text('清空并关闭阅读偏好？'),
        content: const Text(
          '将删除本机保存的全部风格的喜欢/不喜欢反馈、收藏夹分析结果与导入标签'
          '（包括「综合」和所有自定义风格），并恢复默认关闭状态。'
          '不会影响「我的清单」、本地标记、下载、阅读历史或官网收藏。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: recommendClearDisableConfirmKey,
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('确认清空并关闭'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    if (styleEpoch != null &&
        _controller.isEnabled &&
        _controller.styleEpoch != styleEpoch) {
      return;
    }
    try {
      await _controller.clearAndDisable();
      if (!mounted) return;
      _showToast('已清空并关闭阅读偏好');
    } catch (_) {
      if (!mounted) return;
      _showToast('清空失败，请重试');
    }
  }

  void _openDiscoveryScreen() {
    if (!_controller.isEnabled) {
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => RecommendDiscoveryScreen(
          controller: _controller,
          openedFromRecommendScreen: true,
        ),
      ),
    );
  }

  void _openPreferenceInsightsScreen() {
    if (!_controller.isEnabled) {
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PreferenceInsightsScreen(controller: _controller),
      ),
    );
  }

  bool get _styleActionsLocked =>
      _loading || _controller.isSwitchingStyle || !_controller.isEnabled;

  String _safeStyleErrorMessage(Object error, String fallback) {
    if (error is ArgumentError) {
      final message = error.message;
      if (message is String && message.isNotEmpty) {
        return message;
      }
    } else if (error is StateError) {
      final message = error.message;
      if (message.isNotEmpty) {
        return message;
      }
    } else if (error is RecommendStorageException) {
      return error.userMessage;
    }
    return fallback;
  }

  Future<void> _switchStyle(String id) async {
    if (_styleActionsLocked || id == _controller.activeStyleId) {
      return;
    }
    final targetName = _controller.styleNames[id] ?? id;
    try {
      await _controller.switchStyle(id);
      if (!mounted) return;
      _showToast('已切换到风格：$targetName');
    } catch (error) {
      if (!mounted) return;
      _showToast(
        _safeStyleErrorMessage(error, '切换风格失败，请重试'),
        duration: const Duration(seconds: 3),
      );
    }
  }

  Future<void> _openCreateStyleDialog() async {
    if (_styleActionsLocked) {
      return;
    }
    if (_controller.styleNames.length >= _maxStyleCount) {
      _showToast(
        '最多只能创建 $_maxStyleCount 个风格',
        duration: const Duration(seconds: 3),
      );
      return;
    }
    final styleEpoch = _controller.styleEpoch;
    final existingNames = _controller.styleNames.values.toSet();
    final name = await showDialog<String>(
      context: context,
      builder: (dialogContext) => _StyleNameDialog(
        title: '新建风格',
        confirmLabel: '创建并切换',
        initialName: '',
        existingNames: existingNames,
      ),
    );
    if (name == null || !mounted || !_controller.isEnabled) {
      return;
    }
    if (_controller.styleEpoch != styleEpoch || _controller.isSwitchingStyle) {
      return;
    }
    try {
      await _controller.createStyle(name);
      if (!mounted) return;
      _showToast('已创建并切换到风格：${_controller.activeStyleName}');
    } catch (error) {
      if (!mounted) return;
      _showToast(
        _safeStyleErrorMessage(error, '创建风格失败，请重试'),
        duration: const Duration(seconds: 3),
      );
    }
  }

  Future<void> _openRenameStyleDialog() async {
    if (_styleActionsLocked) {
      return;
    }
    final styleId = _controller.activeStyleId;
    if (styleId == _defaultStyleId) {
      return;
    }
    final currentName =
        _controller.styleNames[styleId] ?? _controller.activeStyleName;
    final existingNames = <String>{
      for (final entry in _controller.styleNames.entries)
        if (entry.key != styleId) entry.value,
    };
    final styleEpoch = _controller.styleEpoch;
    final name = await showDialog<String>(
      context: context,
      builder: (dialogContext) => _StyleNameDialog(
        title: '重命名风格',
        confirmLabel: '保存',
        initialName: currentName,
        existingNames: existingNames,
      ),
    );
    if (name == null || !mounted || !_controller.isEnabled) {
      return;
    }
    if (_controller.styleEpoch != styleEpoch || _controller.isSwitchingStyle) {
      return;
    }
    try {
      await _controller.renameStyle(styleId, name);
      if (!mounted) return;
      _showToast('已重命名为：${_controller.styleNames[styleId] ?? name}');
    } catch (error) {
      if (!mounted) return;
      _showToast(
        _safeStyleErrorMessage(error, '重命名风格失败，请重试'),
        duration: const Duration(seconds: 3),
      );
    }
  }

  Future<void> _confirmDeleteStyle() async {
    if (_styleActionsLocked) {
      return;
    }
    final styleId = _controller.activeStyleId;
    if (styleId == _defaultStyleId) {
      return;
    }
    final styleName = _controller.activeStyleName;
    final styleEpoch = _controller.styleEpoch;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        shape: _preferenceDialogShape,
        backgroundColor: Theme.of(dialogContext).colorScheme.surface,
        elevation: 6,
        title: Text('删除风格「$styleName」？'),
        content: const Text(
          '将仅删除该风格在本机保存的喜欢/不喜欢反馈、收藏夹分析结果与导入标签，'
          '不影响其他风格，也不会影响「我的清单」、本地标记、下载、阅读历史或官网收藏。'
          '若删除的是当前风格，将回到「综合」。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: recommendStyleDeleteConfirmKey,
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('确认删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted || !_controller.isEnabled) {
      return;
    }
    if (_controller.styleEpoch != styleEpoch || _controller.isSwitchingStyle) {
      return;
    }
    try {
      await _controller.deleteStyle(styleId);
      if (!mounted) return;
      _showToast('已删除风格：$styleName');
    } catch (error) {
      if (!mounted) return;
      _showToast(
        _safeStyleErrorMessage(error, '删除风格失败，请重试'),
        duration: const Duration(seconds: 3),
      );
    }
  }

  List<SharedWork> _currentSharedWorks(RecommendViewSnapshot snap) {
    return <SharedWork>[
      for (final entry in snap.rankedItems)
        SharedWork(id: entry.workId, title: entry.localWork.displayTitle),
    ];
  }

  Future<void> _openOfficialFolderDialog() async {
    if (_folderDialogOpen ||
        !_controller.isEnabled ||
        _controller.isSwitchingStyle) {
      return;
    }
    final styleEpoch = _controller.styleEpoch;
    final styleName = _controller.activeStyleName;
    _folderDialogOpen = true;
    try {
      if (!_controller.isOfficialAccountLoggedIn) {
        await showDialog<void>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            shape: _preferenceDialogShape,
            backgroundColor: Theme.of(dialogContext).colorScheme.surface,
            elevation: 6,
            title: const Text('尚未登录官网账号'),
            content: const Text('请先登录官网账号后再手动选择收藏夹进行分析。当前不会发起任何网络请求。'),
            actions: [
              TextButton(
                style: _actionTextStyle(),
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('知道了'),
              ),
            ],
          ),
        );
        return;
      }
      if (!mounted ||
          !_controller.isEnabled ||
          _controller.isSwitchingStyle ||
          _controller.styleEpoch != styleEpoch) {
        return;
      }

      final launched = await showDialog<Object>(
        context: context,
        builder: (dialogContext) => _OfficialFolderSnapshotDialog(
          controller: _controller,
          styleEpoch: styleEpoch,
          styleName: styleName,
        ),
      );
      if (launched is FolderAnalysisTaskState &&
          mounted &&
          _controller.isEnabled &&
          _controller.styleEpoch == styleEpoch) {
        _showToast('已启动异步分析任务，可随时离开当前页面');
      } else if (launched is RecommendFolderSnapshot &&
          mounted &&
          _controller.isEnabled &&
          _controller.styleEpoch == styleEpoch) {
        final snapshot = launched;
        if (snapshot.wholeFolder) {
          final fullScopeLabel = snapshot.folderId == 0 ? '整个书架' : '整个收藏夹';
          final cappedLabel = snapshot.maxBooks == null
              ? fullScopeLabel
              : '最近 ${snapshot.totalFetchedCount} 本';
          if (snapshot.totalFetchedCount == 0) {
            _showToast(
              '已完成$cappedLabel分析：目录为空'
              '${snapshot.maxBooks == null ? '（共 ${snapshot.maxPage} 页）' : ''}',
            );
          } else {
            final tagNote = snapshot.fetchedTags.isNotEmpty
                ? '（含补充标签 ${snapshot.fetchedTags.length} 本）'
                : '';
            _showToast(
              '已完成$cappedLabel分析：已分析 ${snapshot.matchedTaggedCount} 本$tagNote，'
              '缺标签 ${snapshot.missingTagCount} 本'
              '${snapshot.maxBooks == null ? '（共 ${snapshot.maxPage} 页）' : ''}',
            );
          }
        } else {
          _showToast(
            '已完成部分分析：匹配 ${snapshot.matchedTaggedCount} 本，'
            '缺标签 ${snapshot.missingTagCount} 本'
            '（第 ${snapshot.fetchedPages}/${snapshot.maxPage} 页）',
          );
        }
      }
    } finally {
      _folderDialogOpen = false;
    }
  }

  Future<void> _fetchNextFolderPage(RecommendFolderSnapshot folder) async {
    if (_busyFolderPage ||
        folder.wholeFolder ||
        !folder.hasMorePages ||
        _controller.isSwitchingStyle ||
        !_controller.isEnabled) {
      return;
    }
    final styleEpoch = _controller.styleEpoch;
    final styleName = _controller.activeStyleName;
    final nextPage = folder.fetchedPages + 1;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        shape: _preferenceDialogShape,
        backgroundColor: Theme.of(dialogContext).colorScheme.surface,
        elevation: 6,
        title: Text('读取第 $nextPage/${folder.maxPage} 页？'),
        content: Text(
          '读取「${ccConvert(folder.folderName)}」的第 $nextPage 页，'
          '结果保存到「$styleName」，不会修改官网收藏。',
        ),
        actions: [
          TextButton(
            style: _actionTextStyle(),
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: _primaryActionStyle(context),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('确认读取'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    if (!_controller.isEnabled || _controller.styleEpoch != styleEpoch) {
      return;
    }
    bool stale() => !mounted || _controller.styleEpoch != styleEpoch;
    setState(() {
      _busyFolderPage = true;
    });
    try {
      final updated = await _controller.captureOfficialFolderBatch(
        folderId: folder.folderId,
        folderName: folder.folderName,
        startPage: nextPage,
        appendToExisting: true,
        maxPages: 1,
        cancelled: stale,
      );
      if (stale()) return;
      _showToast(
        '已更新分析至第 ${updated.fetchedPages}/${updated.maxPage} 页：'
        '匹配 ${updated.matchedTaggedCount} 本，缺标签 ${updated.missingTagCount} 本',
      );
    } on RecommendFolderNotLoggedInException catch (error) {
      if (stale()) return;
      _showToast('$error');
    } on RecommendFolderSessionChangedException catch (error) {
      if (stale()) return;
      _showToast('$error');
    } on RecommendStorageException catch (error) {
      if (stale()) return;
      _showToast(error.userMessage, duration: const Duration(seconds: 4));
    } catch (_) {
      if (stale()) return;
      _showToast('读取下一页收藏夹失败，请重试');
    } finally {
      if (mounted) {
        setState(() {
          _busyFolderPage = false;
        });
      }
    }
  }

  Future<void> _clearFolderSnapshot() async {
    if (!_controller.isEnabled || _controller.isSwitchingStyle) {
      return;
    }
    final styleEpoch = _controller.styleEpoch;
    try {
      await _controller.clearFolderSnapshot();
      if (!mounted || _controller.styleEpoch != styleEpoch) return;
      _showToast('已清除收藏夹分析');
    } on RecommendStorageException catch (error) {
      if (!mounted || _controller.styleEpoch != styleEpoch) return;
      _showToast(error.userMessage, duration: const Duration(seconds: 4));
    } catch (_) {
      if (!mounted || _controller.styleEpoch != styleEpoch) return;
      _showToast('清除收藏夹分析失败，请重试');
    }
  }

  Future<void> _clearImportedTags() async {
    if (!_controller.isEnabled || _controller.isSwitchingStyle) {
      return;
    }
    final styleEpoch = _controller.styleEpoch;
    try {
      await _controller.clearImportedTags();
      if (!mounted || _controller.styleEpoch != styleEpoch) return;
      _showToast('已清除导入标签');
    } on RecommendStorageException catch (error) {
      if (!mounted || _controller.styleEpoch != styleEpoch) return;
      _showToast(error.userMessage, duration: const Duration(seconds: 4));
    } catch (_) {
      if (!mounted || _controller.styleEpoch != styleEpoch) return;
      _showToast('清除导入标签失败，请重试');
    }
  }

  TagCanonicalizer _currentTagKey() =>
      _controller.snapshot.ranking?.profile.tagKey ?? defaultCanonicalizeTag;

  Future<void> _openPasteImportDialog() async {
    if (!_controller.isEnabled || _controller.isSwitchingStyle) {
      return;
    }
    final styleEpoch = _controller.styleEpoch;
    final styleName = _controller.activeStyleName;
    final parser = widget._importParserForTest ?? parseRecommendTagImport;
    final currentImported = _controller.storedState.importedTags;
    final canonicalizer = _currentTagKey();
    final confirmed = await showDialog<RecommendTagImportPreview>(
      context: context,
      builder: (dialogContext) => _TagPasteImportDialog(
        parser: parser,
        currentImported: currentImported,
        canonicalizer: canonicalizer,
        styleName: styleName,
      ),
    );
    if (confirmed == null || !mounted || !_controller.isEnabled) {
      return;
    }
    if (_controller.styleEpoch != styleEpoch || _controller.isSwitchingStyle) {
      return;
    }
    try {
      await _controller.applyImportedTags(
        orderedTags: confirmed.orderedTags,
        excludedTags: confirmed.excludedTags,
      );
      if (!mounted || _controller.styleEpoch != styleEpoch) return;
      final applied = _controller.storedState.importedTags;
      _showToast(
        '已导入 ${applied.orderedTags.length} 个优先标签、'
        '${applied.excludedTags.length} 个排除标签',
      );
    } on RecommendStorageException catch (error) {
      if (!mounted || _controller.styleEpoch != styleEpoch) return;
      _showToast(error.userMessage, duration: const Duration(seconds: 4));
    } catch (_) {
      if (!mounted || _controller.styleEpoch != styleEpoch) return;
      _showToast('保存导入标签失败，请重试');
    }
  }

  /// Converts the strictly validated native result into a preview using the
  /// same normalization bridge as paste import (canonical dedup, exclusion
  /// priority across all incoming exclusions before caps, uncapped candidates
  /// retained for accurate merge/replace preview reporting).
  RecommendTagImportPreview _normalizeJmPreview(TagImport picked) {
    return buildRecommendTagImportPreview(picked);
  }

  /// Android-only compact entry: picks a jmcomic-next tag preference export
  /// via the native side, previews the strictly validated tags, and applies
  /// them through the SAME explicit confirmation + apply path as paste import.
  ///
  /// Guards: ignores taps while a previous import is in flight (prevents
  /// double-press), while the experiment is disabled, or after dispose.
  Future<void> _openJmImportFlow() async {
    if (_jmImportInProgress ||
        _loading ||
        _controller.isSwitchingStyle ||
        !_controller.isEnabled) {
      return;
    }
    final styleEpoch = _controller.styleEpoch;
    final styleName = _controller.activeStyleName;
    setState(() {
      _jmImportInProgress = true;
    });
    _manageSheetRevision.value++;
    TagImport? picked;
    Object? failure;
    try {
      picked = await _jmImporter.pickPreferences();
    } catch (error) {
      failure = error;
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _jmImportInProgress = false;
    });
    _manageSheetRevision.value++;
    if (!_controller.isEnabled ||
        _controller.isSwitchingStyle ||
        _controller.styleEpoch != styleEpoch) {
      return;
    }
    if (failure != null) {
      _showToast(
        failure is JmPreferenceImportException
            ? failure.userMessage
            : '导入失败，请重试',
        duration: const Duration(seconds: 3),
      );
      return;
    }
    if (picked == null) {
      return; // User canceled in the native picker; stay silent.
    }

    final normalized = _normalizeJmPreview(picked);
    if (normalized.isEmpty) {
      _showToast('导入内容中未发现有效标签', duration: const Duration(seconds: 3));
      return;
    }

    // Reuse the existing preview + explicit merge/replace confirmation flow.
    final currentImported = _controller.storedState.importedTags;
    final canonicalizer = _currentTagKey();
    final confirmed = await showDialog<RecommendTagImportPreview>(
      context: context,
      builder: (dialogContext) => _JmImportConfirmDialog(
        preview: normalized,
        currentImported: currentImported,
        canonicalizer: canonicalizer,
        styleName: styleName,
      ),
    );
    if (confirmed == null || !mounted || !_controller.isEnabled) {
      return;
    }
    if (_controller.styleEpoch != styleEpoch || _controller.isSwitchingStyle) {
      return;
    }
    try {
      await _controller.applyImportedTags(
        orderedTags: confirmed.orderedTags,
        excludedTags: confirmed.excludedTags,
      );
      if (!mounted || _controller.styleEpoch != styleEpoch) return;
      final applied = _controller.storedState.importedTags;
      _showToast(
        '已导入 ${applied.orderedTags.length} 个优先标签、'
        '${applied.excludedTags.length} 个排除标签',
      );
    } on RecommendStorageException catch (error) {
      if (!mounted || _controller.styleEpoch != styleEpoch) return;
      _showToast(error.userMessage, duration: const Duration(seconds: 4));
    } catch (_) {
      if (!mounted || _controller.styleEpoch != styleEpoch) return;
      _showToast('保存导入标签失败，请重试');
    }
  }

  Future<void> _openItem(ShelfItem item) async {
    final testOpener = widget._onOpenItemForTest;
    if (testOpener != null) {
      testOpener(context, item);
      return;
    }
    final hydrated = await _controller.hydrateItemForDetail(item);
    if (!mounted) return;
    if (hydrated.canOpenOfflineDetail && hydrated.download != null) {
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) =>
              DownloadInfoScreen(hydrated.download!.toDownloadDto()),
        ),
      );
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ComicInfoScreen(hydrated.toComicSimple()),
      ),
    );
  }

  void _showToast(
    String message, {
    Duration duration = const Duration(seconds: 2),
  }) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null || !messenger.mounted) {
      return;
    }
    messenger
      ..clearSnackBars()
      ..removeCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(message), duration: duration, persist: false),
      );
  }

  @override
  Widget build(BuildContext context) {
    final snap = _controller.snapshot;
    final enabled = snap.isEnabled;

    return Scaffold(
      appBar: AppBar(
        title: const Text('阅读偏好'),
        actions: [
          if (enabled)
            IconButton(
              key: recommendRefreshButtonKey,
              tooltip: '刷新本地排序',
              icon: const Icon(Icons.refresh),
              onPressed: _loading ? null : _refreshLocal,
            ),
        ],
      ),
      body: SafeArea(child: _buildBody(context, snap)),
    );
  }

  Widget _buildBody(BuildContext context, RecommendViewSnapshot snap) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    if (_loading && !snap.isEnabled && snap.dataset == null) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_loadError != null && !snap.isEnabled) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error_outline, color: colorScheme.error, size: 36),
              const SizedBox(height: 8),
              const Text('加载阅读偏好状态失败'),
              const SizedBox(height: 12),
              FilledButton(onPressed: _initialLoad, child: const Text('重试')),
            ],
          ),
        ),
      );
    }

    if (!snap.isEnabled) {
      return _buildOptInOffView(context, snap);
    }

    return _buildEnabledView(context, snap);
  }

  Widget _buildOptInOffView(BuildContext context, RecommendViewSnapshot snap) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final muted = colorScheme.onSurface.withValues(alpha: 0.72);
    final border = colorScheme.onSurface.withValues(alpha: 0.14);

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
      children: [
        if (snap.storageIssue != null)
          _StorageIssueBanner(
            message: snap.storageIssue!.userMessage,
            onClear: _confirmClearAndDisable,
          ),
        Card(
          key: recommendOptInCardKey,
          margin: EdgeInsets.zero,
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: border),
          ),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SwitchListTile.adaptive(
                  key: recommendEnableSwitchKey,
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    '开启本地阅读偏好',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  subtitle: Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      '默认关闭，开启前不读取本地历史、下载或书架标签',
                      style: theme.textTheme.bodySmall?.copyWith(color: muted),
                    ),
                  ),
                  value: false,
                  onChanged: _loading ? null : (v) => unawaited(_setEnabled(v)),
                ),
                Divider(height: 24, color: border),
                Text(
                  '默认离线排序，不会后台运行；发现检索和收藏夹分析都要在你确认后才联网。\n'
                  '缺少标签的作品不会参与排序，反馈、收藏夹分析和导入标签都可随时清除。',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: muted,
                    height: 1.45,
                  ),
                ),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    FilledButton.icon(
                      key: recommendOptInEnableButtonKey,
                      style: _primaryActionStyle(context),
                      onPressed: _loading
                          ? null
                          : () => unawaited(_setEnabled(true)),
                      icon: const Icon(Icons.auto_awesome_outlined, size: 18),
                      label: const Text('立即开启'),
                    ),
                    if (snap.stored.hasAnyData)
                      TextButton(
                        key: recommendClearDisableButtonKey,
                        style: _actionTextStyle(foreground: colorScheme.error),
                        onPressed: () => unawaited(_confirmClearAndDisable()),
                        child: const Text('清空已存偏好'),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildEnabledView(BuildContext context, RecommendViewSnapshot snap) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final muted = colorScheme.onSurface.withValues(alpha: 0.72);
    final border = colorScheme.onSurface.withValues(alpha: 0.14);
    final isCompact =
        MediaQuery.sizeOf(context).width < 360 ||
        MediaQuery.textScalerOf(context).scale(14) >= 21;
    final ranking = snap.ranking;
    final switchingStyle = _controller.isSwitchingStyle;
    final styleLocked = _loading || switchingStyle;

    final discoveryButton = FilledButton.icon(
      key: recommendDiscoveryButtonKey,
      style: _primaryActionStyle(context),
      onPressed: styleLocked ? null : _openDiscoveryScreen,
      icon: isCompact ? null : const Icon(Icons.explore_outlined, size: 18),
      label: const Text('个性发现'),
    );
    final insightsButton = FilledButton.tonalIcon(
      key: recommendInsightsButtonKey,
      style: _prominentTonalStyle(context),
      onPressed: styleLocked ? null : _openPreferenceInsightsScreen,
      icon: isCompact ? null : const Icon(Icons.analytics_outlined, size: 18),
      label: const Text('偏好分析'),
    );

    final cardMargin = EdgeInsets.only(bottom: isCompact ? 10 : 12);
    final cardShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(14),
      side: BorderSide(color: border),
    );

    final headerWidgets = <Widget>[
      if (snap.storageIssue != null)
        _StorageIssueBanner(
          message: snap.storageIssue!.userMessage,
          onClear: _confirmClearAndDisable,
        ),
      Card(
        margin: cardMargin,
        elevation: 0,
        shape: cardShape,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            isCompact ? 10 : 12,
            isCompact ? 8 : 10,
            isCompact ? 10 : 12,
            isCompact ? 8 : 10,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: _buildCompactStyleDropdown(
                      context,
                      theme,
                      muted,
                      border,
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    key: recommendManageSheetButtonKey,
                    style: OutlinedButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 10,
                      ),
                    ),
                    onPressed: styleLocked
                        ? null
                        : () => _openManageSheet(context),
                    icon: const Icon(Icons.tune, size: 16),
                    label: const Text('管理与导入'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              isCompact
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        discoveryButton,
                        const SizedBox(height: 6),
                        insightsButton,
                      ],
                    )
                  : Row(
                      children: [
                        Expanded(child: discoveryButton),
                        const SizedBox(width: 8),
                        Expanded(child: insightsButton),
                      ],
                    ),
            ],
          ),
        ),
      ),
      if (_controller.folderAnalysisTask != null)
        Padding(
          padding: cardMargin,
          child: _FolderAnalysisTaskCard(
            task: _controller.folderAnalysisTask!,
            isRunning: _controller.isFolderAnalysisRunning,
            isAwaitingConfirmation:
                _controller.isFolderAnalysisAwaitingConfirmation,
            persistenceIssue: _controller.folderAnalysisPersistenceIssue,
            onCancel: () => unawaited(_controller.cancelFolderAnalysisTask()),
            onResume: () => unawaited(_controller.resumeFolderAnalysisTask()),
            onDismiss: () => unawaited(_controller.dismissFolderAnalysisTask()),
            onConfirmLargeTags: () => _controller.respondToLargeTagLookup(true),
            onSkipLargeTags: () => _controller.respondToLargeTagLookup(false),
          ),
        ),
      if (snap.rankedItems.isEmpty)
        Card(
          key: recommendEmptyListKey,
          margin: EdgeInsets.zero,
          elevation: 0,
          shape: cardShape,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              (ranking != null && ranking.excludedCount > 0)
                  ? '本地已带标签作品均被排除标签过滤（共过滤 ${ranking.excludedCount} 本）。'
                  : '暂无已带标签的本地作品。可在「我的清单」→「标签整理」添加自定义标签，或使用已下载且含站点标签的作品。',
              style: theme.textTheme.bodySmall?.copyWith(color: muted),
            ),
          ),
        ),
    ];

    final rankedCount = snap.rankedItems.length;
    return ListView.builder(
      key: recommendRankedListKey,
      padding: EdgeInsets.fromLTRB(
        isCompact ? 12 : 16,
        isCompact ? 10 : 12,
        isCompact ? 12 : 16,
        24,
      ),
      itemCount: headerWidgets.length + rankedCount,
      itemBuilder: (context, index) {
        if (index < headerWidgets.length) {
          return headerWidgets[index];
        }
        final rankIdx = index - headerWidgets.length;
        final entry = snap.rankedItems[rankIdx];
        return _RankedWorkCard(
          rankIndex: rankIdx + 1,
          entry: entry,
          onOpen: () => unawaited(_openItem(entry.localWork.shelfItem)),
          onVote: (vote) => unawaited(
            toggleRecommendFeedbackWithUndo(
              context,
              workId: entry.workId,
              targetVote: vote,
              tags: entry.localWork.tags,
              controller: _controller,
            ),
          ),
        );
      },
    );
  }

  Widget _buildCompactStyleDropdown(
    BuildContext context,
    ThemeData theme,
    Color muted,
    Color border,
  ) {
    final controller = _controller;
    final styleNames = controller.styleNames;
    final activeStyleId = controller.activeStyleId;
    final switching = controller.isSwitchingStyle;
    final locked = switching || _loading;
    final entries = styleNames.entries.toList(growable: false);
    final selectedId = styleNames.containsKey(activeStyleId)
        ? activeStyleId
        : styleNames.containsKey(_defaultStyleId)
        ? _defaultStyleId
        : (entries.isNotEmpty ? entries.first.key : _defaultStyleId);
    final colorScheme = theme.colorScheme;
    final dropdownItems = entries.isEmpty
        ? <DropdownMenuItem<String>>[
            const DropdownMenuItem<String>(
              value: _defaultStyleId,
              child: Text('综合'),
            ),
          ]
        : <DropdownMenuItem<String>>[
            for (final entry in entries)
              DropdownMenuItem<String>(
                key: Key('RECOMMEND_STYLE_OPTION_${entry.key}'),
                value: entry.key,
                child: Text(
                  entry.value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ];

    return Row(
      key: recommendStylePickerKey,
      children: [
        Expanded(
          child: Container(
            constraints: const BoxConstraints(minHeight: 40),
            decoration: BoxDecoration(
              color: colorScheme.onSurface.withValues(alpha: 0.04),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: border),
            ),
            alignment: Alignment.centerLeft,
            child: DropdownButtonHideUnderline(
              child: DropdownButton<String>(
                key: recommendStyleDropdownKey,
                isExpanded: true,
                isDense: true,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                value: selectedId,
                iconSize: 20,
                borderRadius: BorderRadius.circular(10),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colorScheme.onSurface,
                  fontWeight: FontWeight.w600,
                ),
                items: dropdownItems,
                onChanged: locked
                    ? null
                    : (id) {
                        if (id == null || id == activeStyleId) {
                          return;
                        }
                        unawaited(_switchStyle(id));
                      },
              ),
            ),
          ),
        ),
        if (switching)
          const Padding(
            padding: EdgeInsets.only(left: 8),
            child: SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ),
      ],
    );
  }

  void _openManageSheet(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => AnimatedBuilder(
        animation: Listenable.merge(<Listenable>[
          _controller,
          _manageSheetRevision,
        ]),
        builder: (sheetContext, _) {
          final snap = _controller.snapshot;
          final theme = Theme.of(sheetContext);
          final colorScheme = theme.colorScheme;
          final muted = colorScheme.onSurface.withValues(alpha: 0.72);
          final border = colorScheme.onSurface.withValues(alpha: 0.14);
          final isCompact =
              MediaQuery.sizeOf(sheetContext).width < 360 ||
              MediaQuery.textScalerOf(sheetContext).scale(14) >= 21;
          final dataset = snap.dataset ?? RecommendLocalDataset.empty;
          final ranking = snap.ranking;
          final folder = snap.stored.folderSnapshot;
          final imported = snap.stored.importedTags;
          final switchingStyle = _controller.isSwitchingStyle;
          final styleLocked = _loading || switchingStyle;
          final isCustomStyle = _controller.activeStyleId != _defaultStyleId;
          final cardShape = RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: border),
          );
          final folderAnalysisButton = SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              key: recommendOfficialFolderButtonKey,
              style: _folderActionStyle(sheetContext),
              onPressed: styleLocked
                  ? null
                  : () {
                      Navigator.of(sheetContext).pop();
                      unawaited(_openOfficialFolderDialog());
                    },
              icon: isCompact
                  ? null
                  : const Icon(Icons.folder_outlined, size: 18),
              label: const Text('选择收藏夹'),
            ),
          );
          final importButtons = <Widget>[
            if (_jmImporter.isAvailable)
              TextButton.icon(
                key: recommendJmImportButtonKey,
                style: _actionTextStyle(),
                onPressed: (_jmImportInProgress || styleLocked)
                    ? null
                    : _openJmImportFlow,
                icon: _jmImportInProgress
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : isCompact
                    ? null
                    : const Icon(Icons.download_outlined, size: 18),
                label: Text(_jmImportInProgress ? '导入中…' : '从其他应用导入标签'),
              ),
            TextButton.icon(
              key: recommendPasteImportButtonKey,
              style: _actionTextStyle(),
              onPressed: styleLocked
                  ? null
                  : () {
                      Navigator.of(sheetContext).pop();
                      unawaited(_openPasteImportDialog());
                    },
              icon: isCompact
                  ? null
                  : const Icon(Icons.content_paste_outlined, size: 18),
              label: const Text('粘贴标签'),
            ),
          ];

          return SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.85,
              ),
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      '管理与导入',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 8),
                    SwitchListTile.adaptive(
                      key: recommendEnableSwitchKey,
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        '本地阅读偏好',
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      subtitle: Text(
                        '默认离线排序 · 联网前会确认',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: muted,
                        ),
                      ),
                      value: snap.isEnabled,
                      onChanged: _loading
                          ? null
                          : (v) {
                              if (!v) {
                                Navigator.of(sheetContext).pop();
                              }
                              unawaited(_setEnabled(v));
                            },
                    ),
                    Wrap(
                      spacing: 4,
                      runSpacing: 0,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        TextButton(
                          key: recommendStyleCreateButtonKey,
                          style: _actionTextStyle(),
                          onPressed: styleLocked
                              ? null
                              : () {
                                  Navigator.of(sheetContext).pop();
                                  unawaited(_openCreateStyleDialog());
                                },
                          child: const Text('新建风格'),
                        ),
                        if (isCustomStyle) ...[
                          TextButton(
                            key: recommendStyleRenameButtonKey,
                            style: _actionTextStyle(foreground: muted),
                            onPressed: styleLocked
                                ? null
                                : () {
                                    Navigator.of(sheetContext).pop();
                                    unawaited(_openRenameStyleDialog());
                                  },
                            child: const Text('重命名风格'),
                          ),
                          TextButton(
                            key: recommendStyleDeleteButtonKey,
                            style: _actionTextStyle(
                              foreground: colorScheme.error,
                            ),
                            onPressed: styleLocked
                                ? null
                                : () {
                                    Navigator.of(sheetContext).pop();
                                    unawaited(_confirmDeleteStyle());
                                  },
                            child: const Text('删除风格'),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 8),
                    Card(
                      key: recommendSummaryCardKey,
                      margin: const EdgeInsets.only(bottom: 10),
                      elevation: 0,
                      shape: cardShape,
                      child: Padding(
                        padding: EdgeInsets.all(isCompact ? 12 : 14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '收藏夹分析',
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 4),
                            if (folder == null)
                              Text(
                                '选择收藏夹后开始分析',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: muted,
                                ),
                              )
                            else
                              SizedBox(
                                key: recommendFolderSnapshotCardKey,
                                width: double.infinity,
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      !folder.wholeFolder
                                          ? '部分分析'
                                          : folder.maxBooks != null
                                          ? '限量分析 · 最近 ${folder.totalFetchedCount} 本'
                                          : '已完成分析',
                                      style: theme.textTheme.labelSmall
                                          ?.copyWith(color: muted),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      folder.wholeFolder &&
                                              folder.maxBooks == null
                                          ? '${ccConvert(folder.folderName)} · 共 ${folder.maxPage} 页'
                                          : folder.wholeFolder
                                          ? '${ccConvert(folder.folderName)} · 最近 ${folder.totalFetchedCount} 本'
                                          : '${ccConvert(folder.folderName)} · '
                                                '第 ${folder.fetchedPages}/${folder.maxPage} 页',
                                      style: theme.textTheme.bodySmall
                                          ?.copyWith(
                                            fontWeight: FontWeight.w600,
                                          ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      folder.wholeFolder &&
                                              folder.totalFetchedCount == 0
                                          ? '收藏夹为空'
                                          : folder.wholeFolder &&
                                                folder.fetchedTags.isNotEmpty
                                          ? '已分析 ${snap.activeFolderMatchedCount} 本 · '
                                                '补充标签 ${folder.fetchedTags.length} 本 · '
                                                '缺标签 ${snap.totalFolderMissingTagCount} 本'
                                          : '已分析 ${snap.activeFolderMatchedCount} 本 · '
                                                '缺标签 ${snap.totalFolderMissingTagCount} 本',
                                      style: theme.textTheme.bodySmall
                                          ?.copyWith(color: muted),
                                    ),
                                    const SizedBox(height: 4),
                                    Wrap(
                                      spacing: 8,
                                      runSpacing: 4,
                                      children: [
                                        if (!folder.wholeFolder &&
                                            folder.hasMorePages)
                                          TextButton(
                                            key:
                                                recommendFolderNextPageButtonKey,
                                            style: _actionTextStyle(),
                                            onPressed:
                                                (_busyFolderPage || styleLocked)
                                                ? null
                                                : () => unawaited(
                                                    _fetchNextFolderPage(
                                                      folder,
                                                    ),
                                                  ),
                                            child: Text(
                                              _busyFolderPage
                                                  ? '读取中…'
                                                  : isCompact
                                                  ? '下一页'
                                                  : '读取下一页（${folder.fetchedPages + 1}/${folder.maxPage}）',
                                            ),
                                          ),
                                        TextButton(
                                          key: recommendFolderClearButtonKey,
                                          style: _actionTextStyle(
                                            foreground: muted,
                                          ),
                                          onPressed: styleLocked
                                              ? null
                                              : () => unawaited(
                                                  _clearFolderSnapshot(),
                                                ),
                                          child: const Text('清除分析'),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            const SizedBox(height: 10),
                            folderAnalysisButton,
                            Divider(height: 20, color: border),
                            Wrap(
                              spacing: 8,
                              runSpacing: 6,
                              children: [
                                _StatPill(
                                  label: '已标注 ${dataset.taggedWorks.length}',
                                ),
                                _StatPill(
                                  label: '历史 ${dataset.taggedHistoryCount}',
                                ),
                                _StatPill(
                                  label: '反馈 ${snap.stored.feedback.length}',
                                ),
                                if (ranking != null &&
                                    ranking.excludedCount > 0)
                                  _StatPill(
                                    label: '排除 ${ranking.excludedCount}',
                                  ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Text(
                              '未标注本地作品：${dataset.untaggedLocalCount} 条'
                              '（其中历史 ${dataset.untaggedHistoryCount} 条），不参与排序',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: muted,
                              ),
                            ),
                            if (imported.isNotEmpty) ...[
                              Divider(height: 20, color: border),
                              SizedBox(
                                key: recommendImportedTagsCardKey,
                                width: double.infinity,
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      '导入标签',
                                      style: theme.textTheme.labelSmall
                                          ?.copyWith(color: muted),
                                    ),
                                    const SizedBox(height: 4),
                                    if (imported.orderedTags.isNotEmpty)
                                      Text(
                                        '导入优先标签：${imported.orderedTags.take(8).join('、')}'
                                        '${imported.orderedTags.length > 8 ? ' 等${imported.orderedTags.length}项' : ''}',
                                        style: theme.textTheme.bodySmall,
                                      ),
                                    if (imported.excludedTags.isNotEmpty) ...[
                                      const SizedBox(height: 2),
                                      Text(
                                        '导入排除标签：${imported.excludedTags.take(8).join('、')}'
                                        '${imported.excludedTags.length > 8 ? ' 等${imported.excludedTags.length}项' : ''}',
                                        style: theme.textTheme.bodySmall
                                            ?.copyWith(
                                              color: colorScheme.error,
                                            ),
                                      ),
                                    ],
                                    const SizedBox(height: 4),
                                    TextButton(
                                      key: recommendImportClearButtonKey,
                                      style: _actionTextStyle(
                                        foreground: muted,
                                      ),
                                      onPressed: styleLocked
                                          ? null
                                          : () =>
                                                unawaited(_clearImportedTags()),
                                      child: const Text('清除导入标签'),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                    Card(
                      margin: const EdgeInsets.only(bottom: 10),
                      elevation: 0,
                      color: colorScheme.onSurface.withValues(alpha: 0.03),
                      shape: cardShape,
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(
                          isCompact ? 12 : 14,
                          10,
                          isCompact ? 12 : 14,
                          8,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '导入与分享',
                              style: theme.textTheme.labelLarge?.copyWith(
                                color: muted,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Wrap(
                              spacing: 8,
                              runSpacing: 4,
                              children: importButtons,
                            ),
                            Divider(height: 12, color: border),
                            _buildShareActions(
                              sheetContext,
                              snap,
                              isCompact: isCompact,
                              locked: styleLocked,
                            ),
                          ],
                        ),
                      ),
                    ),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        key: recommendClearDisableButtonKey,
                        style: _actionTextStyle(foreground: colorScheme.error),
                        onPressed: styleLocked
                            ? null
                            : () {
                                Navigator.of(sheetContext).pop();
                                unawaited(_confirmClearAndDisable());
                              },
                        icon: isCompact
                            ? null
                            : const Icon(Icons.delete_outline, size: 18),
                        label: const Text('清空并关闭'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildShareActions(
    BuildContext context,
    RecommendViewSnapshot snap, {
    required bool isCompact,
    required bool locked,
  }) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurface.withValues(alpha: 0.72);
    final hasItems = snap.rankedItems.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 0,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            TextButton(
              key: recommendShareCopyButtonKey,
              style: _shareActionTextStyle(),
              onPressed: (!hasItems || locked)
                  ? null
                  : () => unawaited(
                      copyReadingList(context, _currentSharedWorks(snap)),
                    ),
              child: const Text('复制分享'),
            ),
            TextButton(
              key: recommendShareImportButtonKey,
              style: _shareActionTextStyle(),
              onPressed: () =>
                  unawaited(openReadingLists(context, showImport: true)),
              child: const Text('导入分享'),
            ),
          ],
        ),
        Text(
          '复制当前风格排序（仅编号与标题），不含偏好数据；导入需手动粘贴',
          style: theme.textTheme.labelSmall?.copyWith(color: muted),
        ),
      ],
    );
  }

  ButtonStyle _primaryActionStyle(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return FilledButton.styleFrom(
      visualDensity: VisualDensity.standard,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      minimumSize: const Size(48, 48),
      tapTargetSize: MaterialTapTargetSize.padded,
      elevation: 0,
      backgroundColor: cs.primary,
      foregroundColor: cs.onPrimary,
      disabledBackgroundColor: cs.onSurface.withValues(alpha: 0.12),
      disabledForegroundColor: cs.onSurface.withValues(alpha: 0.38),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    );
  }

  ButtonStyle _prominentTonalStyle(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return FilledButton.styleFrom(
      visualDensity: VisualDensity.standard,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      minimumSize: const Size(48, 48),
      tapTargetSize: MaterialTapTargetSize.padded,
      elevation: 0,
      backgroundColor: cs.onSurface.withValues(alpha: 0.08),
      foregroundColor: cs.onSurface,
      disabledBackgroundColor: cs.onSurface.withValues(alpha: 0.04),
      disabledForegroundColor: cs.onSurface.withValues(alpha: 0.38),
      side: BorderSide(color: cs.onSurface.withValues(alpha: 0.16)),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    );
  }

  ButtonStyle _folderActionStyle(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return OutlinedButton.styleFrom(
      visualDensity: VisualDensity.standard,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      minimumSize: const Size(48, 48),
      tapTargetSize: MaterialTapTargetSize.padded,
      foregroundColor: cs.onSurface,
      disabledForegroundColor: cs.onSurface.withValues(alpha: 0.38),
      side: BorderSide(color: cs.onSurface.withValues(alpha: 0.24)),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    );
  }

  ButtonStyle _actionTextStyle({Color? foreground}) {
    return TextButton.styleFrom(
      visualDensity: VisualDensity.standard,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      minimumSize: const Size(48, 48),
      tapTargetSize: MaterialTapTargetSize.padded,
      foregroundColor: foreground,
    );
  }

  ButtonStyle _shareActionTextStyle() {
    return TextButton.styleFrom(
      visualDensity: VisualDensity.standard,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      minimumSize: const Size(48, 48),
      tapTargetSize: MaterialTapTargetSize.padded,
    );
  }
}

class _StyleNameDialog extends StatefulWidget {
  final String title;
  final String confirmLabel;
  final String initialName;
  final Set<String> existingNames;

  const _StyleNameDialog({
    required this.title,
    required this.confirmLabel,
    required this.initialName,
    required this.existingNames,
  });

  @override
  State<_StyleNameDialog> createState() => _StyleNameDialogState();
}

class _StyleNameDialogState extends State<_StyleNameDialog> {
  late final TextEditingController _nameController;
  String? _error;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: widget.initialName);
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  static bool _hasControlChar(String value) {
    for (final rune in value.runes) {
      if (rune < 0x20 || rune == 0x7F) {
        return true;
      }
    }
    return false;
  }

  void _submit() {
    final raw = _nameController.text;
    if (_hasControlChar(raw)) {
      setState(() {
        _error = '风格名称不能包含控制字符';
      });
      return;
    }
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      setState(() {
        _error = '风格名称不能为空';
      });
      return;
    }
    if (trimmed.runes.length > _maxStyleNameCodePoints) {
      setState(() {
        _error = '风格名称不能超过 $_maxStyleNameCodePoints 个字';
      });
      return;
    }
    final folded = trimmed.toLowerCase();
    final duplicate = widget.existingNames.any(
      (name) => name.trim().toLowerCase() == folded,
    );
    if (duplicate) {
      setState(() {
        _error = '风格名称已存在';
      });
      return;
    }
    Navigator.of(context).pop(trimmed);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return AlertDialog(
      shape: _preferenceDialogShape,
      backgroundColor: Theme.of(context).colorScheme.surface,
      elevation: 6,
      title: Text(widget.title),
      content: SizedBox(
        width: double.maxFinite,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              key: recommendStyleNameFieldKey,
              controller: _nameController,
              autofocus: true,
              maxLines: 1,
              textInputAction: TextInputAction.done,
              decoration: InputDecoration(
                labelText: '风格名称',
                hintText: '最多 $_maxStyleNameCodePoints 个字',
                border: const OutlineInputBorder(),
                isDense: true,
                errorText: _error,
              ),
              onChanged: (_) {
                if (_error != null) {
                  setState(() {
                    _error = null;
                  });
                }
              },
              onSubmitted: (_) => _submit(),
            ),
            const SizedBox(height: 8),
            Text(
              '每个风格独立保存喜欢/不喜欢反馈、收藏夹分析结果与导入标签，互不影响。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: cs.onSurface.withValues(alpha: 0.72),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          key: recommendStyleNameConfirmKey,
          onPressed: _submit,
          child: Text(widget.confirmLabel),
        ),
      ],
    );
  }
}

class _StatPill extends StatelessWidget {
  final String label;

  const _StatPill({required this.label});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: cs.onSurface.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: cs.onSurface.withValues(alpha: 0.12)),
      ),
      child: Text(
        label,
        style: theme.textTheme.labelMedium?.copyWith(color: cs.onSurface),
      ),
    );
  }
}

class _StorageIssueBanner extends StatelessWidget {
  final String message;
  final VoidCallback onClear;

  const _StorageIssueBanner({required this.message, required this.onClear});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Card(
      key: recommendStorageIssueBannerKey,
      margin: const EdgeInsets.only(bottom: 12),
      elevation: 0,
      color: cs.error.withValues(alpha: 0.08),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: cs.error.withValues(alpha: 0.24)),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(message, style: Theme.of(context).textTheme.bodySmall),
            const SizedBox(height: 2),
            TextButton(
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.standard,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                minimumSize: const Size(48, 48),
                tapTargetSize: MaterialTapTargetSize.padded,
                foregroundColor: cs.error,
              ),
              onPressed: onClear,
              child: const Text('清空并重置'),
            ),
          ],
        ),
      ),
    );
  }
}

class _RankedWorkCard extends StatelessWidget {
  final int rankIndex;
  final RecommendRankedEntry entry;
  final VoidCallback onOpen;
  final void Function(TagFeedbackVote vote) onVote;

  const _RankedWorkCard({
    required this.rankIndex,
    required this.entry,
    required this.onOpen,
    required this.onVote,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final muted = cs.onSurface.withValues(alpha: 0.72);
    final border = cs.onSurface.withValues(alpha: 0.14);
    final liked = entry.activeVote == TagFeedbackVote.like;
    final disliked = entry.activeVote == TagFeedbackVote.dislike;
    final tagsPreview = entry.localWork.tags.take(4).join(' · ');

    return Card(
      key: Key('RECOMMEND_ITEM_${entry.workId}'),
      margin: const EdgeInsets.only(bottom: 10),
      elevation: 0,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: border),
      ),
      child: InkWell(
        onTap: onOpen,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: cs.onSurface.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      '#$rankIndex',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: cs.onSurface,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: CcText(
                      entry.localWork.displayTitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
              if (tagsPreview.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  tagsPreview,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(color: muted),
                ),
              ],
              const SizedBox(height: 4),
              Text(
                entry.chineseExplanation,
                key: Key('RECOMMEND_EXPLAIN_${entry.workId}'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: entry.ranked.score > 0
                      ? cs.primary
                      : entry.ranked.score < 0
                      ? cs.error
                      : muted,
                ),
              ),
              const SizedBox(height: 4),
              Wrap(
                spacing: 8,
                runSpacing: 0,
                children: [
                  TextButton.icon(
                    key: Key('RECOMMEND_LIKE_${entry.workId}'),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.standard,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      minimumSize: const Size(48, 48),
                      tapTargetSize: MaterialTapTargetSize.padded,
                      foregroundColor: liked ? cs.primary : muted,
                      backgroundColor: liked
                          ? cs.primary.withValues(alpha: 0.10)
                          : Colors.transparent,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    onPressed: () => onVote(TagFeedbackVote.like),
                    icon: Icon(
                      liked ? Icons.thumb_up_alt : Icons.thumb_up_alt_outlined,
                      size: 16,
                    ),
                    label: Text(liked ? '已喜欢' : '喜欢'),
                  ),
                  TextButton.icon(
                    key: Key('RECOMMEND_DISLIKE_${entry.workId}'),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.standard,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      minimumSize: const Size(48, 48),
                      tapTargetSize: MaterialTapTargetSize.padded,
                      foregroundColor: disliked ? cs.error : muted,
                      backgroundColor: disliked
                          ? cs.error.withValues(alpha: 0.10)
                          : Colors.transparent,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    onPressed: () => onVote(TagFeedbackVote.dislike),
                    icon: Icon(
                      disliked
                          ? Icons.thumb_down_alt
                          : Icons.thumb_down_alt_outlined,
                      size: 16,
                    ),
                    label: Text(disliked ? '已不喜欢' : '不喜欢'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

String _safeFolderErrorMessage(Object error) {
  if (error is RecommendFolderNotLoggedInException ||
      error is RecommendFolderSessionChangedException) {
    return '$error';
  }
  if (error is RecommendStorageException) {
    return error.userMessage;
  }
  if (error is StateError) {
    final message = error.message;
    if (message.contains('maxWholeFolderWorks') || message.contains('安全上限')) {
      return '收藏夹作品数量超过上限（$maxWholeFolderWorks），未保存不完整结果';
    }
    if (message.contains('正在清除收藏夹快照')) {
      return '正在清除收藏夹分析，请稍候重试';
    }
    if (message.contains('风格')) {
      return '偏好风格已切换，已中止本次操作';
    }
    if (message.contains('开启')) {
      return '请先开启本地阅读偏好';
    }
  }
  if (error is FormatException) {
    final message = error.message;
    if (message.contains('异常空页')) {
      return '收藏夹返回异常空页，已停止读取';
    }
    if (message.contains('重复页')) {
      return '收藏夹出现重复页，已停止读取';
    }
    if (message.contains('安全上限')) {
      return '收藏夹页数超过上限，已停止读取';
    }
    if (message.contains('页码与请求不一致')) {
      return '收藏夹返回页码与请求不一致，已中止扫描';
    }
    if (message.contains('最大页数小于当前页码')) {
      return '收藏夹分页信息异常，已停止读取';
    }
    if (message.contains('不包含有效作品')) {
      return '收藏夹页面不包含有效作品，已中止扫描';
    }
    if (message.contains('分页元数据无效')) {
      return '收藏夹分页信息无效，已停止读取';
    }
  }
  return '请稍后重试';
}

enum _OfficialFolderCaptureMode {
  wholeFolder,
  latestWorks,
  singlePage,
  batchUpTo5,
}

typedef _OfficialFolderCapturePlan = ({
  int startPage,
  int plannedEndPage,
  int batchEndPage,
  int? knownMaxPage,
  bool appendToExisting,
});

String _formatTaskTimestamp(int epochMs) {
  if (epochMs <= 0) return '未知';
  final dt = DateTime.fromMillisecondsSinceEpoch(epochMs);
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(dt.month)}-${two(dt.day)} ${two(dt.hour)}:${two(dt.minute)}:${two(dt.second)}';
}

class _FolderAnalysisTaskCard extends StatelessWidget {
  final FolderAnalysisTaskState task;
  final bool isRunning;
  final bool isAwaitingConfirmation;
  final String? persistenceIssue;
  final VoidCallback onCancel;
  final VoidCallback onResume;
  final VoidCallback onDismiss;
  final VoidCallback onConfirmLargeTags;
  final VoidCallback onSkipLargeTags;

  const _FolderAnalysisTaskCard({
    required this.task,
    required this.isRunning,
    required this.isAwaitingConfirmation,
    required this.persistenceIssue,
    required this.onCancel,
    required this.onResume,
    required this.onDismiss,
    required this.onConfirmLargeTags,
    required this.onSkipLargeTags,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final folderLabel = task.folderId == 0
        ? '整个书架'
        : ccConvert(task.folderName);
    final isInterrupted = task.isUnfinished && !isRunning;
    final isFailed = task.stage == FolderAnalysisStage.failed;
    final isCancelled = task.stage == FolderAnalysisStage.cancelled;
    final isCompleted = task.stage == FolderAnalysisStage.completed;
    final hasRateLimitNotice =
        isRunning &&
        !isAwaitingConfirmation &&
        task.failureKind == FolderAnalysisFailureKind.none &&
        task.failureReason.isNotEmpty;

    final (Color accent, String title) = switch (task.stage) {
      FolderAnalysisStage.completed => (cs.primary, '异步分析已完成'),
      FolderAnalysisStage.cancelled => (cs.onSurfaceVariant, '异步分析已取消'),
      FolderAnalysisStage.failed => switch (task.failureKind) {
        FolderAnalysisFailureKind.loginExpired => (cs.error, '登录已失效'),
        FolderAnalysisFailureKind.network => (cs.error, '网络错误'),
        _ => (cs.error, '不可恢复错误'),
      },
      FolderAnalysisStage.awaitingLargeTagConfirmation => (
        cs.tertiary,
        '等待确认补充官网标签',
      ),
      _ when isInterrupted => (cs.tertiary, '发现未完成分析任务'),
      _ => (cs.primary, '正在异步分析：${task.stageLabel}'),
    };

    final double? ratio = task.totalCount > 0 && task.isActive
        ? (task.completedCount.clamp(0, task.totalCount)) / task.totalCount
        : null;

    final progressText = isCompleted
        ? '已分析 ${task.matchedTaggedCount} 本'
              '${task.fetchedTagCount > 0 ? '（含补充标签 ${task.fetchedTagCount} 本）' : ''}'
              ' · 缺标签 ${task.missingTagCount} 本'
        : task.stage == FolderAnalysisStage.awaitingLargeTagConfirmation
        ? '发现 ${task.tagsTotal} 本作品缺少标签，确认后将继续补充官网标签（不加载图片）。'
        : task.stage == FolderAnalysisStage.fetchingTags ||
              (task.tagsTotal > 0 && task.tagsDone > 0)
        ? '已补充 ${task.tagsDone}/${task.tagsTotal} 本'
        : task.pagesDone > 0
        ? '已完成 ${task.pagesDone}${task.maxPage > 0 ? '/${task.maxPage}' : ''} 页'
        : '已完成 ${task.completedCount} 项';

    return Container(
      key: recommendFolderTaskCardKey,
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: accent.withValues(alpha: 0.28)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (isRunning && !isAwaitingConfirmation) ...[
                SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: accent,
                  ),
                ),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: Text(
                  '$title · $folderLabel',
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: accent,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '$progressText · 更新于 ${_formatTaskTimestamp(task.updatedAtMs)}',
            style: theme.textTheme.labelSmall?.copyWith(
              color: cs.onSurface.withValues(alpha: 0.78),
            ),
          ),
          if (persistenceIssue != null && persistenceIssue!.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              persistenceIssue!,
              style: theme.textTheme.bodySmall?.copyWith(color: cs.error),
            ),
          ],
          if (isRunning && !isAwaitingConfirmation) ...[
            const SizedBox(height: 6),
            LinearProgressIndicator(value: ratio),
            if (hasRateLimitNotice) ...[
              const SizedBox(height: 6),
              Container(
                key: recommendFolderTaskRateLimitNoticeKey,
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: cs.tertiary.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: cs.tertiary.withValues(alpha: 0.28),
                  ),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 1),
                      child: Icon(Icons.schedule, size: 16, color: cs.tertiary),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        task.failureReason,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: cs.tertiary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 4),
            Text(
              '可离开当前页面，进度已本地保存；非系统级后台常驻，应用被系统结束时可在下次打开后继续。',
              style: theme.textTheme.labelSmall?.copyWith(
                color: cs.onSurface.withValues(alpha: 0.68),
              ),
            ),
          ],
          if (isFailed && task.failureReason.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              task.failureReason,
              style: theme.textTheme.bodySmall?.copyWith(color: cs.error),
            ),
          ],
          if (isCancelled && task.failureReason.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              '${task.failureReason}，已完成部分标签仍缓存在本地检查点。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: cs.onSurface.withValues(alpha: 0.76),
              ),
            ),
          ],
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              if (isAwaitingConfirmation) ...[
                FilledButton.tonal(
                  key: recommendFolderTaskConfirmTagsKey,
                  onPressed: onConfirmLargeTags,
                  child: const Text('继续补充标签'),
                ),
                TextButton(
                  key: recommendFolderTaskSkipTagsKey,
                  onPressed: onSkipLargeTags,
                  child: const Text('仅用已有标签'),
                ),
                TextButton(
                  key: recommendFolderTaskCancelKey,
                  onPressed: onCancel,
                  child: const Text('取消任务'),
                ),
              ] else if (isRunning) ...[
                TextButton(
                  key: recommendFolderTaskCancelKey,
                  onPressed: onCancel,
                  child: const Text('取消任务'),
                ),
              ] else if (isInterrupted) ...[
                FilledButton.tonal(
                  key: recommendFolderTaskResumeKey,
                  onPressed: onResume,
                  child: const Text('继续分析'),
                ),
                TextButton(
                  key: recommendFolderTaskDismissKey,
                  onPressed: onDismiss,
                  child: const Text('放弃'),
                ),
              ] else if (isFailed || isCancelled) ...[
                FilledButton.tonal(
                  key: recommendFolderTaskRetryKey,
                  onPressed: onResume,
                  child: const Text('重试 / 继续'),
                ),
                TextButton(
                  key: recommendFolderTaskDismissKey,
                  onPressed: onDismiss,
                  child: const Text('知道了'),
                ),
              ] else if (isCompleted) ...[
                TextButton(
                  key: recommendFolderTaskDismissKey,
                  onPressed: onDismiss,
                  child: const Text('知道了'),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

/// Two-step explicit official folder selection -> confirmation -> read-only
/// local snapshot dialog. Defaults to whole-folder analysis (page 1 through
/// actual last page) with per-work public tag enrichment enabled by default.
/// Also retains quick single-page and up-to-5-page batch options.
/// Never preselects a folder and never modifies online account state.
class _OfficialFolderSnapshotDialog extends StatefulWidget {
  final TagRecommendController controller;
  final int styleEpoch;
  final String styleName;

  const _OfficialFolderSnapshotDialog({
    required this.controller,
    required this.styleEpoch,
    required this.styleName,
  });

  @override
  State<_OfficialFolderSnapshotDialog> createState() =>
      _OfficialFolderSnapshotDialogState();
}

class _OfficialFolderSnapshotDialogState
    extends State<_OfficialFolderSnapshotDialog> {
  bool _loadingFolders = true;
  Object? _error;
  List<FavoritesPartitionDto> _folders = const <FavoritesPartitionDto>[];
  FavoritesPartitionDto? _selected;
  bool _confirmStep = false;
  bool _capturing = false;
  _OfficialFolderCaptureMode _captureMode =
      _OfficialFolderCaptureMode.wholeFolder;
  bool _fetchMissingTags = true;
  String? _countError;
  final TextEditingController _latestCountController = TextEditingController(
    text: '50',
  );
  bool _continueFromNextPage = false;
  bool _cancelRequested = false;
  int? _progressCurrentPage;
  int? _progressMaxPage;
  int? _tagProgressDone;
  int? _tagProgressTotal;
  int? _activeStartPage;
  int? _activePlannedEndPage;
  late final int _styleEpoch;

  bool get _styleStillCurrent =>
      mounted &&
      widget.controller.isEnabled &&
      widget.controller.styleEpoch == _styleEpoch;

  bool get _isWholeCapture =>
      _captureMode == _OfficialFolderCaptureMode.wholeFolder ||
      _captureMode == _OfficialFolderCaptureMode.latestWorks;

  bool get _isLatestCapture =>
      _captureMode == _OfficialFolderCaptureMode.latestWorks;

  @override
  void initState() {
    super.initState();
    _styleEpoch = widget.styleEpoch;
    widget.controller.addListener(_onControllerChanged);
    unawaited(_loadFolders());
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    _latestCountController.dispose();
    _cancelRequested = true;
    super.dispose();
  }

  void _onControllerChanged() {
    if (!mounted) return;
    if (widget.controller.isEnabled &&
        widget.controller.styleEpoch == _styleEpoch) {
      return;
    }
    _cancelRequested = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final route = ModalRoute.of(context);
      if (route != null && route.isCurrent) {
        Navigator.of(context).pop();
      }
    });
  }

  RecommendFolderSnapshot? _matchingExistingSnapshot(
    FavoritesPartitionDto? folder,
  ) {
    if (folder == null) return null;
    final existing = widget.controller.storedState.folderSnapshot;
    if (existing == null || existing.folderId != folder.id) {
      return null;
    }
    return existing;
  }

  String _folderDisplayName(
    FavoritesPartitionDto folder,
    Map<String, int> nameCounts,
  ) {
    final name = ccConvert(folder.name);
    return (nameCounts[name] ?? 0) > 1 ? '$name · ${folder.id}' : name;
  }

  _OfficialFolderCapturePlan _resolveCapturePlan(
    FavoritesPartitionDto selected,
  ) {
    final existing = _matchingExistingSnapshot(selected);
    final isWhole = _isWholeCapture;
    final append =
        !isWhole &&
        existing != null &&
        !existing.wholeFolder &&
        existing.hasMorePages &&
        _continueFromNextPage;
    final startPage = (existing != null && append)
        ? existing.fetchedPages + 1
        : 1;
    final knownMaxPage = isWhole ? null : existing?.maxPage;
    final batchUpper = startPage + recommendFolderBatchMaxPages - 1;
    final batchEndPage =
        (append && knownMaxPage != null && knownMaxPage >= startPage)
        ? (batchUpper < knownMaxPage ? batchUpper : knownMaxPage)
        : batchUpper;
    final plannedEndPage = _captureMode == _OfficialFolderCaptureMode.batchUpTo5
        ? batchEndPage
        : startPage;
    return (
      startPage: startPage,
      plannedEndPage: plannedEndPage,
      batchEndPage: batchEndPage,
      knownMaxPage: knownMaxPage,
      appendToExisting: append,
    );
  }

  void _enterConfirmStep() {
    final selected = _selected;
    if (selected == null || !_styleStillCurrent) return;
    if (widget.controller.isSwitchingStyle) return;
    final existing = _matchingExistingSnapshot(selected);
    setState(() {
      _confirmStep = true;
      _captureMode = _OfficialFolderCaptureMode.wholeFolder;
      _latestCountController.text = '50';
      _countError = null;
      _fetchMissingTags = true;
      _continueFromNextPage =
          existing != null && !existing.wholeFolder && existing.hasMorePages;
      _cancelRequested = false;
      _progressCurrentPage = null;
      _progressMaxPage = null;
      _tagProgressDone = null;
      _tagProgressTotal = null;
      _activeStartPage = null;
      _activePlannedEndPage = null;
      _error = null;
    });
  }

  void _cancelCapture() {
    _cancelRequested = true;
    if (mounted) {
      Navigator.of(context).pop();
    }
  }

  Future<void> _loadFolders() async {
    setState(() {
      _loadingFolders = true;
      _error = null;
    });
    try {
      final list = await widget.controller.fetchOfficialFolders();
      if (!_styleStillCurrent) return;
      final seenIds = <int>{0};
      final deduped = <FavoritesPartitionDto>[
        const FavoritesPartitionDto(id: 0, name: '全部'),
      ];
      for (final folder in list) {
        if (folder.id > 0 && seenIds.add(folder.id)) {
          deduped.add(folder);
        }
      }
      setState(() {
        _folders = deduped;
        _loadingFolders = false;
      });
    } catch (error) {
      if (!_styleStillCurrent) return;
      setState(() {
        _error = error;
        _loadingFolders = false;
      });
    }
  }

  Future<void> _confirmCapture() async {
    final target = _selected;
    if (target == null || _capturing) {
      return;
    }
    if (!_styleStillCurrent || widget.controller.isSwitchingStyle) {
      return;
    }
    if (!widget.controller.isOfficialAccountLoggedIn) {
      setState(() {
        _error = const RecommendFolderNotLoggedInException();
      });
      return;
    }
    final plan = _resolveCapturePlan(target);
    final isWhole = _isWholeCapture;
    final isBatch = _captureMode == _OfficialFolderCaptureMode.batchUpTo5;
    final parsedLatestCount = int.tryParse(_latestCountController.text.trim());
    if (_isLatestCapture &&
        (parsedLatestCount == null ||
            parsedLatestCount < 1 ||
            parsedLatestCount > maxWholeFolderWorks)) {
      setState(() {
        _countError = '请输入 1–$maxWholeFolderWorks 之间的正整数';
      });
      return;
    }
    setState(() {
      _countError = null;
    });
    final fetchMissingTags = _fetchMissingTags;
    final scopeMode = switch (_captureMode) {
      _OfficialFolderCaptureMode.wholeFolder =>
        FolderAnalysisScopeMode.wholeFolder,
      _OfficialFolderCaptureMode.latestWorks =>
        FolderAnalysisScopeMode.latestWorks,
      _OfficialFolderCaptureMode.singlePage =>
        FolderAnalysisScopeMode.singlePage,
      _OfficialFolderCaptureMode.batchUpTo5 =>
        FolderAnalysisScopeMode.batchUpTo5,
    };
    setState(() {
      _capturing = true;
      _error = null;
    });
    try {
      final task = await widget.controller.startFolderAnalysisTask(
        folderId: target.id,
        folderName: target.name,
        mode: scopeMode,
        maxBooks: _isLatestCapture ? parsedLatestCount : null,
        fetchMissingTags: fetchMissingTags,
        startPage: isWhole ? 1 : plan.startPage,
        maxPages: isWhole ? null : (isBatch ? recommendFolderBatchMaxPages : 1),
        appendToExisting: isWhole ? false : plan.appendToExisting,
      );
      if (!mounted) {
        return;
      }
      Navigator.of(context).pop(task);
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _capturing = false;
        _error = error;
      });
    }
  }

  String _buildConfirmButtonLabel(_OfficialFolderCapturePlan plan) {
    if (_isWholeCapture) {
      if (_isLatestCapture) {
        final count = _latestCountController.text.trim();
        final parsed = int.tryParse(count);
        return parsed != null && parsed >= 1 && parsed <= maxWholeFolderWorks
            ? '异步分析最近 $count 本'
            : '输入有效数量';
      }
      return '开始异步分析';
    }
    if (_captureMode == _OfficialFolderCaptureMode.singlePage ||
        plan.startPage == plan.plannedEndPage) {
      return '异步分析第 ${plan.startPage} 页';
    }
    return '异步分析第 ${plan.startPage}–${plan.plannedEndPage} 页';
  }

  String _buildProgressLabel(_OfficialFolderCapturePlan plan) {
    if (_cancelRequested) {
      return '正在取消读取…';
    }
    if (_isWholeCapture) {
      final tagDone = _tagProgressDone;
      final tagTotal = _tagProgressTotal;
      if (tagTotal != null && tagTotal > 0) {
        return '正在补充官网标签 ${tagDone ?? 0}/$tagTotal 本…';
      }
      final current = _progressCurrentPage;
      final maxPage = _progressMaxPage;
      if (current != null && maxPage != null && maxPage > 0) {
        return _isLatestCapture
            ? '正在读取最近 ${_latestCountController.text.trim()} 本 · 第 $current/$maxPage 页…'
            : '正在读取收藏夹第 $current/$maxPage 页…';
      }
      return _isLatestCapture
          ? '正在准备读取最近 ${_latestCountController.text.trim()} 本…'
          : _selected?.id == 0
          ? '正在准备读取整个书架…'
          : '正在准备读取整个收藏夹…';
    }
    final start = _activeStartPage ?? plan.startPage;
    final end = _activePlannedEndPage ?? plan.plannedEndPage;
    if (_captureMode == _OfficialFolderCaptureMode.singlePage) {
      return '正在只读读取第 $start 页…';
    }
    final current = _progressCurrentPage;
    final maxPage = _progressMaxPage;
    if (current != null) {
      if (maxPage != null && maxPage > 0) {
        return '正在读取第 $current/$maxPage 页（本次第 $start–$end 页）…';
      }
      return '正在读取第 $current 页…';
    }
    return '正在准备读取第 $start 页…';
  }

  double? _buildProgressRatio(_OfficialFolderCapturePlan plan) {
    if (_isWholeCapture) {
      final tagTotal = _tagProgressTotal;
      if (tagTotal != null && tagTotal > 0) {
        return ((_tagProgressDone ?? 0).clamp(0, tagTotal)) / tagTotal;
      }
      final current = _progressCurrentPage;
      final maxPage = _progressMaxPage;
      if (current == null || maxPage == null || maxPage <= 0) {
        return null;
      }
      return current.clamp(0, maxPage) / maxPage;
    }
    final current = _progressCurrentPage;
    if (current == null) {
      return null;
    }
    final start = _activeStartPage ?? plan.startPage;
    final upper = start + recommendFolderBatchMaxPages - 1;
    final maxPage = _progressMaxPage;
    final effectiveEnd =
        (maxPage != null && maxPage >= start && maxPage < upper)
        ? maxPage
        : upper;
    final total = (effectiveEnd - start + 1).clamp(
      1,
      recommendFolderBatchMaxPages,
    );
    final step = (current - start + 1).clamp(1, total);
    return step / total;
  }

  ButtonStyle _dialogTextStyle() => TextButton.styleFrom(
    visualDensity: VisualDensity.standard,
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
    minimumSize: const Size(48, 48),
    tapTargetSize: MaterialTapTargetSize.padded,
  );

  ButtonStyle _dialogFilledStyle() => FilledButton.styleFrom(
    visualDensity: VisualDensity.standard,
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
    minimumSize: const Size(48, 48),
    tapTargetSize: MaterialTapTargetSize.padded,
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    if (_confirmStep && _selected != null) {
      final selected = _selected!;
      final existing = _matchingExistingSnapshot(selected);
      final plan = _resolveCapturePlan(selected);
      final isWhole = _isWholeCapture;
      final isBatch = _captureMode == _OfficialFolderCaptureMode.batchUpTo5;
      final latestCountText = _latestCountController.text.trim();
      final latestCount = int.tryParse(latestCountText);
      final latestCountIsValid =
          latestCount != null &&
          latestCount >= 1 &&
          latestCount <= maxWholeFolderWorks;
      final inTagPhase =
          isWhole && _tagProgressTotal != null && _tagProgressTotal! > 0;
      return PopScope(
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) {
            _cancelRequested = true;
          }
        },
        child: AlertDialog(
          key: recommendFolderConfirmViewKey,
          shape: _preferenceDialogShape,
          backgroundColor: cs.surface,
          elevation: 6,
          insetPadding: EdgeInsets.symmetric(
            horizontal: 16,
            vertical: MediaQuery.viewInsetsOf(context).bottom > 0 ? 8 : 24,
          ),
          titlePadding: const EdgeInsets.fromLTRB(24, 20, 24, 8),
          contentPadding: const EdgeInsets.fromLTRB(24, 0, 24, 4),
          actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          title: const Text('选择读取范围'),
          content: SizedBox(
            width: double.maxFinite,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: _responsiveDialogContentMaxHeight(context),
              ),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '目标：${selected.id == 0 ? '整个书架' : ccConvert(selected.name)}',
                      style: theme.textTheme.titleSmall,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '结果只保存在本机，不修改官网收藏。',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: cs.primary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '当前风格：「${widget.styleName}」',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: cs.onSurface.withValues(alpha: 0.72),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Opacity(
                      opacity: _capturing ? 0.6 : 1.0,
                      child: RadioGroup<_OfficialFolderCaptureMode>(
                        groupValue: _captureMode,
                        onChanged: (value) {
                          if (_capturing || value == null) {
                            return;
                          }
                          setState(() {
                            _captureMode = value;
                            _countError = null;
                            _error = null;
                          });
                        },
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Container(
                              key: recommendFolderRangeAllKey,
                              child: RadioListTile<_OfficialFolderCaptureMode>(
                                key: recommendFolderModeAllKey,
                                contentPadding: EdgeInsets.zero,
                                title: Text(
                                  selected.id == 0 ? '整个书架' : '整个收藏夹',
                                ),
                                value: _OfficialFolderCaptureMode.wholeFolder,
                              ),
                            ),
                            RadioListTile<_OfficialFolderCaptureMode>(
                              key: recommendFolderRangeLatestKey,
                              contentPadding: EdgeInsets.zero,
                              title: const Text('最近 N 本'),
                              subtitle: const Text('按官网顺序读取，自动去重'),
                              value: _OfficialFolderCaptureMode.latestWorks,
                            ),
                            if (_isLatestCapture)
                              Padding(
                                padding: const EdgeInsets.only(
                                  left: 48,
                                  right: 8,
                                  bottom: 8,
                                ),
                                child: ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    minHeight: 48,
                                  ),
                                  child: TextField(
                                    key: recommendFolderLatestCountFieldKey,
                                    controller: _latestCountController,
                                    enabled: !_capturing,
                                    keyboardType: TextInputType.number,
                                    inputFormatters: [
                                      FilteringTextInputFormatter.digitsOnly,
                                    ],
                                    textInputAction: TextInputAction.done,
                                    scrollPadding: const EdgeInsets.symmetric(
                                      vertical: 4,
                                    ),
                                    decoration: InputDecoration(
                                      labelText: '最多读取作品数',
                                      floatingLabelBehavior:
                                          FloatingLabelBehavior.always,
                                      hintText: '1–$maxWholeFolderWorks',
                                      errorText: _countError,
                                      filled: true,
                                      fillColor: cs.onSurface.withValues(
                                        alpha: 0.04,
                                      ),
                                      labelStyle: TextStyle(
                                        color: cs.onSurfaceVariant,
                                      ),
                                      floatingLabelStyle: TextStyle(
                                        color: cs.onSurfaceVariant,
                                      ),
                                      // Underline labels stay inside the keyed field.
                                      border: const UnderlineInputBorder(),
                                      enabledBorder: UnderlineInputBorder(
                                        borderSide: BorderSide(
                                          color: cs.onSurface.withValues(
                                            alpha: 0.24,
                                          ),
                                        ),
                                      ),
                                      focusedBorder: UnderlineInputBorder(
                                        borderSide: BorderSide(
                                          color: cs.onSurfaceVariant,
                                          width: 2,
                                        ),
                                      ),
                                      contentPadding: const EdgeInsets.fromLTRB(
                                        12,
                                        8,
                                        12,
                                        4,
                                      ),
                                      isDense: true,
                                    ),
                                    onChanged: (_) {
                                      setState(() {
                                        _countError = null;
                                      });
                                    },
                                  ),
                                ),
                              ),
                            const SizedBox(height: 2),
                            LayoutBuilder(
                              builder: (context, constraints) {
                                final quickWidth = constraints.maxWidth >= 280
                                    ? (constraints.maxWidth - 8) / 2
                                    : constraints.maxWidth;
                                return Wrap(
                                  spacing: 8,
                                  runSpacing: 4,
                                  children: [
                                    SizedBox(
                                      width: quickWidth,
                                      child:
                                          RadioListTile<
                                            _OfficialFolderCaptureMode
                                          >(
                                            key: recommendFolderModeSingleKey,
                                            contentPadding: EdgeInsets.zero,
                                            dense: true,
                                            title: const Text('单页'),
                                            value: _OfficialFolderCaptureMode
                                                .singlePage,
                                          ),
                                    ),
                                    SizedBox(
                                      width: quickWidth,
                                      child:
                                          RadioListTile<
                                            _OfficialFolderCaptureMode
                                          >(
                                            key: recommendFolderModeBatchKey,
                                            contentPadding: EdgeInsets.zero,
                                            dense: true,
                                            title: const Text('最多 5 页'),
                                            value: _OfficialFolderCaptureMode
                                                .batchUpTo5,
                                          ),
                                    ),
                                  ],
                                );
                              },
                            ),
                            const SizedBox(height: 2),
                            CheckboxListTile(
                              key: recommendFolderFetchTagsKey,
                              contentPadding: EdgeInsets.zero,
                              controlAffinity: ListTileControlAffinity.leading,
                              title: const Text('补充官网标签（默认开启）'),
                              subtitle: const Text(
                                '无本地标签的作品会查询官网详情标签，≥100 本时会先确认',
                              ),
                              value: _fetchMissingTags,
                              onChanged: _capturing
                                  ? null
                                  : (value) {
                                      if (value != null) {
                                        setState(() {
                                          _fetchMissingTags = value;
                                          _error = null;
                                        });
                                      }
                                    },
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (!isWhole &&
                        existing != null &&
                        !existing.wholeFolder &&
                        existing.hasMorePages) ...[
                      const SizedBox(height: 4),
                      CheckboxListTile(
                        key: recommendFolderContinueToggleKey,
                        contentPadding: EdgeInsets.zero,
                        controlAffinity: ListTileControlAffinity.leading,
                        title: Text('从第 ${existing.fetchedPages + 1} 页继续'),
                        subtitle: Text(
                          '已读 ${existing.fetchedPages}/${existing.maxPage} 页，勾选后继续',
                        ),
                        value: _continueFromNextPage,
                        onChanged: _capturing
                            ? null
                            : (value) {
                                if (value != null) {
                                  setState(() {
                                    _continueFromNextPage = value;
                                    _error = null;
                                  });
                                }
                              },
                      ),
                    ],
                    const SizedBox(height: 6),
                    Text(
                      isWhole
                          ? _isLatestCapture
                                ? !latestCountIsValid
                                      ? '请输入 1–$maxWholeFolderWorks 之间的正整数。'
                                      : _fetchMissingTags
                                      ? '可选补充缺少的官网标签。'
                                      : '缺少标签的作品只计数，不参与排序。'
                                : _fetchMissingTags
                                ? '读取${selected.id == 0 ? '整个书架' : '整个收藏夹'}，并为缺少标签的作品补充官网标签。'
                                : '读取${selected.id == 0 ? '整个书架' : '整个收藏夹'}；'
                                      '缺少标签的作品只计数，不参与排序。'
                          : '只读取所选范围，完成后可继续读取下一页。',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: cs.onSurface.withValues(alpha: 0.78),
                      ),
                    ),
                    if (_capturing) ...[
                      const SizedBox(height: 10),
                      Container(
                        key: recommendFolderProgressKey,
                        width: double.infinity,
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: cs.onSurface.withValues(alpha: 0.05),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (inTagPhase &&
                                _progressCurrentPage != null &&
                                _progressMaxPage != null) ...[
                              Text(
                                '列表读取完成（$_progressCurrentPage/$_progressMaxPage 页）',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: cs.onSurface.withValues(alpha: 0.72),
                                ),
                              ),
                              const SizedBox(height: 4),
                            ],
                            Row(
                              children: [
                                const SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    _buildProgressLabel(plan),
                                    style: theme.textTheme.bodySmall,
                                  ),
                                ),
                              ],
                            ),
                            if (isWhole || isBatch) ...[
                              const SizedBox(height: 6),
                              LinearProgressIndicator(
                                value: _buildProgressRatio(plan),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                    if (_error != null) ...[
                      const SizedBox(height: 8),
                      Text(
                        '读取失败：${_safeFolderErrorMessage(_error!)}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: cs.error,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
          actions: _capturing
              ? [
                  TextButton(
                    key: recommendFolderCancelCaptureKey,
                    style: _dialogTextStyle(),
                    onPressed: _cancelRequested ? null : _cancelCapture,
                    child: Text(_cancelRequested ? '正在取消…' : '取消读取'),
                  ),
                  FilledButton(
                    key: recommendFolderConfirmFetchKey,
                    style: _dialogFilledStyle(),
                    onPressed: null,
                    child: Text(isWhole ? '分析中…' : '读取中…'),
                  ),
                ]
              : [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: '返回上一步',
                        constraints: const BoxConstraints.tightFor(
                          width: 48,
                          height: 48,
                        ),
                        onPressed: () {
                          setState(() {
                            _confirmStep = false;
                            _error = null;
                          });
                        },
                        icon: const Icon(Icons.arrow_back),
                      ),
                      IconButton(
                        key: recommendFolderCancelCaptureKey,
                        tooltip: '取消选择',
                        constraints: const BoxConstraints.tightFor(
                          width: 48,
                          height: 48,
                        ),
                        onPressed: () => Navigator.of(context).pop(),
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                  FilledButton(
                    key: recommendFolderConfirmFetchKey,
                    style: _dialogFilledStyle(),
                    onPressed: () => unawaited(_confirmCapture()),
                    child: Text(_buildConfirmButtonLabel(plan)),
                  ),
                ],
        ),
      );
    }

    final nameCounts = <String, int>{};
    for (final folder in _folders) {
      final name = ccConvert(folder.name);
      nameCounts[name] = (nameCounts[name] ?? 0) + 1;
    }

    return AlertDialog(
      key: recommendFolderDialogKey,
      shape: _preferenceDialogShape,
      backgroundColor: cs.surface,
      elevation: 6,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      titlePadding: const EdgeInsets.fromLTRB(24, 20, 24, 8),
      contentPadding: const EdgeInsets.fromLTRB(24, 0, 24, 4),
      actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      title: const Text('选择收藏夹'),
      content: SizedBox(
        width: double.maxFinite,
        child: _loadingFolders
            ? Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const CircularProgressIndicator(),
                    const SizedBox(height: 10),
                    Text('正在读取收藏夹列表…'),
                  ],
                ),
              )
            : _error != null
            ? Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '获取收藏夹列表失败：${_safeFolderErrorMessage(_error!)}',
                    style: theme.textTheme.bodySmall?.copyWith(color: cs.error),
                  ),
                  const SizedBox(height: 8),
                  TextButton(
                    style: _dialogTextStyle(),
                    onPressed: () => unawaited(_loadFolders()),
                    child: const Text('重试'),
                  ),
                ],
              )
            : ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: _responsiveDialogContentMaxHeight(context),
                ),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '选择一个收藏夹，结果保存到当前风格。',
                        style: theme.textTheme.bodySmall,
                      ),
                      const SizedBox(height: 6),
                      RadioGroup<FavoritesPartitionDto>(
                        groupValue: _selected,
                        onChanged: (value) {
                          setState(() {
                            _selected = value;
                          });
                        },
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            for (final folder in _folders)
                              Builder(
                                builder: (_) {
                                  final existing = _matchingExistingSnapshot(
                                    folder,
                                  );
                                  return RadioListTile<FavoritesPartitionDto>(
                                    key: Key(
                                      'RECOMMEND_FOLDER_OPT_${folder.id}',
                                    ),
                                    contentPadding: EdgeInsets.zero,
                                    title: CcText(
                                      folder.id == 0
                                          ? '整个书架'
                                          : _folderDisplayName(
                                              folder,
                                              nameCounts,
                                            ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    subtitle: existing == null
                                        ? null
                                        : Text(
                                            existing.wholeFolder &&
                                                    existing.maxBooks != null
                                                ? '限量分析 · 最近 ${existing.totalFetchedCount} 本'
                                                : existing.wholeFolder
                                                ? '已完成 · ${existing.maxPage} 页'
                                                : '已读 ${existing.fetchedPages}/${existing.maxPage} 页',
                                          ),
                                    value: folder,
                                  );
                                },
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
      ),
      actions: [
        TextButton(
          style: _dialogTextStyle(),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          key: recommendFolderChooseNextKey,
          style: _dialogFilledStyle(),
          onPressed: _selected == null ? null : _enterConfirmStep,
          child: const Text('下一步'),
        ),
      ],
    );
  }
}

RecommendImportPlan _planTagImportPreview(
  RecommendTagImportPreview preview,
  RecommendImportedTags currentImported, {
  required bool replace,
  TagCanonicalizer canonicalizer = defaultCanonicalizeTag,
}) {
  return currentImported.planImport(
    newOrderedTags: preview.effectiveCandidateOrderedTags,
    newExcludedTags: preview.effectiveCandidateExcludedTags,
    preDroppedConflictTags: preview.conflictDroppedOrderedTags,
    replace: replace,
    canonicalizer: canonicalizer,
  );
}

List<Widget> _buildImportPlanNotices(
  BuildContext context,
  RecommendImportPlan plan, {
  required bool isReplace,
}) {
  final theme = Theme.of(context);
  final cs = theme.colorScheme;
  final muted = cs.onSurface.withValues(alpha: 0.76);
  final notices = <Widget>[];
  if (plan.skippedExcludedCount > 0) {
    notices.add(
      Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Text(
          isReplace
              ? '本次有 ${plan.skippedExcludedCount} 个排除标签因上限未导入。'
              : '本次有 ${plan.skippedExcludedCount} 个新增排除标签因上限未合并。',
          style: theme.textTheme.bodySmall?.copyWith(color: cs.error),
        ),
      ),
    );
  }
  if (plan.skippedOrderedCount > 0) {
    notices.add(
      Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Text(
          isReplace
              ? '本次有 ${plan.skippedOrderedCount} 个优先标签因上限未导入。'
              : '本次有 ${plan.skippedOrderedCount} 个优先标签因上限未合并。',
          style: theme.textTheme.bodySmall?.copyWith(color: muted),
        ),
      ),
    );
  }
  if (plan.conflictDroppedOrderedCount > 0) {
    notices.add(
      Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Text(
          '已按排除优先忽略 ${plan.conflictDroppedOrderedCount} 个冲突优先标签。',
          style: theme.textTheme.bodySmall?.copyWith(color: muted),
        ),
      ),
    );
  }
  return notices;
}

/// Paste -> Preview -> Confirm tag import dialog (EXP-05 minimal).
/// Never persists raw pasted text; only returns normalized preview on confirm.
class _TagPasteImportDialog extends StatefulWidget {
  final RecommendTagImportParser parser;
  final RecommendImportedTags currentImported;
  final TagCanonicalizer canonicalizer;
  final String styleName;

  const _TagPasteImportDialog({
    required this.parser,
    this.currentImported = RecommendImportedTags.empty,
    this.canonicalizer = defaultCanonicalizeTag,
    this.styleName = '综合',
  });

  @override
  State<_TagPasteImportDialog> createState() => _TagPasteImportDialogState();
}

class _TagPasteImportDialogState extends State<_TagPasteImportDialog> {
  final TextEditingController _textController = TextEditingController();
  RecommendTagImportPreview? _preview;
  String? _parseError;
  bool _hasParsed = false;
  bool _replace = false;

  bool get _isEffectiveReplace => _replace || widget.currentImported.isEmpty;

  @override
  void dispose() {
    _textController.clear();
    _textController.dispose();
    super.dispose();
  }

  void _runPreview() {
    try {
      final parsed = widget.parser(_textController.text);
      setState(() {
        _preview = parsed;
        _parseError = null;
        _hasParsed = true;
      });
    } on FormatException catch (error) {
      setState(() {
        _preview = null;
        _parseError = error.message.isNotEmpty ? error.message : '导入格式不正确';
        _hasParsed = true;
      });
    } catch (_) {
      setState(() {
        _preview = null;
        _parseError = '导入格式不正确';
        _hasParsed = true;
      });
    }
  }

  RecommendImportPlan? _buildPlan({required bool replace}) {
    final preview = _preview;
    if (preview == null || preview.isEmpty) {
      return null;
    }
    return _planTagImportPreview(
      preview,
      widget.currentImported,
      replace: replace,
      canonicalizer: widget.canonicalizer,
    );
  }

  void _confirm() {
    final plan = _buildPlan(replace: _isEffectiveReplace);
    if (plan == null) {
      return;
    }
    _textController.clear();
    Navigator.of(context).pop(
      RecommendTagImportPreview(
        orderedTags: plan.tags.orderedTags,
        excludedTags: plan.tags.excludedTags,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final preview = _preview;
    final isReplace = _isEffectiveReplace;
    final plan = _buildPlan(replace: isReplace);

    return AlertDialog(
      key: recommendImportDialogKey,
      shape: _preferenceDialogShape,
      backgroundColor: cs.surface,
      elevation: 6,
      title: const Text('粘贴导入标签偏好'),
      content: SizedBox(
        width: double.maxFinite,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '支持每行一个优先标签，或仅含 orderedTags / excludedTags 的严格 JSON。'
                '仅用于预览提取标签，粘贴的原文不会保存。'
                '仅作用于当前风格「${widget.styleName}」。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: cs.onSurface.withValues(alpha: 0.76),
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                key: recommendImportTextFieldKey,
                controller: _textController,
                minLines: 3,
                maxLines: 5,
                decoration: const InputDecoration(
                  hintText:
                      '例如：每行一个标签，或 {"orderedTags":[...],"excludedTags":[...]}',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                onChanged: (_) {
                  if (_hasParsed) {
                    setState(() {
                      _hasParsed = false;
                      _preview = null;
                      _parseError = null;
                    });
                  }
                },
              ),
              const SizedBox(height: 8),
              OutlinedButton(
                key: recommendImportPreviewButtonKey,
                onPressed: _runPreview,
                child: const Text('解析预览'),
              ),
              if (_hasParsed && _parseError != null) ...[
                const SizedBox(height: 10),
                Container(
                  key: recommendImportPreviewSectionKey,
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: cs.error.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    _parseError!,
                    style: theme.textTheme.bodySmall?.copyWith(color: cs.error),
                  ),
                ),
              ] else if (_hasParsed && preview != null) ...[
                const SizedBox(height: 10),
                Container(
                  key: recommendImportPreviewSectionKey,
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: cs.onSurface.withValues(alpha: 0.05),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: plan == null
                      ? Text(
                          '未解析到有效标签，请检查输入格式。',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: cs.error,
                          ),
                        )
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '优先标签（${plan.tags.orderedTags.length}）：'
                              '${plan.tags.orderedTags.isEmpty ? '无' : plan.tags.orderedTags.join('、')}',
                              style: theme.textTheme.bodySmall,
                            ),
                            const SizedBox(height: 4),
                            Text(
                              '排除标签（${plan.tags.excludedTags.length}）：'
                              '${plan.tags.excludedTags.isEmpty ? '无' : plan.tags.excludedTags.join('、')}',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: plan.tags.excludedTags.isEmpty
                                    ? null
                                    : cs.error,
                              ),
                            ),
                            ..._buildImportPlanNotices(
                              context,
                              plan,
                              isReplace: isReplace,
                            ),
                            if (widget.currentImported.isNotEmpty) ...[
                              const SizedBox(height: 6),
                              RadioGroup<bool>(
                                groupValue: _replace,
                                onChanged: (value) {
                                  if (value != null) {
                                    setState(() {
                                      _replace = value;
                                    });
                                  }
                                },
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    RadioListTile<bool>(
                                      key: recommendPasteImportMergeOptionKey,
                                      contentPadding: EdgeInsets.zero,
                                      dense: true,
                                      title: const Text('合并到当前导入标签'),
                                      subtitle: const Text(
                                        '保留已有排除标签，优先标签按上限合并',
                                      ),
                                      value: false,
                                    ),
                                    RadioListTile<bool>(
                                      key: recommendPasteImportReplaceOptionKey,
                                      contentPadding: EdgeInsets.zero,
                                      dense: true,
                                      title: const Text('替换当前导入标签'),
                                      subtitle: const Text('清除已导入的标签，仅使用本次导入'),
                                      value: true,
                                    ),
                                  ],
                                ),
                              ),
                            ],
                            const SizedBox(height: 6),
                            Text(
                              '确认后仅保存以上标签，不保存粘贴的原文。',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: cs.onSurface.withValues(alpha: 0.68),
                              ),
                            ),
                          ],
                        ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () {
            _textController.clear();
            Navigator.of(context).pop();
          },
          child: const Text('取消'),
        ),
        FilledButton(
          key: recommendImportConfirmButtonKey,
          onPressed: (preview != null && preview.isNotEmpty) ? _confirm : null,
          child: const Text('确认导入'),
        ),
      ],
    );
  }
}

/// Preview + explicit merge/replace confirmation for the Android-only
/// jmcomic-next import. Shown only after native pick + strict validation
/// succeeded. Reuses the same "确认后仅保存规范化标签" contract as paste import.
class _JmImportConfirmDialog extends StatefulWidget {
  final RecommendTagImportPreview preview;
  final RecommendImportedTags currentImported;
  final TagCanonicalizer canonicalizer;
  final String styleName;

  const _JmImportConfirmDialog({
    required this.preview,
    required this.currentImported,
    this.canonicalizer = defaultCanonicalizeTag,
    this.styleName = '综合',
  });

  @override
  State<_JmImportConfirmDialog> createState() => _JmImportConfirmDialogState();
}

class _JmImportConfirmDialogState extends State<_JmImportConfirmDialog> {
  bool _replace = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final plan = _planTagImportPreview(
      widget.preview,
      widget.currentImported,
      replace: _replace,
      canonicalizer: widget.canonicalizer,
    );
    final preview = RecommendTagImportPreview(
      orderedTags: plan.tags.orderedTags,
      excludedTags: plan.tags.excludedTags,
    );

    return AlertDialog(
      key: recommendJmImportDialogKey,
      shape: _preferenceDialogShape,
      backgroundColor: cs.surface,
      elevation: 6,
      title: const Text('从 jmcomic-next 导入'),
      content: SizedBox(
        width: double.maxFinite,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '确认后将使用以下标签：',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: cs.onSurface.withValues(alpha: 0.76),
                ),
              ),
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: cs.onSurface.withValues(alpha: 0.05),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '优先标签（${preview.orderedTags.length}/$maxRecommendOrderedTags）：'
                      '${preview.orderedTags.isEmpty ? '无' : preview.orderedTags.join('、')}',
                      style: theme.textTheme.bodySmall,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '排除标签（${preview.excludedTags.length}/$maxRecommendExcludedTags）：'
                      '${preview.excludedTags.isEmpty ? '无' : preview.excludedTags.join('、')}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: preview.excludedTags.isEmpty ? null : cs.error,
                      ),
                    ),
                  ],
                ),
              ),
              ..._buildImportPlanNotices(context, plan, isReplace: _replace),
              const SizedBox(height: 10),
              RadioGroup<bool>(
                groupValue: _replace,
                onChanged: (value) {
                  if (value != null) {
                    setState(() {
                      _replace = value;
                    });
                  }
                },
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    RadioListTile<bool>(
                      key: recommendJmImportMergeOptionKey,
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      title: const Text('合并到当前导入标签'),
                      subtitle: const Text('保留已有排除标签，优先标签按上限合并'),
                      value: false,
                    ),
                    RadioListTile<bool>(
                      key: recommendJmImportReplaceOptionKey,
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      title: const Text('替换当前导入标签'),
                      subtitle: const Text('清除已导入的标签，仅使用本次导入'),
                      value: true,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '仅影响当前风格「${widget.styleName}」导入的优先/排除标签，'
                '不会修改喜欢/不喜欢反馈、收藏夹分析结果或阅读历史。',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: cs.onSurface.withValues(alpha: 0.68),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: recommendJmImportCancelKey,
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          key: recommendJmImportConfirmKey,
          onPressed: () => Navigator.of(context).pop(preview),
          child: const Text('确认导入'),
        ),
      ],
    );
  }
}
