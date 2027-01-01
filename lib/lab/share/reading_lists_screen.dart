import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/feed_network.dart';
import 'package:wnacg/configs/host.dart' show host;
import 'package:wnacg/lab/shelf/shelf_screen.dart';
import 'package:wnacg/lab/discover/creator_watch_screen.dart';
import 'package:wnacg/lab/recommend/discovery_screen.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart'
    show labTagRecommendController;
import 'package:wnacg/screens/batch_favorite_screen.dart';
import 'package:wnacg/screens/comic_info_screen.dart';
import 'package:wnacg/screens/components/batch_download_helper.dart';
import 'package:wnacg/screens/components/unified_comic_cover.dart'
    show UnifiedComicCover, UnifiedCoverHydrator;
import 'package:wnacg/screens/favorite_import_screen.dart';

import 'reading_list_codec.dart';
import 'reading_list_store.dart';

/// Standalone local reading list home, clipboard import and share entry points.

const Key readingListScreenKey = Key('READING_LIST_SCREEN');
const Key shelfListsReadLaterEntryKey = Key('SHELF_LISTS_READ_LATER_ENTRY');
const Key shelfListsTagsEntryKey = Key('SHELF_LISTS_TAGS_ENTRY');
const Key shelfListsCreatorWatchEntryKey = Key(
  'SHELF_LISTS_CREATOR_WATCH_ENTRY',
);
const Key shelfListsDiscoveryEntryKey = Key('SHELF_LISTS_DISCOVERY_ENTRY');
const Key readingListImportButtonKey = Key('READING_LIST_IMPORT_BUTTON');
const Key readingListImportFieldKey = Key('READING_LIST_IMPORT_FIELD');
const Key readingListPasteAndViewKey = Key('READING_LIST_PASTE_AND_VIEW');
const Key readingListCopyPreviewKey = Key('READING_LIST_COPY_PREVIEW');
const Key readingListSavePreviewKey = Key('READING_LIST_SAVE_PREVIEW');
const Key readingListRetryLoadKey = Key('READING_LIST_RETRY_LOAD');
const Key readingListConfirmDeleteKey = Key('READING_LIST_CONFIRM_DELETE');
const Key readingListDetailCopyKey = Key('READING_LIST_DETAIL_COPY');
const Key favoriteImportEntryKey = Key('FAVORITE_IMPORT_ENTRY');
const Key batchFavoriteEntryKey = Key('BATCH_FAVORITE_ENTRY');
const Key readingListCreateButtonKey = Key('READING_LIST_CREATE_BUTTON');
const Key readingListSearchFieldKey = Key('READING_LIST_SEARCH_FIELD');
const Key readingListReorderToggleKey = Key('READING_LIST_REORDER_TOGGLE');
const Key readingListPreviewBatchDownloadKey = Key(
  'READING_LIST_PREVIEW_BATCH_DOWNLOAD',
);
const Key readingListDetailBatchDownloadKey = Key(
  'READING_LIST_DETAIL_BATCH_DOWNLOAD',
);
const Key readingListDetailRenameKey = Key('READING_LIST_DETAIL_RENAME');
const Key readingListDetailAddWorkKey = Key('READING_LIST_DETAIL_ADD_WORK');
const Key readingListDetailReorderToggleKey = Key(
  'READING_LIST_DETAIL_REORDER_TOGGLE',
);
const Key readingListDetailSearchToggleKey = Key(
  'READING_LIST_DETAIL_SEARCH_TOGGLE',
);
const Key readingListDetailSearchFieldKey = Key(
  'READING_LIST_DETAIL_SEARCH_FIELD',
);

Key readingListSavedCardKey(String id) => Key('READING_LIST_SAVED_CARD_$id');

Key readingListViewSavedKey(String id) => Key('READING_LIST_VIEW_SAVED_$id');

Key readingListCopySavedKey(String id) => Key('READING_LIST_COPY_SAVED_$id');

Key readingListImportSavedKey(String id) =>
    Key('READING_LIST_IMPORT_SAVED_$id');

Key readingListDeleteSavedKey(String id) =>
    Key('READING_LIST_DELETE_SAVED_$id');

Key readingListRenameSavedKey(String id) =>
    Key('READING_LIST_RENAME_SAVED_$id');

Key readingListSavedBatchDownloadKey(String id) =>
    Key('READING_LIST_BATCH_DOWNLOAD_SAVED_$id');

Key readingListDragHandleKey(String id) => Key('READING_LIST_DRAG_HANDLE_$id');

Key readingListWorkKey(int id) => Key('READING_LIST_WORK_$id');

Key readingListWorkDeleteKey(int id) => Key('READING_LIST_WORK_DELETE_$id');

Key readingListWorkSwipeKey(String listId, String compositeKey) =>
    Key('READING_LIST_SWIPE_${listId}_$compositeKey');

const Key readingListDetailEmptyKey = Key('READING_LIST_DETAIL_EMPTY');
const Key readingListUndoDeleteKey = Key('READING_LIST_UNDO_DELETE');

/// Writes one clipboard payload. Injectable so widget tests stay offline.
typedef ReadingListClipboardWriter = Future<void> Function(String text);

/// Reads plain clipboard text. Only called from an explicit paste action.
typedef ReadingListClipboardReader = Future<String?> Function();

/// Opens one work after a deliberate user tap. Defaults to [ComicInfoScreen].
typedef ReadingListWorkOpener =
    void Function(BuildContext context, SharedWork work);

// Avoid pushing very large clipboard text into the editable field; the codec
// still performs its own bounded validation in all cases.
const int _maxClipboardFieldChars = 20000;

/// Encodes [works] and copies the `WNACG1:` payload to the clipboard.
///
/// Call only from a user button. Feedback is shown with a safe Chinese message.
Future<void> copyReadingList(
  BuildContext context,
  Iterable<SharedWork> works,
) async {
  await _copyWorks(context, works);
}

/// Opens the local reading list home, optionally showing the import form.
Future<void> openReadingLists(
  BuildContext context, {
  bool showImport = false,
}) async {
  await Navigator.of(context).push<void>(
    _pageRoute<void>(context, ReadingListsScreen(showImport: showImport)),
  );
}

/// Local reading list screen with an optional in-page share import form.
///
/// Only [showImport] is part of the feature API; the remaining parameters are
/// optional injection points for offline widget tests.
class ReadingListsScreen extends StatefulWidget {
  final bool showImport;
  final ReadingListStore? storeForTest;
  final ReadingListClipboardWriter? clipboardWriterForTest;
  final ReadingListClipboardReader? clipboardReaderForTest;
  final ReadingListWorkOpener? openWorkForTest;
  final BatchDownloadStatusLookup? batchDownloadStatusLookupForTest;
  final BatchDownloadPusher? batchDownloadPusherForTest;
  final FeedNetworkPolicy? networkPolicyForTest;
  final UnifiedCoverHydrator? coverHydratorForTest;

  const ReadingListsScreen({
    super.key,
    this.showImport = false,
    @visibleForTesting this.storeForTest,
    @visibleForTesting this.clipboardWriterForTest,
    @visibleForTesting this.clipboardReaderForTest,
    @visibleForTesting this.openWorkForTest,
    @visibleForTesting this.batchDownloadStatusLookupForTest,
    @visibleForTesting this.batchDownloadPusherForTest,
    @visibleForTesting this.networkPolicyForTest,
    @visibleForTesting this.coverHydratorForTest,
  });

  @override
  State<ReadingListsScreen> createState() => _ReadingListsScreenState();
}

class _ReadingListsScreenState extends State<ReadingListsScreen> {
  final TextEditingController _importController = TextEditingController();
  final TextEditingController _searchController = TextEditingController();

  late bool _importVisible;
  bool _loadingLists = true;
  bool _saving = false;
  bool _pasteBusy = false;
  bool _copyBusy = false;
  bool _deleting = false;
  bool _mutatingList = false;
  bool _reorderMode = false;
  bool _fieldIsAutoPaste = false;
  int _inputRevision = 0;
  int _pasteRequestId = 0;

  String _searchQuery = '';
  String? _listsError;
  List<SavedReadingList> _lists = const <SavedReadingList>[];
  List<SharedWork>? _previewWorks;
  String? _previewError;
  String? _previewSavedId;

  ReadingListStore get _store =>
      widget.storeForTest ?? ReadingListStore.instance;

