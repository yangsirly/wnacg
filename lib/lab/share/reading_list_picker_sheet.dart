import 'dart:async';

import 'package:flutter/material.dart';
import 'package:wnacg/basic/commons.dart' show defaultToast;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/screens/components/images.dart';

import 'reading_list_store.dart';

const Key readingListPickerSheetKey = Key('READING_LIST_PICKER_SHEET');
const Key readingListPickerCreateButtonKey = Key(
  'READING_LIST_PICKER_CREATE_BUTTON',
);
const Key readingListPickerDoneButtonKey = Key(
  'READING_LIST_PICKER_DONE_BUTTON',
);
const Key readingListPickerEmptyStateKey = Key(
  'READING_LIST_PICKER_EMPTY_STATE',
);
const Key readingListPickerErrorBannerKey = Key(
  'READING_LIST_PICKER_ERROR_BANNER',
);
const Key readingListPickerCreateDialogInputKey = Key(
  'READING_LIST_PICKER_CREATE_DIALOG_INPUT',
);
const Key readingListPickerCreateDialogConfirmKey = Key(
  'READING_LIST_PICKER_CREATE_DIALOG_CONFIRM',
);

Key readingListPickerRowKey(String listId) =>
    Key('READING_LIST_PICKER_ROW_$listId');

final RegExp _controlCharsPattern = RegExp(r'[\x00-\x1F\x7F]');

/// Summary of mutations committed by [showReadingListPickerSheet].
class ReadingListPickerResult {
  const ReadingListPickerResult({
    required this.addedCount,
    required this.removedCount,
    required this.createdCount,
    required this.membershipCount,
  });

  final int addedCount;
  final int removedCount;
  final int createdCount;
  final int membershipCount;

  bool get changed => addedCount > 0 || removedCount > 0 || createdCount > 0;
}

String _safeCurrentReadingListHost() {
  try {
    return host_config.activeHostOrNull() ?? host_config.host;
  } catch (_) {
    return '';
  }
}

String? _formatListedDate(DateTime? date) {
  if (date == null) {
    return null;
  }
  final y = date.year.toString().padLeft(4, '0');
  final m = date.month.toString().padLeft(2, '0');
  final d = date.day.toString().padLeft(2, '0');
  return '$y-$m-$d';
}

/// Builds a [ReadingListWorkEntry] from [comic] and optional cached [tags]
/// using the canonical current mirror host when [sourceHost] is omitted.
ReadingListWorkEntry buildReadingListWorkEntryFromComic(
  ComicSimple comic, {
  List<String> tags = const <String>[],
  String? sourceHost,
}) {
  final effectiveHost = canonicalizeReadingListHost(
    sourceHost ?? _safeCurrentReadingListHost(),
  );
  return ReadingListWorkEntry(
    id: comic.id,
    title: comic.title,
    cover: comic.cover,
    sourceHost: effectiveHost,
    pageCount: comic.pageCount,
    tags: tags,
    listedDate: _formatListedDate(comic.listedDate),
  );
}

/// Returns whether [list] contains [comicId] on a compatible host.
bool readingListContainsWork(
  SavedReadingList list,
  int comicId, {
  String? sourceHost,
}) {
  if (comicId <= 0) {
    return false;
  }
  final targetHost = canonicalizeReadingListHost(
    sourceHost ?? _safeCurrentReadingListHost(),
  );
  return list.items.any(
    (item) =>
        item.id == comicId &&
        readingListHostsCompatible(item.sourceHost, targetHost),
  );
}

/// Counts how many saved [lists] contain [comicId] on a compatible host.
int countReadingListMembership(
  Iterable<SavedReadingList> lists,
  int comicId, {
  String? sourceHost,
}) {
  if (comicId <= 0) {
    return 0;
  }
  final targetHost = canonicalizeReadingListHost(
    sourceHost ?? _safeCurrentReadingListHost(),
  );
  var count = 0;
  for (final list in lists) {
    if (list.items.any(
      (item) =>
          item.id == comicId &&
          readingListHostsCompatible(item.sourceHost, targetHost),
    )) {
      count++;
    }
  }
  return count;
}

void _showReadingListFeedback(BuildContext context, String message) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger != null && messenger.mounted) {
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          duration: const Duration(seconds: 2),
          persist: false,
        ),
      );
    return;
  }
  if (context.mounted) {
    defaultToast(context, message);
  }
}

