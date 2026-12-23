import 'package:flutter/material.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/content_convert.dart';

const Key favoriteFolderPickerDialogKey = Key('FAVORITE_FOLDER_PICKER_DIALOG');
const Key favoriteFolderCancelButtonKey = Key('FAVORITE_FOLDER_CANCEL_BUTTON');
const Key favoriteFolderConfirmButtonKey = Key(
  'FAVORITE_FOLDER_CONFIRM_BUTTON',
);

Key favoriteFolderOptionKey(int folderId) =>
    Key('FAVORITE_FOLDER_OPTION_$folderId');

/// Returns whether [folder] has a positive server ID and a non-empty name
/// (including verified numeric folder names such as `"1"` or `"2025"`).
bool isValidFavoriteFolder(FavoritesPartitionDto folder) {
  return folder.id > 0 && folder.name.trim().isNotEmpty;
}

/// Opens an explicit two-step manual favorite destination chooser.
///
/// - Never pre-selects any folder (even when only one folder exists).
/// - Selecting a folder only highlights it and enables the confirmation button
///   naming the chosen destination in the same dialog.
/// - Cancelling, tapping outside the barrier, or pressing back returns `null`
///   without triggering any write.
Future<FavoritesPartitionDto?> showFavoriteFolderPicker(
  BuildContext context, {
  required List<FavoritesPartitionDto> folders,
  bool alreadyFavorite = false,
  String title = '选择收藏夹',
  String? prompt,
  String confirmPrefix = '确认收藏到',
  String confirmEmptyLabel = '确认收藏',
  int? currentFolderId,
}) {
  final validFolders = folders
      .where(isValidFavoriteFolder)
      .toList(growable: false);
  return showDialog<FavoritesPartitionDto>(
    context: context,
    barrierDismissible: true,
    builder: (BuildContext dialogContext) {
      return FavoriteFolderPickerDialog(
        folders: validFolders,
        alreadyFavorite: alreadyFavorite,
        title: title,
        prompt: prompt,
        confirmPrefix: confirmPrefix,
        confirmEmptyLabel: confirmEmptyLabel,
        currentFolderId: currentFolderId,
      );
    },
  );
}

class FavoriteFolderPickerDialog extends StatefulWidget {
  final List<FavoritesPartitionDto> folders;
  final bool alreadyFavorite;
  final String title;
  final String? prompt;
  final String confirmPrefix;
  final String confirmEmptyLabel;
  final int? currentFolderId;

  const FavoriteFolderPickerDialog({
    super.key,
    required this.folders,
    this.alreadyFavorite = false,
    this.title = '选择收藏夹',
    this.prompt,
    this.confirmPrefix = '确认收藏到',
    this.confirmEmptyLabel = '确认收藏',
    this.currentFolderId,
  });

  @override
  State<FavoriteFolderPickerDialog> createState() =>
      _FavoriteFolderPickerDialogState();
}

class _FavoriteFolderPickerDialogState
    extends State<FavoriteFolderPickerDialog> {
  FavoritesPartitionDto? _selectedFolder;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final validFolders = widget.folders
        .where(isValidFavoriteFolder)
        .toList(growable: false);
    final selected = _selectedFolder;
    final hasValidSelection =
        selected != null &&
        isValidFavoriteFolder(selected) &&
        validFolders.any((folder) => folder.id == selected.id);
    final selectedName = hasValidSelection
        ? ccConvert(selected.name.trim())
        : '';
    final confirmLabel = hasValidSelection
        ? '${widget.confirmPrefix}「$selectedName」'
        : widget.confirmEmptyLabel;
    final promptText =
        widget.prompt ??
        (widget.alreadyFavorite
            ? '当前漫画已在收藏中；如需加入指定收藏夹，请先手动选择并确认。'
            : '请先手动选择目标收藏夹，再点击下方按钮确认收藏。');

    return AlertDialog(
      key: favoriteFolderPickerDialogKey,
      title: Text(widget.title),
      content: ConstrainedBox(
        constraints: const BoxConstraints(
          minWidth: 260,
          maxWidth: 360,
          maxHeight: 360,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              validFolders.isEmpty ? '没有有效的目标收藏夹。' : promptText,
              style: TextStyle(
                fontSize: 13,
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            if (validFolders.isNotEmpty) ...[
              const SizedBox(height: 10),
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final folder in validFolders)
                        _buildFolderOption(
                          colorScheme: colorScheme,
                          folder: folder,
                          isSelected: selected?.id == folder.id,
                          isCurrent:
                              widget.currentFolderId != null &&
                              widget.currentFolderId == folder.id,
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          key: favoriteFolderCancelButtonKey,
          onPressed: () =>
              Navigator.of(context).pop<FavoritesPartitionDto?>(null),
          child: const Text('取消'),
        ),
        FilledButton(
          key: favoriteFolderConfirmButtonKey,
          onPressed: hasValidSelection
              ? () =>
                    Navigator.of(context).pop<FavoritesPartitionDto?>(selected)
              : null,
          child: Text(
            confirmLabel,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    );
  }

  Widget _buildFolderOption({
    required ColorScheme colorScheme,
    required FavoritesPartitionDto folder,
    required bool isSelected,
    required bool isCurrent,
  }) {
    final displayName = ccConvert(folder.name.trim());
    final optionLabel = isCurrent ? '$displayName（当前）' : displayName;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Semantics(
        button: true,
        selected: isSelected,
        inMutuallyExclusiveGroup: true,
        label: optionLabel,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            key: favoriteFolderOptionKey(folder.id),
            borderRadius: BorderRadius.circular(8),
            onTap: () {
              setState(() {
                _selectedFolder = folder;
              });
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
              decoration: BoxDecoration(
                color: isSelected
                    ? colorScheme.primaryContainer.withValues(alpha: 0.45)
                    : null,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  Icon(
                    isSelected
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked,
                    size: 20,
                    color: isSelected
                        ? colorScheme.primary
                        : colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      optionLabel,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: isSelected
                            ? FontWeight.w600
                            : FontWeight.normal,
                        color: isSelected
                            ? colorScheme.primary
                            : colorScheme.onSurface,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
