import 'package:flutter/material.dart';
import 'package:wnacg/basic/cates.dart' show sanitizeCateValue;
import 'package:wnacg/configs/content_convert.dart' show CcText;
import 'package:wnacg/configs/themes.dart'
    show appAccentColor, appShouldReduceMotion;

const Key categoryPickerSheetKey = Key('CATEGORY_PICKER_SHEET');
const Key categoryPickerCloseButtonKey = Key('CATEGORY_PICKER_CLOSE_BUTTON');
const Key categoryPickerAllOptionKey = Key('CATEGORY_PICKER_ALL_OPTION');

Key categoryPickerOptionKey(String id) => Key('CATEGORY_PICKER_OPTION_$id');

Key categoryPickerActiveMarkKey(String id) =>
    Key('CATEGORY_PICKER_ACTIVE_${id.isEmpty ? 'all' : id}');

@immutable
class CategoryPickerOption {
  final String id;
  final String label;

  const CategoryPickerOption({required this.id, required this.label});
}

@immutable
class CategoryPickerGroup {
  final String title;
  final List<CategoryPickerOption> options;

  const CategoryPickerGroup({required this.title, required this.options});
}

const List<CategoryPickerGroup> categoryPickerGroups = <CategoryPickerGroup>[
  CategoryPickerGroup(
    title: '同人誌',
    options: <CategoryPickerOption>[
      CategoryPickerOption(id: '5', label: '全部'),
      CategoryPickerOption(id: '1', label: '漢化'),
      CategoryPickerOption(id: '12', label: '日語'),
      CategoryPickerOption(id: '16', label: 'English'),
      CategoryPickerOption(id: '2', label: 'CG畫集'),
      CategoryPickerOption(id: '22', label: '3D漫畫'),
      CategoryPickerOption(id: '3', label: 'Cosplay'),
      CategoryPickerOption(id: '37', label: 'AI圖集'),
    ],
  ),
  CategoryPickerGroup(
    title: '單行本',
    options: <CategoryPickerOption>[
      CategoryPickerOption(id: '6', label: '全部'),
      CategoryPickerOption(id: '9', label: '漢化'),
      CategoryPickerOption(id: '13', label: '日語'),
      CategoryPickerOption(id: '17', label: 'English'),
    ],
  ),
  CategoryPickerGroup(
    title: '雜誌&短篇',
    options: <CategoryPickerOption>[
      CategoryPickerOption(id: '7', label: '全部'),
      CategoryPickerOption(id: '10', label: '漢化'),
      CategoryPickerOption(id: '14', label: '日語'),
      CategoryPickerOption(id: '18', label: 'English'),
    ],
  ),
];

/// Shows a responsive grouped modal bottom sheet for choosing a comic category.
///
/// Returns the selected category ID (empty string `""` for all comics), or
/// `null` when dismissed without making a selection.
Future<String?> showCategoryPickerSheet({
  required BuildContext context,
  String? currentCate,
  bool? reduceMotion,
}) {
  final shouldReduceMotion = reduceMotion ?? appShouldReduceMotion(context);
  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
    ),
    sheetAnimationStyle: shouldReduceMotion ? AnimationStyle.noAnimation : null,
    builder: (sheetContext) => CategoryPickerSheet(currentCate: currentCate),
  );
}

class CategoryPickerSheet extends StatelessWidget {
  final String? currentCate;