  bool get _storageReady => !_loadingLists && _listsError == null;

  @override
  void initState() {
    super.initState();
    _importVisible = widget.showImport;
    unawaited(_loadLists());
  }

  @override
  void didUpdateWidget(covariant ReadingListsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.showImport && !oldWidget.showImport) {
      _importVisible = true;
    }
    if (!identical(oldWidget.storeForTest, widget.storeForTest)) {
      unawaited(_loadLists());
    }
  }

  @override
  void dispose() {
    _importController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _openFavoriteImport() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(builder: (_) => const FavoriteImportScreen()),
    );
    if (mounted) {
      await _loadLists();
    }
  }

  Future<void> _loadLists() async {
    if (!mounted) {
      return;
    }
    setState(() {
      _loadingLists = true;
      _listsError = null;
    });
    try {
      final lists = await _store.load();
      if (!mounted) {
        return;
      }
      setState(() {
        _lists = List<SavedReadingList>.unmodifiable(lists);
        _loadingLists = false;
      });
    } on FormatException catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _lists = const <SavedReadingList>[];
        _listsError = _formatReason(error) ?? '暂时无法读取清单，请重试';
        _loadingLists = false;
      });
    } catch (_) {
      if (!mounted) {
        return;
      }
      setState(() {
        _lists = const <SavedReadingList>[];
        _listsError = '暂时无法读取清单，请重试';
        _loadingLists = false;
      });
    }
  }

  void _onFieldChanged(String value) {
    _fieldIsAutoPaste = false;
    _inputRevision++;
    _pasteRequestId++;
    if (_previewWorks != null ||
        _previewError != null ||
        _previewSavedId != null) {
      setState(() {
        _previewWorks = null;
        _previewError = null;
        _previewSavedId = null;
      });
    }
  }

  void _viewText(String raw) {
    if (!mounted) {
      return;
    }
    _inputRevision++;
    final text = raw.trim();
    if (text.isEmpty) {
      setState(() {
        _previewWorks = null;
        _previewError = '请先粘贴分享内容';
        _previewSavedId = null;
      });
      return;
    }
    try {
      final works = decodeReadingList(text);
      setState(() {
        _previewWorks = List<SharedWork>.unmodifiable(works);
        _previewError = null;
        _previewSavedId = null;
      });
    } on FormatException catch (error) {
      setState(() {
        _previewWorks = null;
        _previewError = _formatReason(error) ?? '分享内容无效';
        _previewSavedId = null;
      });
    } catch (_) {
      setState(() {
        _previewWorks = null;
        _previewError = '分享内容无效';
        _previewSavedId = null;
      });
    }
  }

  Future<String?> _readClipboardText() async {
    final reader = widget.clipboardReaderForTest;
    if (reader != null) {
      return reader();
    }
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    return data?.text;
  }

  Future<void> _pasteAndView() async {
    if (_pasteBusy) {
      return;
    }
    final current = _importController.text;
    if (!_fieldIsAutoPaste && current.trim().isNotEmpty) {
      _viewText(current);
      return;
    }
    final requestId = ++_pasteRequestId;
    _inputRevision++;
    setState(() {
      _pasteBusy = true;
      _previewWorks = null;
      _previewError = null;
      _previewSavedId = null;
    });
    try {
      final text = await _readClipboardText();
      if (!mounted || requestId != _pasteRequestId) {
        return;
      }
      final trimmed = text?.trim() ?? '';
      if (trimmed.isEmpty) {
        _showFeedback(context, '剪贴板为空，请手动粘贴');
        return;
      }
      final List<SharedWork> works;
      try {
        works = decodeReadingList(trimmed);
      } on FormatException catch (error) {
        setState(() {
          _previewWorks = null;
          _previewError = _formatReason(error) ?? '分享内容无效';
          _previewSavedId = null;
        });
        return;
      } catch (_) {
        setState(() {
          _previewWorks = null;
          _previewError = '分享内容无效';
          _previewSavedId = null;
        });
        return;
      }
      if (text != null && text.length <= _maxClipboardFieldChars) {
        _fieldIsAutoPaste = true;
        _importController.value = TextEditingValue(
          text: text,
          selection: TextSelection.collapsed(offset: text.length),
        );
      } else {
        _fieldIsAutoPaste = false;
        _importController.clear();
      }
      setState(() {
        _previewWorks = List<SharedWork>.unmodifiable(works);
        _previewError = null;
        _previewSavedId = null;
      });
    } catch (_) {
      if (mounted && requestId == _pasteRequestId) {
        _showFeedback(context, '无法读取剪贴板，请手动粘贴');
      }
    } finally {
      if (mounted) {
        setState(() {
          _pasteBusy = false;
        });
      }
    }
  }

  Future<void> _copy(Iterable<SharedWork> works) async {
    if (_copyBusy) {
      return;
    }
    setState(() {
      _copyBusy = true;
    });
    try {
      await _copyWorks(context, works, writer: widget.clipboardWriterForTest);
    } finally {
      if (mounted) {
        setState(() {
          _copyBusy = false;
        });
      }
    }
  }

  Future<void> _copyPreview() async {
    final works = _previewWorks;
    if (works == null) {
      return;
    }
    await _copy(works);
  }

  Future<void> _savePreview() async {
    final works = _previewWorks;
    if (works == null || works.isEmpty || _saving || !_storageReady) {
      return;
    }
    setState(() {
      _saving = true;
    });
    final revision = _inputRevision;
    try {
      final saved = await _store.save(works);
      if (!mounted) {
        return;
      }
      final inputIsCurrent = revision == _inputRevision;
      setState(() {
        if (inputIsCurrent) {
          _previewSavedId = saved.id;
        }
        final next = List<SavedReadingList>.of(_lists);
        final index = next.indexWhere((item) => item.id == saved.id);
        if (index >= 0) {
          next[index] = saved;
        } else {
          next.add(saved);
        }
        _lists = List<SavedReadingList>.unmodifiable(next);
      });
      if (inputIsCurrent) {
        _showFeedback(context, '已保存到我的清单');
      }
    } on FormatException catch (error) {
      if (mounted && revision == _inputRevision) {
        _showFeedback(context, _formatReason(error) ?? '保存失败，请重试');
      }
    } catch (_) {
      if (mounted && revision == _inputRevision) {
        _showFeedback(context, '保存失败，请重试');
      }
    } finally {
      if (mounted) {
        setState(() {
          _saving = false;
        });
      }
    }
  }

  Future<void> _confirmRemove(SavedReadingList list) async {
    if (_deleting || !_storageReady) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除阅读清单？'),
        content: SingleChildScrollView(
          child: Text('仅从本机删除「${list.name}」。不会影响书架、收藏或官网数据。'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: readingListConfirmDeleteKey,
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('确认删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    setState(() {
      _deleting = true;
    });
    try {
      await _store.remove(list.id);
      if (!mounted) {
        return;
      }
      setState(() {
        _lists = List<SavedReadingList>.unmodifiable(
          _lists.where((item) => item.id != list.id),
        );
        if (_previewSavedId == list.id) {
          _previewSavedId = null;
        }
      });
      _showFeedback(context, '已从我的清单删除');
    } on FormatException catch (error) {
      if (mounted) {
        _showFeedback(context, _formatReason(error) ?? '删除失败，请重试');
      }
    } catch (_) {
      if (mounted) {
        _showFeedback(context, '删除失败，请重试');
      }
    } finally {
      if (mounted) {
        setState(() {
          _deleting = false;
        });
      }
    }
  }

  void _openReadLater() {
    unawaited(
      Navigator.of(context).push<void>(
        _pageRoute<void>(context, const ShelfScreen(laterOnly: true)),
      ),
    );
  }

  void _openTagCollections() {
    unawaited(
      Navigator.of(context).push<void>(
        _pageRoute<void>(context, const ShelfScreen(collectionOnly: true)),
      ),
    );
  }

  void _openCreatorWatch() {
    unawaited(
      Navigator.of(
        context,
      ).push<void>(_pageRoute<void>(context, const CreatorWatchScreen())),
    );
  }

  void _openRecommendDiscovery() {
    unawaited(
      Navigator.of(context).push<void>(
        _pageRoute<void>(
          context,
          RecommendDiscoveryScreen(controller: labTagRecommendController),
        ),
      ),
    );
  }

  List<SavedReadingList> get _filteredLists {
    final query = _searchQuery.trim().toLowerCase();
    if (query.isEmpty) {
      return _lists;
    }
    return _lists
        .where((list) {
          if (list.name.toLowerCase().contains(query)) {
            return true;
          }
          for (final work in list.works) {
            if (work.title.toLowerCase().contains(query)) {
              return true;
            }
          }
          return false;
        })
        .toList(growable: false);
  }

  Future<void> _promptCreateList() async {
    if (!_storageReady || _mutatingList || _deleting) {
      return;
    }
    final name = await _showListNameDialog(
      context,
      title: '新建清单',
      confirmLabel: '创建',
    );
    if (name == null || !mounted) {
      return;
    }
    setState(() {
      _mutatingList = true;
    });
    try {
      final created = await _store.createEmptyList(name);
      if (!mounted) {
        return;
      }
      setState(() {
        _lists = List<SavedReadingList>.unmodifiable(<SavedReadingList>[
          ..._lists,
          created,
        ]);
      });
      _showFeedback(context, '已创建清单「${created.name}」');
    } on FormatException catch (error) {
      if (mounted) {
        _showFeedback(context, _formatReason(error) ?? '创建失败，请重试');
      }
    } catch (_) {
      if (mounted) {
        _showFeedback(context, '创建失败，请重试');
      }
    } finally {
      if (mounted) {
        setState(() {
          _mutatingList = false;
        });
      }
    }
  }

  Future<void> _promptRenameList(SavedReadingList list) async {
    if (!_storageReady || _mutatingList || _deleting) {
      return;
    }
    final name = await _showListNameDialog(
      context,
      title: '重命名清单',
      initialValue: list.name,
      confirmLabel: '保存',
    );
    if (name == null || name == list.name || !mounted) {
      return;
    }
    setState(() {
      _mutatingList = true;
    });
    try {
      final updated = await _store.renameList(list.id, name);
      if (!mounted) {
        return;
      }
      setState(() {
        final next = List<SavedReadingList>.of(_lists);
        final idx = next.indexWhere((item) => item.id == updated.id);
        if (idx >= 0) {
          next[idx] = updated;
        }
        _lists = List<SavedReadingList>.unmodifiable(next);
      });
      _showFeedback(context, '已重命名为「${updated.name}」');
    } on FormatException catch (error) {
      if (mounted) {
        _showFeedback(context, _formatReason(error) ?? '重命名失败，请重试');
      }
    } catch (_) {
      if (mounted) {
        _showFeedback(context, '重命名失败，请重试');
      }
    } finally {
      if (mounted) {
        setState(() {
          _mutatingList = false;
        });
      }
    }
  }

  Future<void> _onReorderLists(int oldIndex, int newIndex) async {
    if (!_storageReady || _mutatingList || _deleting || _lists.length < 2) {
      return;
    }
    var targetIndex = newIndex;
    if (targetIndex > oldIndex) {
      targetIndex -= 1;
    }
    if (oldIndex == targetIndex ||
        oldIndex < 0 ||
        oldIndex >= _lists.length ||
        targetIndex < 0 ||
        targetIndex >= _lists.length) {
      return;
    }
    final previous = _lists;
    final next = List<SavedReadingList>.of(previous);
    final moved = next.removeAt(oldIndex);
    next.insert(targetIndex, moved);
    setState(() {
      _lists = List<SavedReadingList>.unmodifiable(next);
      _mutatingList = true;
    });
    try {
      final saved = await _store.reorderLists(
        next.map((item) => item.id).toList(growable: false),
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _lists = saved;
      });
    } on FormatException catch (error) {
      if (mounted) {
        setState(() {
          _lists = previous;
        });
        _showFeedback(context, _formatReason(error) ?? '保存顺序失败，请重试');
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _lists = previous;
        });
        _showFeedback(context, '保存顺序失败，请重试');
      }
    } finally {
      if (mounted) {
        setState(() {
          _mutatingList = false;
        });
      }
    }
  }

  Future<void> _batchDownloadPreview(List<SharedWork> works) async {
    if (works.isEmpty) {
      return;
    }
    final comics = _sharedWorksToCompatibleComics(works);
    if (comics.isEmpty) {
      _showFeedback(context, '当前站点与清单来源站点不匹配，无法批量下载');
      return;
    }
    await confirmAndEnqueueBatchDownload(
      context,
      comics: comics,
      sourceLabel: '分享预览',
      statusLookupForTest: widget.batchDownloadStatusLookupForTest,
      pushToDownloadsForTest: widget.batchDownloadPusherForTest,
      networkPolicyForTest: widget.networkPolicyForTest,
    );
  }

  Future<void> _batchDownloadSavedList(SavedReadingList list) async {
    if (_deleting || list.items.isEmpty) {
      return;
    }
    final comics = _workEntriesToCompatibleComics(list.items);
    if (comics.isEmpty) {
      _showFeedback(context, '当前站点与清单来源站点不匹配，无法批量下载');
      return;
    }
    await confirmAndEnqueueBatchDownload(
      context,
      comics: comics,
      sourceLabel: list.name,
      statusLookupForTest: widget.batchDownloadStatusLookupForTest,
      pushToDownloadsForTest: widget.batchDownloadPusherForTest,
      networkPolicyForTest: widget.networkPolicyForTest,
    );
  }

  Future<void> _openSavedList(SavedReadingList list) async {
    await Navigator.of(context).push<void>(
      _pageRoute<void>(
        context,
        _SavedReadingListDetailPage(
          list: list,
          store: _store,
          clipboardWriterForTest: widget.clipboardWriterForTest,
          openWorkForTest: widget.openWorkForTest,
          batchDownloadStatusLookupForTest:
              widget.batchDownloadStatusLookupForTest,
          batchDownloadPusherForTest: widget.batchDownloadPusherForTest,
          networkPolicyForTest: widget.networkPolicyForTest,
          coverHydratorForTest: widget.coverHydratorForTest,
          enableRemoteCoverHydration:
              widget.storeForTest == null ||
              widget.coverHydratorForTest != null,
          onListChanged: (updated) {
            if (!mounted) {
              return;
            }
            setState(() {
              final next = List<SavedReadingList>.of(_lists);
              final idx = next.indexWhere((item) => item.id == updated.id);
              if (idx >= 0) {
                next[idx] = updated;
              }
              _lists = List<SavedReadingList>.unmodifiable(next);
            });
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final compactActions =
        MediaQuery.sizeOf(context).width < 480 ||
        MediaQuery.textScalerOf(context).scale(14) > 18;
    final canReorder =
        _storageReady && _lists.length > 1 && _searchQuery.trim().isEmpty;
    return Scaffold(
      key: readingListScreenKey,
      appBar: AppBar(
        title: const Text('我的清单', overflow: TextOverflow.ellipsis),
        actions: [
          FilledButton.tonal(
            key: readingListCreateButtonKey,
            style: FilledButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              minimumSize: const Size(0, 32),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            onPressed: (_storageReady && !_mutatingList && !_deleting)
                ? () => unawaited(_promptCreateList())
                : null,
            child: compactActions
                ? const Tooltip(message: '新建清单', child: Icon(Icons.add))
                : const Text('+ 新建清单'),
          ),
          IconButton(
            key: readingListReorderToggleKey,
            tooltip: _reorderMode ? '完成排序' : '排序清单',
            onPressed: canReorder
                ? () {
                    setState(() {
                      _reorderMode = !_reorderMode;
                    });
                  }
                : null,
            icon: Icon(_reorderMode ? Icons.check : Icons.sort),
          ),
          TextButton(
            key: favoriteImportEntryKey,
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              minimumSize: const Size(0, 36),
            ),
            onPressed: _openFavoriteImport,
            child: compactActions
                ? const Tooltip(
                    message: '导入外部收藏',
                    child: Icon(Icons.file_download_outlined),
                  )
                : const Text('导入外部收藏'),
          ),
        ],
      ),
      body: SafeArea(child: CustomScrollView(slivers: _buildSlivers(context))),
    );
  }

  List<Widget> _buildSlivers(BuildContext context) {
    final slivers = <Widget>[
      if (!_importVisible)
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
          sliver: SliverToBoxAdapter(child: _buildPinnedEntriesCard(context)),
        ),
      SliverPadding(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
        sliver: SliverToBoxAdapter(
          child: _importVisible
              ? _buildImportCard(context)
              : _buildIntroCard(context),
        ),
      ),
    ];

    final previewWorks = _previewWorks;
    if (_importVisible && previewWorks != null && previewWorks.isNotEmpty) {
      slivers.add(
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          sliver: SliverList(
            delegate: SliverChildBuilderDelegate(
              (context, index) => _buildWorkRow(
                context,
                previewWorks[index],
                openWork: widget.openWorkForTest,
                order: index + 1,
                showDivider: index < previewWorks.length - 1,
              ),
              childCount: previewWorks.length,
            ),
          ),
        ),
      );
    }

    slivers.add(
      SliverPadding(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 6),
        sliver: SliverToBoxAdapter(child: _buildSavedHeader(context)),
      ),
    );

    if (_loadingLists) {
      slivers.add(
        const SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Center(child: CircularProgressIndicator()),
          ),
        ),
      );
    } else if (_listsError != null) {
      slivers.add(
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
          sliver: SliverToBoxAdapter(child: _buildLoadErrorCard(context)),
        ),
      );
    } else if (_lists.isEmpty) {
      slivers.add(
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
          sliver: SliverToBoxAdapter(child: _buildEmptyListsCard(context)),
        ),
      );
    } else {
      final visibleLists = _filteredLists;
      if (visibleLists.isEmpty) {
        slivers.add(
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
            sliver: SliverToBoxAdapter(
              child: _buildNoSearchResultCard(context),
            ),
          ),
        );
      } else if (_reorderMode && _searchQuery.trim().isEmpty) {
        slivers.add(
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
            sliver: SliverReorderableList(
              itemCount: visibleLists.length,
              onReorder: (oldIndex, newIndex) {
                unawaited(_onReorderLists(oldIndex, newIndex));
              },
              itemBuilder: (context, index) => _buildSavedListCard(
                context,
                visibleLists[index],
                reorderIndex: index,
              ),
            ),
          ),
        );
      } else {
        slivers.add(
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
            sliver: SliverList(
              delegate: SliverChildBuilderDelegate(
                (context, index) =>
                    _buildSavedListCard(context, visibleLists[index]),
                childCount: visibleLists.length,
              ),
            ),
          ),
        );
      }
    }
    return slivers;
  }

  Widget _buildPinnedEntriesCard(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurface.withValues(alpha: 0.68);
    final dividerColor = theme.colorScheme.outlineVariant.withValues(
      alpha: 0.45,
    );
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _buildPinnedEntryRow(
            context,
            key: shelfListsReadLaterEntryKey,
            icon: Icons.bookmark_border,
            title: '稍后再看',
            iconColor: theme.colorScheme.primary,
            chevronColor: muted,
            onTap: _openReadLater,
          ),
          Divider(height: 1, indent: 12, endIndent: 12, color: dividerColor),
          _buildPinnedEntryRow(
            context,
            key: shelfListsTagsEntryKey,
            icon: Icons.label_outline,
            title: '标签整理',
            iconColor: theme.colorScheme.secondary,
            chevronColor: muted,
            onTap: _openTagCollections,
          ),
          Divider(height: 1, indent: 12, endIndent: 12, color: dividerColor),
          _buildPinnedEntryRow(
            context,
            key: shelfListsCreatorWatchEntryKey,
            icon: Icons.people_outline,
            title: '画师关注',
            iconColor: theme.colorScheme.primary,
            chevronColor: muted,
            onTap: _openCreatorWatch,
          ),
          Divider(height: 1, indent: 12, endIndent: 12, color: dividerColor),
          _buildPinnedEntryRow(
            context,
            key: shelfListsDiscoveryEntryKey,
            icon: Icons.explore_outlined,
            title: '个性发现',
            iconColor: theme.colorScheme.primary,
            chevronColor: muted,
            onTap: _openRecommendDiscovery,
          ),
        ],
      ),
    );
  }

  Widget _buildPinnedEntryRow(
    BuildContext context, {
    required Key key,
    required IconData icon,
    required String title,
    required Color iconColor,
    required Color chevronColor,
    required VoidCallback onTap,
  }) {
    final theme = Theme.of(context);
    return ListTile(
      key: key,
      contentPadding: const EdgeInsets.fromLTRB(12, 0, 8, 0),
      minLeadingWidth: 0,
      horizontalTitleGap: 10,
      leading: Icon(icon, size: 20, color: iconColor),
      title: Text(
        title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.titleSmall?.copyWith(
          fontWeight: FontWeight.w600,
        ),
      ),
      trailing: Icon(Icons.chevron_right, size: 20, color: chevronColor),
      onTap: onTap,
    );
  }

  Widget _buildIntroCard(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        child: Row(
          children: [
            Expanded(
              child: Text(
                '分享清单',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(width: 8),
            FilledButton.icon(
              key: readingListImportButtonKey,
              onPressed: () {
                setState(() {
                  _importVisible = true;
                });
              },
              icon: const Icon(Icons.content_paste_outlined, size: 18),
              label: const Text('导入分享'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildImportCard(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final muted = colorScheme.onSurface.withValues(alpha: 0.68);
    final previewWorks = _previewWorks;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '导入分享',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                TextButton(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                  ),
                  onPressed: () {
                    setState(() {
                      _importVisible = false;
                    });
                  },
                  child: const Text('收起'),
                ),
              ],
            ),
            const SizedBox(height: 2),
            TextField(
              key: readingListImportFieldKey,
              controller: _importController,
              maxLines: 1,
              autocorrect: false,
              enableSuggestions: false,
              keyboardType: TextInputType.text,
              textInputAction: TextInputAction.done,
              style: theme.textTheme.bodySmall,
              onChanged: _onFieldChanged,
              decoration: const InputDecoration(
                labelText: '分享文本',
                hintText: 'WNACG1:...',
                border: OutlineInputBorder(),
                isDense: true,
                contentPadding: EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 10,
                ),
              ),
            ),
            const SizedBox(height: 8),
            FilledButton.icon(
              key: readingListPasteAndViewKey,
              onPressed: _pasteBusy ? null : () => unawaited(_pasteAndView()),
              icon: _pasteBusy
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.content_paste_outlined),
              label: const Text('粘贴并查看'),
            ),
            const SizedBox(height: 6),
            Text(
              '仅在本机解析并保存，不上传；点按后才读取剪贴板。',
              style: theme.textTheme.bodySmall?.copyWith(color: muted),
            ),
            if (_previewError != null) ...[
              const SizedBox(height: 8),
              Text(
                _previewError!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.error,
                ),
              ),
            ],
            if (_listsError != null) ...[
              const SizedBox(height: 8),
              Text(
                '清单数据异常，修复前无法保存或删除。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.error,
                ),
              ),
            ],
            if (previewWorks != null) ...[
              const Divider(height: 20),
              _buildPreviewSummary(context, previewWorks),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildPreviewSummary(BuildContext context, List<SharedWork> works) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurface.withValues(alpha: 0.72);
    final saved = _previewSavedId != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          works.isEmpty ? '分享内容中没有作品' : '本地预览：${works.length} 部作品',
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        if (works.isNotEmpty) ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              OutlinedButton.icon(
                key: readingListCopyPreviewKey,
                onPressed: _copyBusy ? null : () => unawaited(_copyPreview()),
                icon: const Icon(Icons.copy, size: 18),
                label: const Text('复制分享'),
              ),
              OutlinedButton.icon(
                key: readingListPreviewBatchDownloadKey,
                onPressed: () => unawaited(_batchDownloadPreview(works)),
                icon: const Icon(Icons.download_outlined, size: 18),
                label: const Text('批量下载'),
              ),
              FilledButton.icon(
                key: readingListSavePreviewKey,
                onPressed: (!saved && !_saving && _storageReady)
                    ? () => unawaited(_savePreview())
                    : null,
                icon: const Icon(Icons.save, size: 18),
                label: Text(_saving ? '保存中…' : '保存为阅读清单'),
              ),
            ],
          ),
          if (saved) ...[
            const SizedBox(height: 6),
            Text(
              '已保存到我的清单',
              style: theme.textTheme.bodySmall?.copyWith(color: muted),
            ),
          ],
        ],
      ],
    );
  }

  Widget _buildSavedHeader(BuildContext context) {
    final theme = Theme.of(context);
    final ready = !_loadingLists && _listsError == null;
    final filteredCount = _filteredLists.length;
    final isSearching = _searchQuery.trim().isNotEmpty;
    final title = ready
        ? (isSearching
              ? '已保存的清单（$filteredCount/${_lists.length}）'
              : '已保存的清单（${_lists.length}）')
        : '已保存的清单';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (ready && _lists.isNotEmpty && (!_importVisible || isSearching)) ...[
          TextField(
            key: readingListSearchFieldKey,
            controller: _searchController,
            textInputAction: TextInputAction.search,
            onChanged: (value) {
              setState(() {
                _searchQuery = value;
                if (value.trim().isNotEmpty && _reorderMode) {
                  _reorderMode = false;
                }
              });
            },
            decoration: InputDecoration(
              hintText: '搜索清单名称或作品',
              prefixIcon: const Icon(Icons.search, size: 20),
              suffixIcon: _searchQuery.isNotEmpty
                  ? IconButton(
                      tooltip: '清空搜索',
                      onPressed: () {
                        _searchController.clear();
                        setState(() {
                          _searchQuery = '';
                        });
                      },
                      icon: const Icon(Icons.clear, size: 18),
                    )
                  : null,
              isDense: true,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 10,
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
          ),
          const SizedBox(height: 10),
        ],
        Row(
          children: [
            Expanded(
              child: Text(
                title,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (_reorderMode)
              Text(
                '拖动左侧图标排序',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.primary,
                ),
              ),
          ],
        ),
      ],
    );
  }

  Widget _buildNoSearchResultCard(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurface.withValues(alpha: 0.68);
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
        child: Text(
          '没有匹配的阅读清单',
          style: theme.textTheme.bodyMedium?.copyWith(color: muted),
        ),
      ),
    );
  }

  Widget _buildLoadErrorCard(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final muted = colorScheme.onSurface.withValues(alpha: 0.72);
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.error_outline, color: colorScheme.error, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '暂时无法读取清单',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(_listsError!, style: theme.textTheme.bodySmall),
            const SizedBox(height: 4),
            Text(
              '现有本机数据不会被覆盖。',
              style: theme.textTheme.bodySmall?.copyWith(color: muted),
            ),
            const SizedBox(height: 8),
            FilledButton(
              key: readingListRetryLoadKey,
              onPressed: () => unawaited(_loadLists()),
              child: const Text('重试'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyListsCard(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        child: Text(
          '还没有保存的清单',
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }

  Widget _buildSavedListCard(
    BuildContext context,
    SavedReadingList list, {
    int? reorderIndex,
  }) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurface.withValues(alpha: 0.68);
    final actionsEnabled = !_deleting && !_mutatingList;
    return Card(
      key: readingListSavedCardKey(list.id),
      margin: const EdgeInsets.only(bottom: 8),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: actionsEnabled
                ? () => unawaited(_openSavedList(list))
                : null,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
              child: Row(
                children: [
                  if (reorderIndex != null) ...[
                    ReorderableDragStartListener(
                      key: readingListDragHandleKey(list.id),
                      index: reorderIndex,
                      child: Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: Icon(
                          Icons.drag_indicator,
                          size: 20,
                          color: muted,
                        ),
                      ),
                    ),
                  ],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          list.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          list.batchMeta != null &&
                                  list.batchMeta!.batchLabel.isNotEmpty
                              ? '${list.works.length} 部作品 · ${list.batchMeta!.batchLabel}'
                              : '${list.works.length} 部作品',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: muted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    key: readingListRenameSavedKey(list.id),
                    tooltip: '重命名',
                    visualDensity: VisualDensity.compact,
                    onPressed: (actionsEnabled && _storageReady)
                        ? () => unawaited(_promptRenameList(list))
                        : null,
                    icon: Icon(Icons.edit_outlined, size: 18, color: muted),
                  ),
                  Icon(Icons.chevron_right, size: 20, color: muted),
                ],
              ),
            ),
          ),
          Divider(
            height: 1,
            indent: 12,
            endIndent: 12,
            color: theme.colorScheme.outlineVariant.withValues(alpha: 0.45),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
            child: Wrap(
              spacing: 4,
              runSpacing: 0,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                OutlinedButton(
                  key: readingListViewSavedKey(list.id),
                  onPressed: actionsEnabled
                      ? () => unawaited(_openSavedList(list))
                      : null,
                  child: const Text('查看'),
                ),
                OutlinedButton.icon(
                  key: readingListCopySavedKey(list.id),
                  onPressed:
                      (_copyBusy || !actionsEnabled || list.works.isEmpty)
                      ? null
                      : () => unawaited(_copy(list.works)),
                  icon: const Icon(Icons.copy, size: 18),
                  label: const Text('复制分享'),
                ),
                OutlinedButton.icon(
                  key: readingListSavedBatchDownloadKey(list.id),
                  onPressed: (!actionsEnabled || list.items.isEmpty)
                      ? null
                      : () => unawaited(_batchDownloadSavedList(list)),
                  icon: const Icon(Icons.download_outlined, size: 18),
                  label: const Text('批量下载'),
                ),
                FilledButton.tonalIcon(
                  key: readingListImportSavedKey(list.id),
                  onPressed: (!actionsEnabled || list.items.isEmpty)
                      ? null
                      : () => unawaited(
                          openReadingListFavoriteImport(
                            context,
                            works: list.items,
                            listName: list.name,
                          ),
                        ),
                  icon: const Icon(Icons.star_outline, size: 18),
                  label: const Text('一键导入收藏'),
                ),
                TextButton(
                  key: readingListDeleteSavedKey(list.id),
                  onPressed: (!actionsEnabled || !_storageReady)
                      ? null
                      : () => unawaited(_confirmRemove(list)),
                  child: const Text('删除'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Shared lightweight work row for preview and saved-list details.
Widget _buildWorkRow(
  BuildContext context,
  SharedWork work, {
  required ReadingListWorkOpener? openWork,
  int? order,
  bool showDivider = true,
}) {
  final theme = Theme.of(context);
  final muted = theme.colorScheme.onSurface.withValues(alpha: 0.68);
  final row = ListTile(
    key: readingListWorkKey(work.id),
    contentPadding: const EdgeInsets.fromLTRB(12, 2, 4, 2),
    minLeadingWidth: 0,
    leading: order == null
        ? null
        : ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 22),
            child: Text(
              '$order',
              maxLines: 1,
              softWrap: false,
              textAlign: TextAlign.center,
              style: theme.textTheme.labelMedium?.copyWith(
                color: muted,
                letterSpacing: 0,
              ),
            ),
          ),
    title: Text(
      work.title,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: theme.textTheme.bodyLarge,
    ),
    trailing: Icon(Icons.chevron_right, size: 20, color: muted),
    onTap: () => _openSharedWork(context, work, openWork),
  );
  if (!showDivider) {
    return row;
  }
  return Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      row,
      Divider(
        height: 1,
        indent: 12,
        endIndent: 12,
        color: theme.colorScheme.outlineVariant.withValues(alpha: 0.45),
      ),
    ],
  );
}

class _SavedReadingListDetailPage extends StatefulWidget {
  const _SavedReadingListDetailPage({
    required this.list,
    required this.store,
    this.clipboardWriterForTest,
    this.openWorkForTest,
    this.batchDownloadStatusLookupForTest,
    this.batchDownloadPusherForTest,
    this.networkPolicyForTest,
    this.coverHydratorForTest,
    this.enableRemoteCoverHydration = true,
    this.onListChanged,
  });

  final SavedReadingList list;
  final ReadingListStore store;
  final ReadingListClipboardWriter? clipboardWriterForTest;
  final ReadingListWorkOpener? openWorkForTest;
  final BatchDownloadStatusLookup? batchDownloadStatusLookupForTest;
  final BatchDownloadPusher? batchDownloadPusherForTest;
  final FeedNetworkPolicy? networkPolicyForTest;
  final UnifiedCoverHydrator? coverHydratorForTest;
  final bool enableRemoteCoverHydration;
  final ValueChanged<SavedReadingList>? onListChanged;

  @override
  State<_SavedReadingListDetailPage> createState() =>
      _SavedReadingListDetailPageState();
}

class _SavedReadingListDetailPageState
    extends State<_SavedReadingListDetailPage> {
  final TextEditingController _searchController = TextEditingController();
  late SavedReadingList _list;
  bool _mutating = false;
  bool _reorderMode = false;
  bool _searchVisible = false;
  String _searchQuery = '';
  final Map<
    String,
    ({SavedReadingList list, ReadingListWorkEntry removed, int index})
  >
  _pendingDismissResults =
      <
        String,
        ({SavedReadingList list, ReadingListWorkEntry removed, int index})
      >{};

  @override
  void initState() {
    super.initState();
    _list = widget.list;
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  List<ReadingListWorkEntry> get _filteredItems {
    final query = _searchQuery.trim().toLowerCase();
    if (query.isEmpty) {
      return _list.items;
    }
    return _list.items
        .where(
          (item) =>
              item.title.toLowerCase().contains(query) ||
              item.id.toString().contains(query),
        )
        .toList(growable: false);
  }

  Future<void> _promptRename() async {
    if (_mutating) {
      return;
    }
    final name = await _showListNameDialog(
      context,
      title: '重命名清单',
      initialValue: _list.name,
      confirmLabel: '保存',
    );
    if (name == null || name == _list.name || !mounted) {
      return;
    }
    setState(() {
      _mutating = true;
    });
    try {
      final updated = await widget.store.renameList(_list.id, name);
      widget.onListChanged?.call(updated);
      if (!mounted) {
        return;
      }
      setState(() {
        _list = updated;
      });
      _showFeedback(context, '已重命名为「${updated.name}」');
    } on FormatException catch (error) {
      if (mounted) {
        _showFeedback(context, _formatReason(error) ?? '重命名失败，请重试');
      }
    } catch (_) {
      if (mounted) {
        _showFeedback(context, '重命名失败，请重试');
      }
    } finally {
      if (mounted) {
        setState(() {
          _mutating = false;
        });
      }
    }
  }

  Future<void> _promptAddWork() async {
    if (_mutating) {
      return;
    }
    final input = await _showAddWorkDialog(context);
    if (input == null || !mounted) {
      return;
    }
    setState(() {
      _mutating = true;
    });
    try {
      final result = await widget.store.addWorkToList(
        _list.id,
        ReadingListWorkEntry(
          id: input.id,
          title: input.title,
          sourceHost: canonicalizeReadingListHost(_safeCurrentHost()),
        ),
      );
      widget.onListChanged?.call(result.list);
      if (!mounted) {
        return;
      }
      setState(() {
        _list = result.list;
      });
      _showFeedback(
        context,
        result.addedCount > 0
            ? '已添加「${input.title}」'
            : '「${input.title}」已在清单中（已合并）',
      );
    } on FormatException catch (error) {
      if (mounted) {
        _showFeedback(context, _formatReason(error) ?? '添加失败，请重试');
      }
    } catch (_) {
      if (mounted) {
        _showFeedback(context, '添加失败，请重试');
      }
    } finally {
      if (mounted) {
        setState(() {
          _mutating = false;
        });
      }
    }
  }

  Future<void> _onReorderWorks(int oldIndex, int newIndex) async {
    if (_mutating || _list.items.length < 2) {
      return;
    }
    var targetIndex = newIndex;
    if (targetIndex > oldIndex) {
      targetIndex -= 1;
    }
    if (oldIndex == targetIndex ||
        oldIndex < 0 ||
        oldIndex >= _list.items.length ||
        targetIndex < 0 ||
        targetIndex >= _list.items.length) {
      return;
    }
    final previous = _list;
    final nextItems = List<ReadingListWorkEntry>.of(previous.items);
    final moved = nextItems.removeAt(oldIndex);
    nextItems.insert(targetIndex, moved);
    setState(() {
      _list = SavedReadingList(
        id: previous.id,
        name: previous.name,
        works: nextItems.map((item) => item.toSharedWork()).toList(),
        items: nextItems,
        batchMeta: previous.batchMeta,
      );
      _mutating = true;
    });
    try {
      final saved = await widget.store.reorderWorks(
        previous.id,
        nextItems.map((item) => item.compositeKey).toList(growable: false),
      );
      widget.onListChanged?.call(saved);
      if (!mounted) {
        return;
      }
      setState(() {
        _list = saved;
      });
    } on FormatException catch (error) {
      if (mounted) {
        setState(() {
          _list = previous;
        });
        _showFeedback(context, _formatReason(error) ?? '保存顺序失败，请重试');
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _list = previous;
        });
        _showFeedback(context, '保存顺序失败，请重试');
      }
    } finally {
      if (mounted) {
        setState(() {
          _mutating = false;
        });
      }
    }
  }

  Future<void> _batchDownloadList() async {
    if (_list.items.isEmpty) {
      return;
    }
    final comics = _workEntriesToCompatibleComics(_list.items);
    if (comics.isEmpty) {
      _showFeedback(context, '当前站点与清单来源站点不匹配，无法批量下载');
      return;
    }
    await confirmAndEnqueueBatchDownload(
      context,
      comics: comics,
      sourceLabel: _list.name,
      statusLookupForTest: widget.batchDownloadStatusLookupForTest,
      pushToDownloadsForTest: widget.batchDownloadPusherForTest,
      networkPolicyForTest: widget.networkPolicyForTest,
    );
  }

  Future<({SavedReadingList list, ReadingListWorkEntry removed, int index})?>
  _removeWorkFromStore(ReadingListWorkEntry entry) async {
    if (_mutating) {
      return null;
    }
    setState(() {
      _mutating = true;
    });
    try {
      final result = await widget.store.removeWork(
        _list.id,
        entry.id,
        sourceHost: entry.sourceHost.isEmpty ? null : entry.sourceHost,
      );
      if (result == null && mounted) {
        _showFeedback(context, '条目已不存在');
      }
      return result;
    } on FormatException catch (error) {
      if (mounted) {
        _showFeedback(context, _formatReason(error) ?? '删除失败，请重试');
      }
      return null;
    } catch (_) {
      if (mounted) {
        _showFeedback(context, '删除失败，请重试');
      }
      return null;
    } finally {
      if (mounted) {
        setState(() {
          _mutating = false;
        });
      }
    }
  }

  void _applyRemovalResult(
    ({SavedReadingList list, ReadingListWorkEntry removed, int index}) result, {
    bool notifyParent = true,
  }) {
    if (notifyParent) {
      widget.onListChanged?.call(result.list);
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _list = result.list;
    });
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null || !messenger.mounted) {
      return;
    }
    messenger
      ..clearSnackBars()
      ..removeCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            '已删除「${result.removed.title}」',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          duration: const Duration(seconds: 4),
          persist: false,
          action: SnackBarAction(
            key: readingListUndoDeleteKey,
            label: '撤销',
            onPressed: () =>
                unawaited(_undoDelete(result.removed, result.index)),
          ),
        ),
      );
  }

  Future<void> _deleteByButton(ReadingListWorkEntry entry) async {
    final result = await _removeWorkFromStore(entry);
    if (result != null) {
      _applyRemovalResult(result);
    }
  }

  Future<void> _undoDelete(ReadingListWorkEntry removed, int index) async {
    if (!mounted || _mutating) {
      return;
    }
    setState(() {
      _mutating = true;
    });
    try {
      final restored = await widget.store.restoreWork(
        _list.id,
        removed,
        index: index,
      );
      widget.onListChanged?.call(restored);
      if (!mounted) {
        return;
      }
      setState(() {
        _list = restored;
      });
      _showFeedback(context, '已恢复「${removed.title}」');
    } on FormatException catch (error) {
      if (mounted) {
        _showFeedback(context, _formatReason(error) ?? '撤销失败，请重试');
      }
    } catch (_) {
      if (mounted) {
        _showFeedback(context, '撤销失败，请重试');
      }
    } finally {
      if (mounted) {
        setState(() {
          _mutating = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurface.withValues(alpha: 0.68);
    final allItems = _list.items;
    final items = _filteredItems;
    final batchLabel = _list.batchMeta?.batchLabel ?? '';
    final canReorder = allItems.length > 1 && _searchQuery.trim().isEmpty;

    Widget buildHeader() {
      return Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      '${allItems.length} 部作品',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    OutlinedButton.icon(
                      key: readingListDetailCopyKey,
                      onPressed: allItems.isEmpty
                          ? null
                          : () => unawaited(
                              _copyWorks(
                                context,
                                _list.works,
                                writer: widget.clipboardWriterForTest,
                              ),
                            ),
                      icon: const Icon(Icons.copy, size: 18),
                      label: const Text('复制分享'),
                    ),
                    OutlinedButton.icon(
                      key: readingListDetailBatchDownloadKey,
                      onPressed: allItems.isEmpty
                          ? null
                          : () => unawaited(_batchDownloadList()),
                      icon: const Icon(Icons.download_outlined, size: 18),
                      label: const Text('批量下载'),
                    ),
                    FilledButton.icon(
                      key: batchFavoriteEntryKey,
                      onPressed: allItems.isEmpty
                          ? null
                          : () => unawaited(
                              openReadingListFavoriteImport(
                                context,
                                works: _list.items,
                                listName: _list.name,
                              ),
                            ),
                      icon: const Icon(Icons.star_outline, size: 18),
                      label: const Text('一键导入收藏'),
                    ),
                  ],
                ),
                if (batchLabel.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    '批次：$batchLabel',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(color: muted),
                  ),
                ],
                if (allItems.isNotEmpty &&
                    (_searchVisible || _searchQuery.isNotEmpty)) ...[
                  const SizedBox(height: 10),
                  TextField(
                    key: readingListDetailSearchFieldKey,
                    controller: _searchController,
                    textInputAction: TextInputAction.search,
                    onChanged: (value) {
                      setState(() {
                        _searchQuery = value;
                        if (value.trim().isNotEmpty && _reorderMode) {
                          _reorderMode = false;
                        }
                      });
                    },
                    decoration: InputDecoration(
                      hintText: '搜索清单内作品标题或编号',
                      prefixIcon: const Icon(Icons.search, size: 18),
                      suffixIcon: _searchQuery.isNotEmpty
                          ? IconButton(
                              tooltip: '清空搜索',
                              onPressed: () {
                                _searchController.clear();
                                setState(() {
                                  _searchQuery = '';
                                });
                              },
                              icon: const Icon(Icons.clear, size: 18),
                            )
                          : null,
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(_list.name, overflow: TextOverflow.ellipsis),
        actions: [
          if (allItems.isNotEmpty)
            IconButton(
              key: readingListDetailSearchToggleKey,
              tooltip: _searchVisible ? '关闭搜索' : '搜索作品',
              onPressed: () {
                setState(() {
                  _searchVisible = !_searchVisible;
                  if (!_searchVisible && _searchQuery.isNotEmpty) {
                    _searchController.clear();
                    _searchQuery = '';
                  }
                });
              },
              icon: Icon(_searchVisible ? Icons.search_off : Icons.search),
            ),
          IconButton(
            key: readingListDetailRenameKey,
            tooltip: '重命名',
            onPressed: _mutating ? null : () => unawaited(_promptRename()),
            icon: const Icon(Icons.edit_outlined),
          ),
          IconButton(
            key: readingListDetailAddWorkKey,
            tooltip: '添加作品',
            onPressed: _mutating ? null : () => unawaited(_promptAddWork()),
            icon: const Icon(Icons.add),
          ),
          IconButton(
            key: readingListDetailReorderToggleKey,
            tooltip: _reorderMode ? '完成排序' : '排序作品',
            onPressed: canReorder
                ? () {
                    setState(() {
                      _reorderMode = !_reorderMode;
                    });
                  }
                : null,
            icon: Icon(_reorderMode ? Icons.check : Icons.swap_vert),
          ),
        ],
      ),
      body: SafeArea(
        child: _reorderMode && canReorder
            ? ReorderableListView.builder(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
                header: buildHeader(),
                buildDefaultDragHandles: false,
                itemCount: allItems.length,
                onReorder: (oldIndex, newIndex) {
                  unawaited(_onReorderWorks(oldIndex, newIndex));
                },
                itemBuilder: (context, index) {
                  final entry = allItems[index];
                  return Padding(
                    key: ValueKey<String>('reorder_${entry.compositeKey}'),
                    padding: const EdgeInsets.only(bottom: 8),
                    child: _buildWorkCard(context, entry, reorderIndex: index),
                  );
                },
              )
            : ListView.builder(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
                itemCount: items.isEmpty ? 2 : items.length + 1,
                itemBuilder: (context, index) {
                  if (index == 0) {
                    return buildHeader();
                  }
                  if (items.isEmpty) {
                    return Card(
                      key: readingListDetailEmptyKey,
                      margin: EdgeInsets.zero,
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Text(
                          allItems.isEmpty
                              ? '清单已空。可点击右上角“+”添加作品，或从推荐结果重新保存。'
                              : '没有匹配的作品',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: muted,
                          ),
                        ),
                      ),
                    );
                  }
                  final entry = items[index - 1];
                  return _buildSwipeableWorkCard(context, entry);
                },
              ),
      ),
    );
  }

  Widget _buildSwipeableWorkCard(
    BuildContext context,
    ReadingListWorkEntry entry,
  ) {
    final cs = Theme.of(context).colorScheme;
    final swipeId = entry.compositeKey;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Dismissible(
        key: readingListWorkSwipeKey(_list.id, swipeId),
        direction: DismissDirection.horizontal,
        background: _buildSwipeDeleteBg(cs, alignStart: true),
        secondaryBackground: _buildSwipeDeleteBg(cs, alignStart: false),
        confirmDismiss: (_) async {
          final result = await _removeWorkFromStore(entry);
          if (result == null) {
            return false;
          }
          _pendingDismissResults[swipeId] = result;
          // Notify parent immediately once persistence succeeds so popping
          // during the exit animation never leaves the parent count stale.
          widget.onListChanged?.call(result.list);
          return true;
        },
        onDismissed: (_) {
          final result = _pendingDismissResults.remove(swipeId);
          if (result != null) {
            _applyRemovalResult(result, notifyParent: false);
          }
        },
        child: _buildWorkCard(context, entry),
      ),
    );
  }

  Widget _buildSwipeDeleteBg(ColorScheme cs, {required bool alignStart}) {
    return Container(
      decoration: BoxDecoration(
        color: cs.errorContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      alignment: alignStart ? Alignment.centerLeft : Alignment.centerRight,
      padding: const EdgeInsets.symmetric(horizontal: 18),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!alignStart) ...[
            Text(
              '删除',
              style: TextStyle(
                color: cs.onErrorContainer,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(width: 6),
          ],
          Icon(Icons.delete_outline, color: cs.onErrorContainer),
          if (alignStart) ...[
            const SizedBox(width: 6),
            Text(
              '删除',
              style: TextStyle(
                color: cs.onErrorContainer,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildWorkCard(
    BuildContext context,
    ReadingListWorkEntry entry, {
    int? reorderIndex,
  }) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final muted = cs.onSurface.withValues(alpha: 0.68);
    final metaParts = <String>[
      if (entry.pageCount != null && entry.pageCount! > 0)
        '${entry.pageCount} 页',
      if (entry.listedDate != null && entry.listedDate!.isNotEmpty)
        entry.listedDate!,
      if (entry.sourceHost.isNotEmpty) entry.sourceHost,
    ];
    return Card(
      key: readingListWorkKey(entry.id),
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: reorderIndex != null
            ? null
            : () => _openWorkEntry(context, entry, widget.openWorkForTest),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 86),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 8, 4, 8),
            child: Row(
              children: [
                if (reorderIndex != null)
                  ReorderableDragStartListener(
                    index: reorderIndex,
                    child: Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: Icon(Icons.drag_indicator, size: 20, color: muted),
                    ),
                  ),
                _buildWorkCover(context, entry),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        entry.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                          height: 1.25,
                        ),
                      ),
                      if (metaParts.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          metaParts.join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: muted,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (reorderIndex == null)
                  IconButton(
                    key: readingListWorkDeleteKey(entry.id),
                    tooltip: '删除',
                    onPressed: _mutating
                        ? null
                        : () => unawaited(_deleteByButton(entry)),
                    icon: Icon(Icons.delete_outline, color: muted),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildWorkCover(BuildContext context, ReadingListWorkEntry entry) {
    return UnifiedComicCover(
      comicId: entry.id,
      coverUrl: entry.cover,
      width: 52,
      height: 70,
      placeholderIcon: Icons.menu_book_outlined,
      placeholderIconSize: 22,
      enableLocalDbLookup: widget.enableRemoteCoverHydration,
      enableRemoteHydration: widget.enableRemoteCoverHydration,
      hydrator: widget.coverHydratorForTest,
      onCoverHydrated: (hydratedUrl) {
        unawaited(_persistHydratedCover(entry, hydratedUrl));
      },
    );
  }

  Future<void> _persistHydratedCover(
    ReadingListWorkEntry entry,
    String hydratedUrl,
  ) async {
    try {
      final updated = await widget.store.updateWorkCover(
        _list.id,
        entry.id,
        hydratedUrl,
        sourceHost: entry.sourceHost.isEmpty ? null : entry.sourceHost,
      );
      if (updated == null || !mounted) {
        return;
      }
      widget.onListChanged?.call(updated);
      setState(() {
        _list = updated;
      });
    } catch (_) {
      // Best-effort metadata cache write-back; keep rendered cover intact.
    }
  }
}

void _openWorkEntry(
  BuildContext context,
  ReadingListWorkEntry entry,
  ReadingListWorkOpener? opener,
) {
  if (opener != null) {
    opener(context, entry.toSharedWork());
    return;
  }
  unawaited(
    Navigator.of(context).push<void>(
      _pageRoute<void>(
        context,
        ComicInfoScreen(
          ComicSimple(
            id: entry.id,
            cover: entry.cover,
            title: entry.title,
            favouriteId: 0,
            pageCount: entry.pageCount,
          ),
        ),
      ),
    ),
  );
}

Future<void> _copyWorks(
  BuildContext context,
  Iterable<SharedWork> works, {
  ReadingListClipboardWriter? writer,
}) async {
  final String payload;
  try {
    payload = encodeReadingList(works);
  } catch (error) {
    if (context.mounted) {
      _showFeedback(context, _formatReason(error) ?? '复制失败，请检查阅读列表');
    }
    return;
  }
  try {
    await (writer ?? _writeClipboard)(payload);
  } catch (_) {
    if (context.mounted) {
      _showFeedback(context, '复制失败，请重试');
    }
    return;
  }
  if (!context.mounted) {
    return;
  }
  _showFeedback(context, '已复制到剪贴板');
}

Future<void> _writeClipboard(String text) async {
  await Clipboard.setData(ClipboardData(text: text));
}

void _openSharedWork(
  BuildContext context,
  SharedWork work,
  ReadingListWorkOpener? opener,
) {
  if (opener != null) {
    opener(context, work);
    return;
  }
  unawaited(
    Navigator.of(context).push<void>(
      _pageRoute<void>(
        context,
        ComicInfoScreen(
          ComicSimple(
            id: work.id,
            cover: '',
            title: work.title,
            favouriteId: 0,
          ),
        ),
      ),
    ),
  );
}

Route<T> _pageRoute<T>(BuildContext context, Widget page) {
  final media = MediaQuery.maybeOf(context);
  final reduceMotion =
      media != null && (media.disableAnimations || media.accessibleNavigation);
  if (reduceMotion) {
    return PageRouteBuilder<T>(
      pageBuilder: (_, _, _) => page,
      transitionDuration: Duration.zero,
      reverseTransitionDuration: Duration.zero,
    );
  }
  return MaterialPageRoute<T>(builder: (_) => page);
}

void _showFeedback(BuildContext context, String message) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null || !messenger.mounted) {
    return;
  }
  messenger
    ..clearSnackBars()
    ..removeCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(message),
        duration: const Duration(seconds: 2),
        persist: false,
      ),
    );
}

String _safeCurrentHost() {
  try {
    return host;
  } catch (_) {
    return '';
  }
}

List<ComicSimple> _workEntriesToCompatibleComics(
  Iterable<ReadingListWorkEntry> entries,
) {
  final activeHost = _safeCurrentHost();
  final result = <ComicSimple>[];
  for (final entry in entries) {
    if (entry.sourceHost.isNotEmpty &&
        !readingListHostsCompatible(entry.sourceHost, activeHost)) {
      continue;
    }
    result.add(
      ComicSimple(
        id: entry.id,
        cover: entry.cover,
        title: entry.title,
        favouriteId: 0,
        pageCount: entry.pageCount,
      ),
    );
  }
  return result;
}

List<ComicSimple> _sharedWorksToCompatibleComics(Iterable<SharedWork> works) {
  final activeHost = _safeCurrentHost();
  final result = <ComicSimple>[];
  for (final work in works) {
    if (work.sourceHost.isNotEmpty &&
        !readingListHostsCompatible(work.sourceHost, activeHost)) {
      continue;
    }
    result.add(
      ComicSimple(id: work.id, cover: '', title: work.title, favouriteId: 0),
    );
  }
  return result;
}

Future<String?> _showListNameDialog(
  BuildContext context, {
  required String title,
  required String confirmLabel,
  String initialValue = '',
}) {
  return showDialog<String>(
    context: context,
    builder: (dialogContext) => _ListNameDialog(
      title: title,
      confirmLabel: confirmLabel,
      initialValue: initialValue,
    ),
  );
}

class _ListNameDialog extends StatefulWidget {
  final String title;
  final String confirmLabel;
  final String initialValue;

  const _ListNameDialog({
    required this.title,
    required this.confirmLabel,
    required this.initialValue,
  });

  @override
  State<_ListNameDialog> createState() => _ListNameDialogState();
}

class _ListNameDialogState extends State<_ListNameDialog> {
  late final TextEditingController _controller;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialValue);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _controller,
        autofocus: true,
        maxLength: ReadingListStore.maxNameLength,
        decoration: InputDecoration(
          labelText: '清单名称',
          hintText: '输入清单名称',
          errorText: _errorText,
          border: const OutlineInputBorder(),
          isDense: true,
        ),
        onChanged: (_) {
          if (_errorText != null) {
            setState(() {
              _errorText = null;
            });
          }
        },
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () {
            final trimmed = _controller.text.trim();
            if (trimmed.isEmpty) {
              setState(() {
                _errorText = '列表名称不能为空';
              });
              return;
            }
            if (trimmed.length > ReadingListStore.maxNameLength) {
              setState(() {
                _errorText = '列表名称过长';
              });
              return;
            }
            Navigator.of(context).pop(trimmed);
          },
          child: Text(widget.confirmLabel),
        ),
      ],
    );
  }
}

