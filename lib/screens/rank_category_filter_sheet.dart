import 'package:flutter/material.dart';

import 'rank_category_filter.dart';

const Key rankFilterSheetKey = Key('RANK_FILTER_SHEET');
const Key rankFilterLimitNoticeKey = Key('RANK_FILTER_LIMIT_NOTICE');
const Key rankFilterResetButtonKey = Key('RANK_FILTER_RESET_BUTTON');
const Key rankFilterConfirmButtonKey = Key('RANK_FILTER_CONFIRM_BUTTON');

Key rankFilterCategoryKey(String id) => Key('RANK_FILTER_CATEGORY_$id');

/// Shows a responsive modal bottom sheet for choosing ranking categories.
/// Returns the confirmed [RankCategoryFilter], or `null` when dismissed without
/// confirming.
Future<RankCategoryFilter?> showRankCategoryFilterSheet({
  required BuildContext context,
  required RankCategoryFilter initial,
  bool reduceMotion = false,
}) {
  return showModalBottomSheet<RankCategoryFilter>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    sheetAnimationStyle: reduceMotion ? AnimationStyle.noAnimation : null,
    builder: (sheetContext) => RankCategoryFilterSheet(initial: initial),
  );
}

class RankCategoryFilterSheet extends StatefulWidget {
  final RankCategoryFilter initial;

  const RankCategoryFilterSheet({required this.initial, super.key});

  @override
  State<RankCategoryFilterSheet> createState() =>
      _RankCategoryFilterSheetState();
}

class _RankCategoryFilterSheetState extends State<RankCategoryFilterSheet> {
  late final Set<String> _selected = <String>{...widget.initial.categoryIds};
  bool _limitHit = false;

  void _toggleCategory(String id, bool selected) {
    setState(() {
      if (!selected) {
        _selected.remove(id);
        _limitHit = false;
        return;
      }
      if (_selected.contains(id)) return;
      if (_selected.length >= maxRankCategorySelections) {
        _limitHit = true;
        return;
      }
      _selected.add(id);
      _limitHit = false;
    });
  }

  void _reset() {
    setState(() {
      _selected.clear();
      _limitHit = false;
    });
  }

  void _confirm() {
    Navigator.of(context).pop(RankCategoryFilter(categoryIds: _selected));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final maxHeight = MediaQuery.sizeOf(context).height * 0.85;

    return SafeArea(
      key: rankFilterSheetKey,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                runSpacing: 4,
                children: [
                  Text('分类筛选', style: theme.textTheme.titleMedium),
                  Text(
                    '已选 ${_selected.length}/$maxRankCategorySelections',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            if (_limitHit)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: _NoticeBox(
                  key: rankFilterLimitNoticeKey,
                  icon: Icons.warning_amber_rounded,
                  text: '最多同时选择 $maxRankCategorySelections 个分类',
                ),
              ),
            const Divider(height: 1),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: rankFilterCategories.length,
                itemBuilder: (context, index) {
                  final cate = rankFilterCategories[index];
                  final checked = _selected.contains(cate.id);
                  return CheckboxListTile(
                    key: rankFilterCategoryKey(cate.id),
                    dense: true,
                    value: checked,
                    controlAffinity: ListTileControlAffinity.leading,
                    title: Text(cate.label),
                    onChanged: (value) =>
                        _toggleCategory(cate.id, value ?? false),
                  );
                },
              ),
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                runSpacing: 8,
                children: [
                  TextButton(
                    key: rankFilterResetButtonKey,
                    onPressed: _reset,
                    child: const Text('重置'),
                  ),
                  FilledButton(
                    key: rankFilterConfirmButtonKey,
                    onPressed: _confirm,
                    child: const Text('确定'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _NoticeBox extends StatelessWidget {
  final IconData icon;
  final String text;

  const _NoticeBox({required this.icon, required this.text, super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: theme.colorScheme.secondaryContainer,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            icon,
            size: 18,
            color: theme.colorScheme.onSecondaryContainer,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSecondaryContainer,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
