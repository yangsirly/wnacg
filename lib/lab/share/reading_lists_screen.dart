import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/shelf/shelf_screen.dart';
import 'package:wnacg/lab/discover/creator_watch_screen.dart';
import 'package:wnacg/lab/recommend/discovery_screen.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart'
    show labTagRecommendController;
import 'package:wnacg/screens/batch_favorite_screen.dart';
import 'package:wnacg/screens/comic_info_screen.dart';
import 'package:wnacg/screens/components/images.dart' show ComicImage;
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

Key readingListSavedCardKey(String id) => Key('READING_LIST_SAVED_CARD_$id');

Key readingListViewSavedKey(String id) => Key('READING_LIST_VIEW_SAVED_$id');

Key readingListCopySavedKey(String id) => Key('READING_LIST_COPY_SAVED_$id');

Key readingListImportSavedKey(String id) =>
    Key('READING_LIST_IMPORT_SAVED_$id');

Key readingListDeleteSavedKey(String id) =>
    Key('READING_LIST_DELETE_SAVED_$id');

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

  const ReadingListsScreen({
    super.key,
    this.showImport = false,
    @visibleForTesting this.storeForTest,
    @visibleForTesting this.clipboardWriterForTest,
    @visibleForTesting this.clipboardReaderForTest,
    @visibleForTesting this.openWorkForTest,
  });

  @override
  State<ReadingListsScreen> createState() => _ReadingListsScreenState();
}

class _ReadingListsScreenState extends State<ReadingListsScreen> {
  final TextEditingController _importController = TextEditingController();

  late bool _importVisible;
  bool _loadingLists = true;
  bool _saving = false;
  bool _pasteBusy = false;
  bool _copyBusy = false;
  bool _deleting = false;
  bool _fieldIsAutoPaste = false;
  int _inputRevision = 0;
  int _pasteRequestId = 0;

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

  Future<void> _openSavedList(SavedReadingList list) async {
    await Navigator.of(context).push<void>(
      _pageRoute<void>(
        context,
        _SavedReadingListDetailPage(
          list: list,
          store: _store,
          clipboardWriterForTest: widget.clipboardWriterForTest,
          openWorkForTest: widget.openWorkForTest,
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
    return Scaffold(
      key: readingListScreenKey,
      appBar: AppBar(
        title: const Text('我的清单', overflow: TextOverflow.ellipsis),
        actions: [
          TextButton(
            key: favoriteImportEntryKey,
            onPressed: _openFavoriteImport,
            child: const Text('导入外部收藏'),
          ),
        ],
      ),
      body: SafeArea(child: CustomScrollView(slivers: _buildSlivers(context))),
    );
  }

  List<Widget> _buildSlivers(BuildContext context) {
    final slivers = <Widget>[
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
      slivers.add(
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
          sliver: SliverList(
            delegate: SliverChildBuilderDelegate(
              (context, index) => _buildSavedListCard(context, _lists[index]),
              childCount: _lists.length,
            ),
          ),
        ),
      );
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
    final title = ready ? '已保存的清单（${_lists.length}）' : '已保存的清单';
    return Text(
      title,
      style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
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

  Widget _buildSavedListCard(BuildContext context, SavedReadingList list) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurface.withValues(alpha: 0.68);
    final actionsEnabled = !_deleting;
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
              padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
              child: Row(
                children: [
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
                  onPressed: (_copyBusy || !actionsEnabled)
                      ? null
                      : () => unawaited(_copy(list.works)),
                  icon: const Icon(Icons.copy, size: 18),
                  label: const Text('复制分享'),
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
    this.onListChanged,
  });

  final SavedReadingList list;
  final ReadingListStore store;
  final ReadingListClipboardWriter? clipboardWriterForTest;
  final ReadingListWorkOpener? openWorkForTest;
  final ValueChanged<SavedReadingList>? onListChanged;

  @override
  State<_SavedReadingListDetailPage> createState() =>
      _SavedReadingListDetailPageState();
}

class _SavedReadingListDetailPageState
    extends State<_SavedReadingListDetailPage> {
  late SavedReadingList _list;
  bool _mutating = false;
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
    final items = _list.items;
    final batchLabel = _list.batchMeta?.batchLabel ?? '';
    return Scaffold(
      appBar: AppBar(title: Text(_list.name, overflow: TextOverflow.ellipsis)),
      body: SafeArea(
        child: ListView.builder(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
          itemCount: items.isEmpty ? 2 : items.length + 1,
          itemBuilder: (context, index) {
            if (index == 0) {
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
                              '${items.length} 部作品',
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            OutlinedButton.icon(
                              key: readingListDetailCopyKey,
                              onPressed: items.isEmpty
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
                            FilledButton.icon(
                              key: batchFavoriteEntryKey,
                              onPressed: items.isEmpty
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
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: muted,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              );
            }
            if (items.isEmpty) {
              return Card(
                key: readingListDetailEmptyKey,
                margin: EdgeInsets.zero,
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(
                    '清单已空。可点击下方“撤销”恢复，或从推荐结果重新保存。',
                    style: theme.textTheme.bodyMedium?.copyWith(color: muted),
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

  Widget _buildWorkCard(BuildContext context, ReadingListWorkEntry entry) {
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
        onTap: () => _openWorkEntry(context, entry, widget.openWorkForTest),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 86),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 8, 4, 8),
            child: Row(
              children: [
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
    final cs = Theme.of(context).colorScheme;
    final url = entry.cover.trim();
    return ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: SizedBox(
        width: 52,
        height: 70,
        child: url.isEmpty
            ? DecoratedBox(
                decoration: BoxDecoration(color: cs.surfaceContainerHighest),
                child: Center(
                  child: Icon(
                    Icons.menu_book_outlined,
                    size: 22,
                    color: cs.onSurfaceVariant,
                  ),
                ),
              )
            : ComicImage(
                url: url,
                width: 52,
                height: 70,
                enableLongPressMenu: false,
                resizeToDisplay: true,
                cancelWhenInactive: true,
              ),
      ),
    );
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