Future<({int id, String title})?> _showAddWorkDialog(BuildContext context) {
  return showDialog<({int id, String title})>(
    context: context,
    builder: (dialogContext) => const _AddWorkDialog(),
  );
}

class _AddWorkDialog extends StatefulWidget {
  const _AddWorkDialog();

  @override
  State<_AddWorkDialog> createState() => _AddWorkDialogState();
}

class _AddWorkDialogState extends State<_AddWorkDialog> {
  final TextEditingController _idController = TextEditingController();
  final TextEditingController _titleController = TextEditingController();
  String? _errorText;

  @override
  void dispose() {
    _idController.dispose();
    _titleController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('添加作品到清单'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _idController,
            autofocus: true,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              labelText: '作品编号（数字 ID）',
              hintText: '例如：12345',
              border: OutlineInputBorder(),
              isDense: true,
            ),
            onChanged: (_) {
              if (_errorText != null) {
                setState(() {
                  _errorText = null;
                });
              }
            },
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _titleController,
            decoration: InputDecoration(
              labelText: '作品标题',
              hintText: '输入作品标题',
              errorText: _errorText,
              border: const OutlineInputBorder(),
              isDense: true,
            ),
            onChanged: (_) {
              if (_errorText != null) {
                setState(() {
                  _errorText = null;
                });
              }
            },
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () {
            final parsedId = int.tryParse(_idController.text.trim());
            final title = _titleController.text.trim();
            if (parsedId == null || parsedId <= 0) {
              setState(() {
                _errorText = '请输入有效的正整数作品编号';
              });
              return;
            }
            if (title.isEmpty) {
              setState(() {
                _errorText = '作品标题不能为空';
              });
              return;
            }
            Navigator.of(context).pop((id: parsedId, title: title));
          },
          child: const Text('添加'),
        ),
      ],
    );
  }
}

String? _formatReason(Object error) {
  if (error is! FormatException) {
    return null;
  }
  final trimmed = error.message.trim();
  if (trimmed.isEmpty || trimmed.length > 120) {
    return null;
  }
  return trimmed;
}
