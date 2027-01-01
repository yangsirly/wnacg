import 'dart:async';

import 'package:flutter/material.dart';

import '../../backend/search_query.dart';
import '../../backend/storage.dart' as storage;
import '../../configs/search_exclusion_templates.dart';

const Key saveExclusionTemplateDialogKey = Key(
  'SAVE_EXCLUSION_TEMPLATE_DIALOG',
);
const Key saveExclusionTemplateNameInputKey = Key(
  'SAVE_EXCLUSION_TEMPLATE_NAME_INPUT',
);
const Key saveExclusionTemplateConfirmKey = Key(
  'SAVE_EXCLUSION_TEMPLATE_CONFIRM',
);

const Key manageExclusionTemplatesSheetKey = Key(
  'MANAGE_EXCLUSION_TEMPLATES_SHEET',
);
const Key manageExclusionTemplatesCreateButtonKey = Key(
  'MANAGE_EXCLUSION_TEMPLATES_CREATE',
);
const Key editExclusionTemplateDialogKey = Key(
  'EDIT_EXCLUSION_TEMPLATE_DIALOG',
);
const Key editExclusionTemplateNameInputKey = Key(
  'EDIT_EXCLUSION_TEMPLATE_NAME_INPUT',
);
const Key editExclusionTemplateTagInputKey = Key(
  'EDIT_EXCLUSION_TEMPLATE_TAG_INPUT',
);
const Key editExclusionTemplateAddTagButtonKey = Key(
  'EDIT_EXCLUSION_TEMPLATE_ADD_TAG_BUTTON',
);
const Key editExclusionTemplateSaveButtonKey = Key(
  'EDIT_EXCLUSION_TEMPLATE_SAVE_BUTTON',
);

const Key addTagToTemplateDialogKey = Key('ADD_TAG_TO_TEMPLATE_DIALOG');
const Key addTagToTemplateNewNameInputKey = Key(
  'ADD_TAG_TO_TEMPLATE_NEW_NAME_INPUT',
);
const Key addTagToTemplateCreateButtonKey = Key(
  'ADD_TAG_TO_TEMPLATE_CREATE_BUTTON',
);
const Key deleteExclusionTemplateConfirmDialogKey = Key(
  'DELETE_EXCLUSION_TEMPLATE_CONFIRM_DIALOG',
);
const Key deleteExclusionTemplateConfirmButtonKey = Key(
  'DELETE_EXCLUSION_TEMPLATE_CONFIRM_BUTTON',
);
const Key deleteExclusionTemplateCancelButtonKey = Key(
  'DELETE_EXCLUSION_TEMPLATE_CANCEL_BUTTON',
);

final RegExp _tagSplitPattern = RegExp(r'[,，\n]+');

List<String> _splitTagInput(String raw) {
  return normalizeExcludedTags(
    raw.split(_tagSplitPattern).map((e) => e.trim()).where((e) => e.isNotEmpty),
  );
}

Future<void> _ensureTemplatesLoadedBestEffort() async {
  if (!searchExclusionTemplatesLoaded && storage.isStorageReady) {
    await initSearchExclusionTemplates();
  }
}

void _showTemplateSnackBar(
  BuildContext context,
  String message, {
  Duration duration = const Duration(seconds: 2),
  SnackBarAction? action,
}) {
  if (!context.mounted) return;
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) return;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(duration: duration, content: Text(message), action: action),
    );
}

/// Prompts the user for a template name and saves [tags] as a local exclusion
/// template.
Future<SearchExclusionTemplate?> showSaveExclusionTemplateDialog(
  BuildContext context, {
  required List<String> tags,
}) async {
  final normalizedTags = normalizeExcludedTags(tags);
  if (normalizedTags.isEmpty || !context.mounted) {
    return null;
  }
  await _ensureTemplatesLoadedBestEffort();
  if (!context.mounted) return null;

  final submittedName = await showDialog<String>(
    context: context,
    builder: (BuildContext dialogContext) =>
        _SaveExclusionTemplateDialog(tags: normalizedTags),
  );
  if (submittedName == null || submittedName.isEmpty) {
    return null;
  }
  final created = await createSearchExclusionTemplate(
    name: submittedName,
    tags: normalizedTags,
  );
  if (created != null && context.mounted) {
    _showTemplateSnackBar(context, '已保存模板「${created.name}」');
  }
  return created;
}

class _SaveExclusionTemplateDialog extends StatefulWidget {
  const _SaveExclusionTemplateDialog({required this.tags});