  const CategoryPickerSheet({this.currentCate, super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final accent = appAccentColor(context);
    final maxHeight = MediaQuery.sizeOf(context).height * 0.85;
    final String? activeCate = currentCate == null
        ? null
        : sanitizeCateValue(currentCate!);
    final isAllActive = activeCate != null && activeCate.isEmpty;

    return SafeArea(
      key: categoryPickerSheetKey,
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 8, 8),
              child: Row(
                children: [
                  Expanded(
                    child: CcText(
                      '选择分类',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  IconButton(
                    key: categoryPickerCloseButtonKey,
                    tooltip: '关闭',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close, size: 22),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.only(bottom: 16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _AllComicsRow(
                      selected: isAllActive,
                      accent: accent,
                      onTap: () => Navigator.of(context).pop(''),
                    ),
                    const Divider(height: 1),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (var i = 0; i < categoryPickerGroups.length; i++)
                            Padding(
                              padding: EdgeInsets.only(
                                bottom: i < categoryPickerGroups.length - 1
                                    ? 20
                                    : 0,
                              ),
                              child: _CategoryFamilySection(
                                group: categoryPickerGroups[i],
                                activeCate: activeCate,
                                accent: accent,
                                unselectedFill: scheme.surfaceContainerHigh,
                                onSelect: (id) => Navigator.of(context).pop(id),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AllComicsRow extends StatelessWidget {
  final bool selected;
  final Color accent;
  final VoidCallback onTap;

  const _AllComicsRow({
    required this.selected,
    required this.accent,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final foreground = selected ? accent : scheme.onSurface;
    final leadingColor = selected ? accent : scheme.onSurfaceVariant;

    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: selected ? accent.withValues(alpha: 0.10) : Colors.transparent,
        child: InkWell(
          key: categoryPickerAllOptionKey,
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 52),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Row(
                children: [
                  Icon(
                    selected
                        ? Icons.grid_view_rounded
                        : Icons.grid_view_outlined,
                    size: 20,
                    color: leadingColor,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: CcText(
                      '全部漫画',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        color: foreground,
                        fontWeight: selected
                            ? FontWeight.w700
                            : FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  if (selected)
                    Icon(
                      Icons.check_rounded,
                      key: categoryPickerActiveMarkKey(''),
                      size: 20,
                      color: accent,
                    )
                  else
                    CcText(
                      '返回更新列表',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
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

class _CategoryFamilySection extends StatelessWidget {
  final CategoryPickerGroup group;
  final String? activeCate;
  final Color accent;
  final Color unselectedFill;
  final ValueChanged<String> onSelect;

  const _CategoryFamilySection({
    required this.group,
    required this.activeCate,
    required this.accent,
    required this.unselectedFill,
    required this.onSelect,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: CcText(
            group.title,
            style: theme.textTheme.labelLarge?.copyWith(
              color: scheme.onSurfaceVariant,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
        Wrap(
          spacing: 8,
          runSpacing: 10,
          children: [
            for (final option in group.options)
              _CategoryChip(
                option: option,
                selected: activeCate == option.id,
                accent: accent,
                unselectedFill: unselectedFill,
                onTap: () => onSelect(option.id),
              ),
          ],
        ),
      ],
    );
  }
}

class _CategoryChip extends StatelessWidget {
  final CategoryPickerOption option;
  final bool selected;
  final Color accent;
  final Color unselectedFill;
  final VoidCallback onTap;

  const _CategoryChip({
    required this.option,
    required this.selected,
    required this.accent,
    required this.unselectedFill,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final fill = selected ? accent.withValues(alpha: 0.14) : unselectedFill;
    final foreground = selected ? accent : scheme.onSurfaceVariant;
    final shape = StadiumBorder(
      side: selected
          ? BorderSide(color: accent.withValues(alpha: 0.35), width: 1)
          : BorderSide.none,
    );

    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: fill,
        shape: shape,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: categoryPickerOptionKey(option.id),
          customBorder: shape,
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 40, minWidth: 48),
            child: Padding(
              padding: EdgeInsets.fromLTRB(selected ? 12 : 16, 8, 16, 8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (selected) ...[
                    Icon(
                      Icons.check_rounded,
                      key: categoryPickerActiveMarkKey(option.id),
                      size: 18,
                      color: accent,
                    ),
                    const SizedBox(width: 6),
                  ],
                  Flexible(
                    child: CcText(
                      option.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: foreground,
                        fontWeight: selected
                            ? FontWeight.w700
                            : FontWeight.w500,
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