/// Opens the shared modal bottom sheet to add or remove [comic] across local
/// reading lists stored in [store] (defaults to [ReadingListStore.instance]).
Future<ReadingListPickerResult?> showReadingListPickerSheet(
  BuildContext context, {
  required ComicSimple comic,
  List<String> tags = const <String>[],
  String? sourceHost,
  ReadingListStore? store,
}) async {
  if (comic.id <= 0 || !context.mounted) {
    return null;
  }
  final resolvedStore = store ?? ReadingListStore.instance;
  final effectiveHost = canonicalizeReadingListHost(
    sourceHost ?? _safeCurrentReadingListHost(),
  );
  final workEntry = buildReadingListWorkEntryFromComic(
    comic,
    tags: tags,
    sourceHost: effectiveHost,
  );

  final result = await showModalBottomSheet<ReadingListPickerResult>(
    context: context,
    showDragHandle: true,
    useSafeArea: true,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (BuildContext sheetContext) {
      return _ReadingListPickerSheet(
        comic: comic,
        workEntry: workEntry,
        effectiveHost: effectiveHost,
        store: resolvedStore,
      );
    },
  );

  if (result != null && context.mounted) {
    final message = _buildCommitFeedbackMessage(result);
    if (message != null) {
      _showReadingListFeedback(context, message);
    }
  }
  return result;
}

String? _buildCommitFeedbackMessage(ReadingListPickerResult result) {
  if (result.addedCount > 0 && result.removedCount > 0) {
    return '已更新阅读清单（加入 ${result.addedCount} 个，移出 ${result.removedCount} 个）';
  }
  if (result.addedCount > 0) {
    return result.addedCount == 1
        ? '已加入 1 个阅读清单'
        : '已加入 ${result.addedCount} 个阅读清单';
  }
  if (result.removedCount > 0) {
    return result.removedCount == 1
        ? '已从 1 个阅读清单移出'
        : '已从 ${result.removedCount} 个阅读清单移出';
  }
  return null;
}

class _ReadingListPickerSheet extends StatefulWidget {
  const _ReadingListPickerSheet({
    required this.comic,
    required this.workEntry,
    required this.effectiveHost,
    required this.store,
  });

  final ComicSimple comic;
  final ReadingListWorkEntry workEntry;
  final String effectiveHost;
  final ReadingListStore store;

  @override
  State<_ReadingListPickerSheet> createState() =>
      _ReadingListPickerSheetState();
}

class _ReadingListPickerSheetState extends State<_ReadingListPickerSheet> {
  bool _loading = true;
  bool _saving = false;
  bool _creating = false;
  String? _loadError;
  String? _actionError;
  String? _actionNotice;
  List<SavedReadingList> _lists = const <SavedReadingList>[];
  Set<String> _initialMemberIds = <String>{};
  Set<String> _selectedIds = <String>{};
  int _createdCount = 0;

  bool get _busy => _loading || _saving || _creating;

  @override
  void initState() {
    super.initState();
    unawaited(_loadLists());
  }