  final List<String> tags;

  @override
  State<_SaveExclusionTemplateDialog> createState() =>
      _SaveExclusionTemplateDialogState();
}

class _SaveExclusionTemplateDialogState
    extends State<_SaveExclusionTemplateDialog> {
  final TextEditingController _nameController = TextEditingController();
  String? _errorText;

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  void _submit() {
    final trimmed = _nameController.text.trim();
    if (trimmed.isEmpty) {
      setState(() {
        _errorText = '请输入模板名称';
      });
      return;
    }
    Navigator.of(context).pop(trimmed);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return AlertDialog(
      key: saveExclusionTemplateDialogKey,
      title: const Text('存为排除模板'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              key: saveExclusionTemplateNameInputKey,
              controller: _nameController,
              autofocus: true,
              textInputAction: TextInputAction.done,
              decoration: InputDecoration(
                labelText: '模板名称',
                hintText: '例如：日常避雷、无生肉',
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
            const SizedBox(height: 12),
            Text(
              '包含标签（${widget.tags.length}）',
              style: theme.textTheme.labelMedium?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final tag in widget.tags)
                  Chip(
                    label: Text('-$tag'),
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
              ],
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
          key: saveExclusionTemplateConfirmKey,
          onPressed: _submit,
          child: const Text('保存'),
        ),
      ],
    );
  }
}

Future<void> _showTemplateEditorDialog(
  BuildContext context, {
  SearchExclusionTemplate? existing,
}) async {
  final result = await showDialog<({String name, List<String> tags})>(
    context: context,
    builder: (BuildContext dialogContext) =>
        _EditExclusionTemplateDialog(existing: existing),
  );
  if (result == null) return;

  if (existing == null) {
    final created = await createSearchExclusionTemplate(
      name: result.name,
      tags: result.tags,
    );
    if (created != null && context.mounted) {
      _showTemplateSnackBar(context, '已创建模板「${created.name}」');
    }
  } else {
    final updated = await updateSearchExclusionTemplate(
      id: existing.id,
      name: result.name,
      tags: result.tags,
    );
    if (updated != null && context.mounted) {
      _showTemplateSnackBar(context, '已更新模板「${updated.name}」');
    }
  }
}

class _EditExclusionTemplateDialog extends StatefulWidget {
  const _EditExclusionTemplateDialog({this.existing});

  final SearchExclusionTemplate? existing;

  @override
  State<_EditExclusionTemplateDialog> createState() =>
      _EditExclusionTemplateDialogState();
}

