import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'shelf_models.dart';

const Key shelfNoteEditorSheetKey = Key('SHELF_NOTE_EDITOR_SHEET');
const Key shelfNoteEditorInputKey = Key('SHELF_NOTE_EDITOR_INPUT');
const Key shelfNoteEditorCounterKey = Key('SHELF_NOTE_EDITOR_COUNTER');
const Key shelfNoteEditorClearButtonKey = Key('SHELF_NOTE_EDITOR_CLEAR_BUTTON');
const Key shelfNoteEditorCancelButtonKey = Key(
  'SHELF_NOTE_EDITOR_CANCEL_BUTTON',
);
const Key shelfNoteEditorSaveButtonKey = Key('SHELF_NOTE_EDITOR_SAVE_BUTTON');
const Key shelfNoteEditorClearConfirmKey = Key(
  'SHELF_NOTE_EDITOR_CLEAR_CONFIRM',
);

/// Opens a Material 3 bottom sheet for editing a per-comic local note.
///
/// Returns the normalized note string (or `''` if cleared) when saved, or
/// `null` if cancelled/dismissed.
Future<String?> showShelfNoteEditorSheet(
  BuildContext context, {
  required String initialNote,
  String? comicTitle,
}) {
  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
    ),
    builder: (sheetContext) =>
        _ShelfNoteEditorSheet(initialNote: initialNote, comicTitle: comicTitle),
  );
}

class _ShelfNoteEditorSheet extends StatefulWidget {
  final String initialNote;
  final String? comicTitle;

  const _ShelfNoteEditorSheet({required this.initialNote, this.comicTitle});

  @override
  State<_ShelfNoteEditorSheet> createState() => _ShelfNoteEditorSheetState();
}

class _ShelfNoteEditorSheetState extends State<_ShelfNoteEditorSheet> {
  late final TextEditingController _controller;
  late final FocusNode _focusNode;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(
      text: normalizeShelfNote(widget.initialNote),
    );
    _focusNode = FocusNode();
  }

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  Future<void> _handleClear() async {
    if (_controller.text.isEmpty) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('清空本地备注'),
        content: const Text('确定清空当前输入的本地备注吗？保存后生效，不影响官网数据。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            key: shelfNoteEditorClearConfirmKey,
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(
              '清空',
              style: TextStyle(
                color: Theme.of(dialogContext).colorScheme.error,
              ),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    _controller.clear();
    _focusNode.requestFocus();
  }

  void _handleSave() {
    Navigator.of(context).pop(normalizeShelfNote(_controller.text));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final viewInsets = MediaQuery.viewInsetsOf(context);
    final title = widget.comicTitle?.trim() ?? '';

    return Padding(
      key: shelfNoteEditorSheetKey,
      padding: EdgeInsets.fromLTRB(16, 0, 16, viewInsets.bottom + 20),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '本地备注',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontSize: 18,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (title.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                ValueListenableBuilder<TextEditingValue>(
                  valueListenable: _controller,
                  builder: (context, value, _) {
                    return TextButton(
                      key: shelfNoteEditorClearButtonKey,
                      onPressed: value.text.isEmpty ? null : _handleClear,
                      style: TextButton.styleFrom(
                        minimumSize: const Size(48, 48),
                        foregroundColor: colorScheme.onSurfaceVariant,
                      ),
                      child: const Text('清空'),
                    );
                  },
                ),
              ],
            ),
            const SizedBox(height: 8),
            TextField(
              key: shelfNoteEditorInputKey,
              controller: _controller,
              focusNode: _focusNode,
              minLines: 4,
              maxLines: 5,
              maxLength: maxShelfNoteLength,
              maxLengthEnforcement: MaxLengthEnforcement.enforced,
              textInputAction: TextInputAction.newline,
              decoration: InputDecoration(
                hintText: '记录阅读感想、汉化质量或下次续看提醒…',
                counterText: '',
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
              ),
            ),
            const SizedBox(height: 6),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '仅本地保存，随书架同步',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  ValueListenableBuilder<TextEditingValue>(
                    valueListenable: _controller,
                    builder: (context, value, _) {
                      final count = value.text.length;
                      return Text(
                        '$count / $maxShelfNoteLength',
                        key: shelfNoteEditorCounterKey,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: count >= maxShelfNoteLength
                              ? colorScheme.error
                              : colorScheme.onSurfaceVariant,
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    key: shelfNoteEditorCancelButtonKey,
                    onPressed: () => Navigator.of(context).pop(),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size.fromHeight(48),
                      shape: const StadiumBorder(),
                    ),
                    child: const Text('取消'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton(
                    key: shelfNoteEditorSaveButtonKey,
                    onPressed: _handleSave,
                    style: FilledButton.styleFrom(
                      minimumSize: const Size.fromHeight(48),
                      shape: const StadiumBorder(),
                    ),
                    child: const Text('保存'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