  Future<void> _loadLists({Set<String>? preserveSelection}) async {
    if (mounted) {
      setState(() {
        _loading = true;
        _loadError = null;
      });
    }
    try {
      final loaded = await widget.store.load();
      if (!mounted) {
        return;
      }
      final memberIds = <String>{
        for (final list in loaded)
          if (readingListContainsWork(
            list,
            widget.comic.id,
            sourceHost: widget.effectiveHost,
          ))
            list.id,
      };
      final validIds = <String>{for (final list in loaded) list.id};
      final nextSelected = preserveSelection != null
          ? preserveSelection.intersection(validIds)
          : Set<String>.of(memberIds);
      setState(() {
        _lists = loaded;
        _initialMemberIds = memberIds;
        _selectedIds = nextSelected;
        _loading = false;
      });
    } on FormatException catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _loadError = error.message.isNotEmpty ? error.message : '读取阅读清单失败';
        _loading = false;
      });
    } catch (_) {
      if (!mounted) {
        return;
      }
      setState(() {
        _loadError = '读取阅读清单失败，请稍后重试';
        _loading = false;
      });
    }
  }

  void _toggleList(String listId) {
    if (_busy) {
      return;
    }
    setState(() {
      _actionError = null;
      if (_selectedIds.contains(listId)) {
        _selectedIds.remove(listId);
      } else {
        _selectedIds.add(listId);
      }
    });
  }

  Future<void> _handleCreateList() async {
    if (_busy || _loadError != null) {
      return;
    }
    final name = await showDialog<String>(
      context: context,
      builder: (BuildContext dialogContext) => const _CreateReadingListDialog(),
    );
    if (name == null || !mounted) {
      return;
    }
    setState(() {
      _creating = true;
      _actionError = null;
      _actionNotice = null;
    });
    SavedReadingList? created;
    try {
      created = await widget.store.createEmptyList(name);
      final addedResult = await widget.store.addWorkToList(
        created.id,
        widget.workEntry,
      );
      if (!mounted) {
        return;
      }
      final updatedList = addedResult.list;
      setState(() {
        _lists = List<SavedReadingList>.unmodifiable(<SavedReadingList>[
          ..._lists,
          updatedList,
        ]);
        _initialMemberIds.add(updatedList.id);
        _selectedIds.add(updatedList.id);
        _createdCount++;
        _actionNotice = '已创建「${updatedList.name}」并加入当前作品';
      });
    } on FormatException catch (error) {
      if (!mounted) {
        return;
      }
      final message = error.message.isNotEmpty ? error.message : '新建清单失败，请重试';
      if (created != null) {
        // List was created before adding the work failed (e.g. maxTotalWorks).
        setState(() {
          _lists = List<SavedReadingList>.unmodifiable(<SavedReadingList>[
            ..._lists,
            created!,
          ]);
          _createdCount++;
          _actionError = '已创建「${created.name}」，但加入作品失败：$message';
        });
      } else {
        setState(() {
          _actionError = message;
        });
      }
    } catch (_) {
      if (!mounted) {
        return;
      }
      setState(() {
        _actionError = '新建清单失败，请稍后重试';
      });
    } finally {
      if (mounted) {
        setState(() {
          _creating = false;
        });
      }
    }
  }

  Future<void> _handleDone() async {
    if (_busy) {
      return;
    }
    if (_loadError != null) {
      Navigator.of(context).pop();
      return;
    }
    final toAdd = _selectedIds.difference(_initialMemberIds);
    final toRemove = _initialMemberIds.difference(_selectedIds);
    if (toAdd.isEmpty && toRemove.isEmpty) {
      Navigator.of(context).pop(
        ReadingListPickerResult(
          addedCount: 0,
          removedCount: 0,
          createdCount: _createdCount,
          membershipCount: _initialMemberIds.length,
        ),
      );
      return;
    }

    setState(() {
      _saving = true;
      _actionError = null;
      _actionNotice = null;
    });

    var addedCount = 0;
    var removedCount = 0;
    String? firstError;
    final succeededAdds = <String>{};
    final succeededRemoves = <String>{};

    for (final listId in toAdd) {
      try {
        await widget.store.addWorkToList(listId, widget.workEntry);
        addedCount++;
        succeededAdds.add(listId);
      } on FormatException catch (error) {
        firstError ??= error.message.isNotEmpty ? error.message : '加入清单失败，请重试';
      } catch (_) {
        firstError ??= '加入清单失败，请稍后重试';
      }
    }

    for (final listId in toRemove) {
      try {
        await widget.store.removeWork(
          listId,
          widget.comic.id,
          sourceHost: widget.effectiveHost,
        );
        removedCount++;
        succeededRemoves.add(listId);
      } on FormatException catch (error) {
        firstError ??= error.message.isNotEmpty ? error.message : '移出清单失败，请重试';
      } catch (_) {
        firstError ??= '移出清单失败，请稍后重试';
      }
    }

    if (!mounted) {
      return;
    }

    if (firstError != null) {
      final remainingSelection = Set<String>.of(_initialMemberIds)
        ..addAll(succeededAdds)
        ..removeAll(succeededRemoves);
      setState(() {
        _saving = false;
        _actionError = firstError;
      });
      await _loadLists(preserveSelection: remainingSelection);
      return;
    }

    final finalMembershipCount =
        _initialMemberIds.length + addedCount - removedCount;
    Navigator.of(context).pop(
      ReadingListPickerResult(
        addedCount: addedCount,
        removedCount: removedCount,
        createdCount: _createdCount,
        membershipCount: finalMembershipCount,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final maxSheetHeight = MediaQuery.sizeOf(context).height * 0.82;

    return SafeArea(
      top: false,
      child: ConstrainedBox(
        key: readingListPickerSheetKey,
        constraints: BoxConstraints(maxHeight: maxSheetHeight),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Container(
                    width: 48,
                    height: 64,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: colorScheme.outlineVariant.withValues(
                          alpha: 0.5,
                        ),
                      ),
                      color: colorScheme.surfaceContainerLow,
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: widget.comic.cover.trim().isNotEmpty
                        ? ComicImage(
                            url: widget.comic.cover,
                            width: 48,
                            height: 64,
                            ignoreFormat: true,
                            resizeToDisplay: true,
                            enableLongPressMenu: false,
                          )
                        : Icon(
                            Icons.menu_book_outlined,
                            color: colorScheme.onSurfaceVariant,
                          ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        CcText(
                          widget.comic.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '加入阅读清单',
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
            const Divider(height: 1),
            if (_actionError != null)
              Container(
                key: readingListPickerErrorBannerKey,
                color: colorScheme.errorContainer,
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 10,
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.error_outline,
                      size: 18,
                      color: colorScheme.onErrorContainer,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _actionError!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.onErrorContainer,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            if (_actionNotice != null)
              Container(
                color: colorScheme.primaryContainer.withValues(alpha: 0.45),
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.check_circle_outline,
                      size: 18,
                      color: colorScheme.primary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _actionNotice!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurface,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            Flexible(child: _buildBody(theme, colorScheme)),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
              child: Row(
                children: [
                  OutlinedButton(
                    key: readingListPickerCreateButtonKey,
                    onPressed: (_busy || _loadError != null)
                        ? null
                        : _handleCreateList,
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(48, 44),
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    child: Text(_creating ? '创建中…' : '+ 新建清单'),
                  ),
                  const Spacer(),
                  FilledButton(
                    key: readingListPickerDoneButtonKey,
                    onPressed: _busy ? null : _handleDone,
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(84, 44),
                      padding: const EdgeInsets.symmetric(horizontal: 24),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    child: Text(_saving ? '保存中…' : '完成'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBody(ThemeData theme, ColorScheme colorScheme) {
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 40),
        child: Center(
          child: SizedBox(
            width: 28,
            height: 28,
            child: CircularProgressIndicator(strokeWidth: 2.5),
          ),
        ),
      );
    }

    if (_loadError != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline, size: 32, color: colorScheme.error),
            const SizedBox(height: 8),
            Text(
              _loadError!,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 12),
            TextButton.icon(
              onPressed: () => unawaited(_loadLists()),
              icon: const Icon(Icons.refresh, size: 18),
              label: const Text('重试'),
            ),
          ],
        ),
      );
    }

    if (_lists.isEmpty) {
      return Padding(
        key: readingListPickerEmptyStateKey,
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.playlist_add,
              size: 36,
              color: colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: 8),
            Text(
              '还没有本地阅读清单',
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '点击左下角「+ 新建清单」创建并加入当前作品',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      );
    }

    return ListView.separated(
      shrinkWrap: true,
      itemCount: _lists.length,
      separatorBuilder: (_, _) => Divider(
        height: 1,
        color: colorScheme.outlineVariant.withValues(alpha: 0.35),
      ),
      itemBuilder: (BuildContext context, int index) {
        final list = _lists[index];
        final isSelected = _selectedIds.contains(list.id);
        return InkWell(
          key: readingListPickerRowKey(list.id),
          onTap: _busy ? null : () => _toggleList(list.id),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 56),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          list.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${list.works.length} 部作品',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  ExcludeSemantics(
                    child: Checkbox(
                      value: isSelected,
                      onChanged: _busy ? null : (_) => _toggleList(list.id),
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _CreateReadingListDialog extends StatefulWidget {
  const _CreateReadingListDialog();

  @override
  State<_CreateReadingListDialog> createState() =>
      _CreateReadingListDialogState();
}

class _CreateReadingListDialogState extends State<_CreateReadingListDialog> {
  final TextEditingController _controller = TextEditingController();
  String? _errorText;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final trimmed = _controller.text.trim();
    if (trimmed.isEmpty) {
      setState(() {
        _errorText = '列表名称不能为空';
      });
      return;
    }
    if (trimmed.length > ReadingListStore.maxNameLength) {
      setState(() {
        _errorText = '列表名称过长（最多 ${ReadingListStore.maxNameLength} 字）';
      });
      return;
    }
    if (_controlCharsPattern.hasMatch(trimmed)) {
      setState(() {
        _errorText = '列表名称包含无效字符';
      });
      return;
    }
    Navigator.of(context).pop(trimmed);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('新建清单'),
      content: TextField(
        key: readingListPickerCreateDialogInputKey,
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
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          key: readingListPickerCreateDialogConfirmKey,
          onPressed: _submit,
          child: const Text('创建并加入'),
        ),
      ],
    );
  }
}