class _EditExclusionTemplateDialogState
    extends State<_EditExclusionTemplateDialog> {
  late final TextEditingController _nameController;
  final TextEditingController _tagController = TextEditingController();
  late List<String> _workingTags;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: widget.existing?.name ?? '');
    _workingTags = List<String>.of(widget.existing?.tags ?? const <String>[]);
  }

  @override
  void dispose() {
    _nameController.dispose();
    _tagController.dispose();
    super.dispose();
  }

  void _appendTagsFromInput() {
    final parsed = _splitTagInput(_tagController.text);
    if (parsed.isEmpty) return;
    setState(() {
      _workingTags = List<String>.of(
        normalizeExcludedTags(<String>[..._workingTags, ...parsed]),
      );
      _tagController.clear();
      _errorText = null;
    });
  }

  void _submit() {
    final trimmedName = _nameController.text.trim();
    if (trimmedName.isEmpty) {
      setState(() {
        _errorText = '请输入模板名称';
      });
      return;
    }
    final pendingTags = _splitTagInput(_tagController.text);
    final finalTags = normalizeExcludedTags(<String>[
      ..._workingTags,
      ...pendingTags,
    ]);
    Navigator.of(context).pop((name: trimmedName, tags: finalTags));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return AlertDialog(
      key: editExclusionTemplateDialogKey,
      title: Text(widget.existing == null ? '新建排除模板' : '编辑排除模板'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              key: editExclusionTemplateNameInputKey,
              controller: _nameController,
              autofocus: widget.existing == null,
              textInputAction: TextInputAction.next,
              decoration: InputDecoration(
                labelText: '模板名称',
                hintText: '例如：日常避雷',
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
            const SizedBox(height: 12),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: TextField(
                    key: editExclusionTemplateTagInputKey,
                    controller: _tagController,
                    textInputAction: TextInputAction.done,
                    decoration: const InputDecoration(
                      labelText: '添加排除标签',
                      hintText: '逗号分隔多个标签',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    onSubmitted: (_) => _appendTagsFromInput(),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton.tonal(
                  key: editExclusionTemplateAddTagButtonKey,
                  onPressed: _appendTagsFromInput,
                  child: const Text('添加'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              '模板标签（${_workingTags.length}）',
              style: theme.textTheme.labelMedium?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 6),
            if (_workingTags.isEmpty)
              Text(
                '暂无标签，可在上方输入后点击“添加”',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              )
            else
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final tag in _workingTags)
                    InputChip(
                      key: ValueKey<String>('EDIT_EXCLUSION_TEMPLATE_TAG_$tag'),
                      label: Text('-$tag'),
                      deleteIcon: const Icon(Icons.close, size: 16),
                      onDeleted: () {
                        setState(() {
                          _workingTags.remove(tag);
                        });
                      },
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                ],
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
          key: editExclusionTemplateSaveButtonKey,
          onPressed: _submit,
          child: const Text('保存'),
        ),
      ],
    );
  }
}

/// Opens the local exclusion template management bottom sheet (create, rename,
/// edit tags, delete).
Future<void> showManageExclusionTemplatesSheet(BuildContext context) async {
  await _ensureTemplatesLoadedBestEffort();
  if (!context.mounted) return;

  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    elevation: 0,
    builder: (BuildContext modalContext) {
      final theme = Theme.of(modalContext);
      final colors = theme.colorScheme;
      final maxHeight = MediaQuery.sizeOf(modalContext).height * 0.75;
      final sheetBackgroundColor =
          theme.bottomSheetTheme.modalBackgroundColor ??
          theme.bottomSheetTheme.backgroundColor ??
          colors.surfaceContainerLow;
      return ScaffoldMessenger(
        child: Scaffold(
          backgroundColor: Colors.transparent,
          body: Builder(
            builder: (BuildContext sheetContext) {
              return Stack(
                children: [
                  Positioned.fill(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => Navigator.of(modalContext).pop(),
                    ),
                  ),
                  Align(
                    alignment: Alignment.bottomCenter,
                    child: Material(
                      color: sheetBackgroundColor,
                      shape: const RoundedRectangleBorder(
                        borderRadius: BorderRadius.vertical(
                          top: Radius.circular(28),
                        ),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: ConstrainedBox(
                        key: manageExclusionTemplatesSheetKey,
                        constraints: BoxConstraints(maxHeight: maxHeight),
                        child: Padding(
                          padding: EdgeInsets.only(
                            bottom: MediaQuery.viewInsetsOf(
                              sheetContext,
                            ).bottom,
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  16,
                                  14,
                                  12,
                                  8,
                                ),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        '管理排除模板',
                                        style: theme.textTheme.titleMedium
                                            ?.copyWith(
                                              fontWeight: FontWeight.w600,
                                            ),
                                      ),
                                    ),
                                    FilledButton.tonalIcon(
                                      key:
                                          manageExclusionTemplatesCreateButtonKey,
                                      onPressed: () =>
                                          _showTemplateEditorDialog(
                                            sheetContext,
                                          ),
                                      icon: const Icon(Icons.add, size: 18),
                                      label: const Text('新建模板'),
                                    ),
                                  ],
                                ),
                              ),
                              const Divider(height: 1),
                              Flexible(
                                child: ValueListenableBuilder<int>(
                                  valueListenable:
                                      searchExclusionTemplatesEvent,
                                  builder: (context, _, _) {
                                    final templates = searchExclusionTemplates;
                                    if (templates.isEmpty) {
                                      return Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 20,
                                          vertical: 28,
                                        ),
                                        child: Text(
                                          '暂无排除模板，点击右上角“新建模板”或在搜索栏“存为模板”即可创建。',
                                          textAlign: TextAlign.center,
                                          style: theme.textTheme.bodyMedium
                                              ?.copyWith(
                                                color: colors.onSurfaceVariant,
                                              ),
                                        ),
                                      );
                                    }
                                    return ListView.separated(
                                      shrinkWrap: true,
                                      itemCount: templates.length,
                                      separatorBuilder: (_, _) =>
                                          const Divider(height: 1),
                                      itemBuilder: (context, index) {
                                        final template = templates[index];
                                        final tagsPreview =
                                            template.tags.isEmpty
                                            ? '暂无标签'
                                            : template.tags
                                                  .map((t) => '-$t')
                                                  .join(' ');
                                        return ListTile(
                                          key: ValueKey<String>(
                                            'MANAGE_EXCLUSION_TEMPLATE_ITEM_${template.id}',
                                          ),
                                          title: Text(
                                            '${template.name} (${template.tags.length})',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                          subtitle: Text(
                                            tagsPreview,
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                            style: theme.textTheme.bodySmall
                                                ?.copyWith(
                                                  color:
                                                      colors.onSurfaceVariant,
                                                ),
                                          ),
                                          trailing: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              IconButton(
                                                key: ValueKey<String>(
                                                  'MANAGE_EXCLUSION_TEMPLATE_EDIT_${template.id}',
                                                ),
                                                tooltip: '编辑',
                                                icon: const Icon(
                                                  Icons.edit_outlined,
                                                  size: 20,
                                                ),
                                                onPressed: () =>
                                                    _showTemplateEditorDialog(
                                                      sheetContext,
                                                      existing: template,
                                                    ),
                                              ),
                                              IconButton(
                                                key: ValueKey<String>(
                                                  'MANAGE_EXCLUSION_TEMPLATE_DELETE_${template.id}',
                                                ),
                                                tooltip: '删除',
                                                icon: Icon(
                                                  Icons.delete_outline,
                                                  size: 20,
                                                  color: colors.error,
                                                ),
                                                onPressed: () async {
                                                  final confirmed = await showDialog<bool>(
                                                    context: sheetContext,
                                                    builder: (BuildContext dialogContext) {
                                                      return AlertDialog(
                                                        key:
                                                            deleteExclusionTemplateConfirmDialogKey,
                                                        title: const Text(
                                                          '删除排除模板',
                                                        ),
                                                        content: Text(
                                                          '确定要删除模板「${template.name}」（共 ${template.tags.length} 个标签）吗？',
                                                        ),
                                                        actions: [
                                                          TextButton(
                                                            key:
                                                                deleteExclusionTemplateCancelButtonKey,
                                                            onPressed: () =>
                                                                Navigator.of(
                                                                  dialogContext,
                                                                ).pop(false),
                                                            child: const Text(
                                                              '取消',
                                                            ),
                                                          ),
                                                          FilledButton(
                                                            key:
                                                                deleteExclusionTemplateConfirmButtonKey,
                                                            style: FilledButton.styleFrom(
                                                              backgroundColor:
                                                                  colors.error,
                                                              foregroundColor:
                                                                  colors
                                                                      .onError,
                                                            ),
                                                            onPressed: () =>
                                                                Navigator.of(
                                                                  dialogContext,
                                                                ).pop(true),
                                                            child: const Text(
                                                              '删除',
                                                            ),
                                                          ),
                                                        ],
                                                      );
                                                    },
                                                  );
                                                  if (confirmed != true) return;
                                                  final deletedIndex =
                                                      searchExclusionTemplates
                                                          .indexWhere(
                                                            (t) =>
                                                                t.id ==
                                                                template.id,
                                                          );
                                                  final deleted =
                                                      await deleteSearchExclusionTemplate(
                                                        template.id,
                                                      );
                                                  if (deleted &&
                                                      sheetContext.mounted) {
                                                    _showTemplateSnackBar(
                                                      sheetContext,
                                                      '已删除模板「${template.name}」',
                                                      duration: const Duration(
                                                        seconds: 5,
                                                      ),
                                                      action: SnackBarAction(
                                                        label: '撤销',
                                                        onPressed: () {
                                                          unawaited(
                                                            restoreSearchExclusionTemplate(
                                                              template,
                                                              index:
                                                                  deletedIndex >=
                                                                      0
                                                                  ? deletedIndex
                                                                  : null,
                                                            ),
                                                          );
                                                        },
                                                      ),
                                                    );
                                                  }
                                                },
                                              ),
                                            ],
                                          ),
                                          onTap: () =>
                                              _showTemplateEditorDialog(
                                                sheetContext,
                                                existing: template,
                                              ),
                                        );
                                      },
                                    );
                                  },
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      );
    },
  );
}

/// Compact dialog invoked from comic detail tag action sheets to add [tag]
/// into an existing exclusion template or a newly created template.
Future<void> showAddTagToExclusionTemplateDialog(
  BuildContext context, {
  required String tag,
  String? displayLabel,
}) async {
  final normalizedTagList = normalizeExcludedTags(<String>[tag]);
  if (normalizedTagList.isEmpty || !context.mounted) {
    return;
  }
  final normalizedTag = normalizedTagList.first;
  final shownLabel = (displayLabel != null && displayLabel.trim().isNotEmpty)
      ? displayLabel.trim()
      : normalizedTag;

  await _ensureTemplatesLoadedBestEffort();
  if (!context.mounted) return;

  final outcomeMessage = await showDialog<String>(
    context: context,
    builder: (BuildContext dialogContext) => _AddTagToExclusionTemplateDialog(
      normalizedTag: normalizedTag,
      shownLabel: shownLabel,
    ),
  );
  if (outcomeMessage != null && outcomeMessage.isNotEmpty && context.mounted) {
    _showTemplateSnackBar(context, outcomeMessage);
  }
}

class _AddTagToExclusionTemplateDialog extends StatefulWidget {
  const _AddTagToExclusionTemplateDialog({
    required this.normalizedTag,
    required this.shownLabel,
  });

  final String normalizedTag;
  final String shownLabel;

  @override
  State<_AddTagToExclusionTemplateDialog> createState() =>
      _AddTagToExclusionTemplateDialogState();
}

class _AddTagToExclusionTemplateDialogState
    extends State<_AddTagToExclusionTemplateDialog> {
  final TextEditingController _newNameController = TextEditingController();
  String? _errorText;
  bool _submitting = false;

  @override
  void dispose() {
    _newNameController.dispose();
    super.dispose();
  }

  Future<void> _createAndAdd() async {
    if (_submitting) return;
    final trimmedName = _newNameController.text.trim();
    if (trimmedName.isEmpty) {
      setState(() {
        _errorText = '请输入新模板名称';
      });
      return;
    }
    setState(() {
      _submitting = true;
    });
    final created = await createSearchExclusionTemplate(
      name: trimmedName,
      tags: <String>[widget.normalizedTag],
    );
    if (!mounted) return;
    if (created != null) {
      Navigator.of(
        context,
      ).pop('已新建模板「${created.name}」并加入「${widget.shownLabel}」');
    } else {
      setState(() {
        _submitting = false;
      });
    }
  }

  Future<void> _addToExisting(SearchExclusionTemplate template) async {
    if (_submitting) return;
    setState(() {
      _submitting = true;
    });
    final res = await addTagToSearchExclusionTemplate(
      id: template.id,
      tag: widget.normalizedTag,
    );
    if (!mounted) return;
    switch (res.status) {
      case AddTagToTemplateStatus.added:
        Navigator.of(
          context,
        ).pop('已将「${widget.shownLabel}」加入模板「${template.name}」');
      case AddTagToTemplateStatus.alreadyExists:
        Navigator.of(
          context,
        ).pop('「${widget.shownLabel}」已在模板「${template.name}」中');
      case AddTagToTemplateStatus.invalidTag:
      case AddTagToTemplateStatus.notFound:
        Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final templates = searchExclusionTemplates;
    final normalizedLower = widget.normalizedTag.toLowerCase();
    return AlertDialog(
      key: addTagToTemplateDialogKey,
      title: const Text('加入排除模板'),
      content: SizedBox(
        width: double.maxFinite,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '标签：-${widget.shownLabel}',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: colors.primary,
                ),
              ),
              const SizedBox(height: 10),
              if (templates.isNotEmpty) ...[
                Text(
                  '选择已有模板',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 4),
                for (final template in templates)
                  Builder(
                    builder: (context) {
                      final alreadyIn = template.tags.any(
                        (t) => t.toLowerCase() == normalizedLower,
                      );
                      return ListTile(
                        key: ValueKey<String>(
                          'ADD_TAG_TO_TEMPLATE_OPTION_${template.id}',
                        ),
                        dense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 4,
                        ),
                        title: Text(
                          '${template.name} (${template.tags.length})',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: alreadyIn
                            ? Icon(
                                Icons.check_rounded,
                                size: 18,
                                color: colors.primary,
                              )
                            : const Icon(Icons.add_rounded, size: 18),
                        onTap: _submitting
                            ? null
                            : () => _addToExisting(template),
                      );
                    },
                  ),
                const Divider(height: 16),
              ],
              Text(
                '或新建模板并加入',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 8),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: TextField(
                      key: addTagToTemplateNewNameInputKey,
                      controller: _newNameController,
                      autofocus: templates.isEmpty,
                      textInputAction: TextInputAction.done,
                      decoration: InputDecoration(
                        hintText: '输入新模板名称',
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
                      onSubmitted: (_) => _createAndAdd(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    key: addTagToTemplateCreateButtonKey,
                    onPressed: _submitting ? null : _createAndAdd,
                    child: const Text('新建'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
      ],
    );
  }
}
