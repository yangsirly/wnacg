import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

const Key comicDetailTagSheetKey = Key('COMIC_DETAIL_TAG_SHEET');
const Key comicDetailTagSheetCopyKey = Key('COMIC_DETAIL_TAG_SHEET_COPY');
const Key comicDetailTagSheetSearchKey = Key('COMIC_DETAIL_TAG_SHEET_SEARCH');
const Key comicDetailTagSheetExcludeKey = Key('COMIC_DETAIL_TAG_SHEET_EXCLUDE');
const Key comicDetailTagSheetAddTemplateKey = Key(
  'COMIC_DETAIL_TAG_SHEET_ADD_TEMPLATE',
);
const Key comicDetailTagSheetExcludeRecommendKey = Key(
  'COMIC_DETAIL_TAG_SHEET_EXCLUDE_RECOMMEND',
);

/// Keeps search on the original tag and copies only its visible label.
///
/// When [onExcludeTag] or [onSearchKeyword] is supplied, long-pressing opens a
/// compact action sheet offering copy, search, and search-with-exclusion.
class ComicDetailTagChip extends StatelessWidget {
  const ComicDetailTagChip({
    super.key,
    required this.tag,
    required this.label,
    required this.onSearch,
    this.onSearchKeyword,
    this.onExcludeTag,
    this.onAddToExclusionTemplate,
    this.onExcludeInPreferences,
    this.maxLines,
  }) : assert(maxLines == null || maxLines > 0);

  final String tag;
  final String label;
  final ValueChanged<String> onSearch;
  final ValueChanged<String>? onSearchKeyword;
  final ValueChanged<String>? onExcludeTag;
  final ValueChanged<String>? onAddToExclusionTemplate;
  final ValueChanged<String>? onExcludeInPreferences;

  /// Defaults to the enclosing text layout; expanded tags remain unrestricted.
  final int? maxLines;

  bool get _hasActionSheet =>
      onExcludeTag != null ||
      onSearchKeyword != null ||
      onAddToExclusionTemplate != null ||
      onExcludeInPreferences != null;

  Future<void> _copy(BuildContext context) async {
    var copied = false;
    try {
      await Clipboard.setData(ClipboardData(text: label));
      copied = true;
    } on PlatformException {
      // The clipboard was unavailable.
    } on MissingPluginException {
      // This platform does not support the clipboard.
    }
    if (!context.mounted || ModalRoute.of(context)?.isCurrent == false) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 2),
        content: Text(copied ? '已复制标签' : '无法复制标签'),
      ),
    );
  }

  Future<void> _showActionSheet(BuildContext context) async {
    if (!context.mounted) return;
    final action = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (BuildContext sheetContext) {
        final theme = Theme.of(sheetContext);
        return SafeArea(
          key: comicDetailTagSheetKey,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
                  child: Text(
                    label,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall,
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  key: comicDetailTagSheetCopyKey,
                  leading: const Icon(Icons.copy_rounded),
                  title: const Text('复制标签'),
                  onTap: () => Navigator.of(sheetContext).pop('copy'),
                ),
                ListTile(
                  key: comicDetailTagSheetSearchKey,
                  leading: const Icon(Icons.search_rounded),
                  title: const Text('搜索此标签'),
                  onTap: () => Navigator.of(sheetContext).pop('search'),
                ),
                if (onExcludeTag != null)
                  ListTile(
                    key: comicDetailTagSheetExcludeKey,
                    leading: const Icon(Icons.block_rounded),
                    title: const Text('搜索并排除此标签'),
                    subtitle: const Text('仅在本次搜索结果中排除'),
                    onTap: () => Navigator.of(sheetContext).pop('exclude'),
                  ),
                if (onAddToExclusionTemplate != null)
                  ListTile(
                    key: comicDetailTagSheetAddTemplateKey,
                    leading: const Icon(Icons.bookmark_add_outlined),
                    title: const Text('加入排除模板'),
                    subtitle: const Text('保存到本地快捷模板，供搜索时复用'),
                    onTap: () => Navigator.of(sheetContext).pop('add_template'),
                  ),
                if (onExcludeInPreferences != null)
                  ListTile(
                    key: comicDetailTagSheetExcludeRecommendKey,
                    leading: const Icon(Icons.visibility_off_outlined),
                    title: const Text('在阅读偏好中排除此标签'),
                    subtitle: const Text('全局隐藏，自动生效于发现与搜索列表'),
                    onTap: () =>
                        Navigator.of(sheetContext).pop('exclude_preferences'),
                  ),
              ],
            ),
          ),
        );
      },
    );
    if (!context.mounted || action == null) return;
    switch (action) {
      case 'copy':
        await _copy(context);
      case 'search':
        (onSearchKeyword ?? onSearch)(tag);
      case 'exclude':
        onExcludeTag?.call(tag);
      case 'add_template':
        onAddToExclusionTemplate?.call(tag);
      case 'exclude_preferences':
        onExcludeInPreferences?.call(tag);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Read outside Card: Material installs its own DefaultTextStyle below it.
    final effectiveMaxLines = maxLines ?? DefaultTextStyle.of(context).maxLines;
    final singleLine = effectiveMaxLines == 1;
    final content = ClipRRect(
      borderRadius: const BorderRadius.all(Radius.circular(4.0)),
      child: Container(
        color: Colors.grey.withAlpha(20),
        padding: const EdgeInsets.all(4.0),
        child: Text(
          label,
          maxLines: effectiveMaxLines,
          softWrap: singleLine ? false : null,
          overflow: singleLine ? TextOverflow.ellipsis : null,
          semanticsLabel: label,
        ),
      ),
    );
    void search() => onSearch(tag);
    void handleLongPress() {
      if (_hasActionSheet) {
        _showActionSheet(context);
      } else {
        _copy(context);
      }
    }

    final chip = GestureDetector(
      onTap: search,
      onLongPress: handleLongPress,
      child: Card(
        semanticContainer: !singleLine,
        // An inline WidgetSpan adds a baseline descent to the compact row.
        // Keep the original unrestricted layout only for expanded/normal tags.
        child: singleLine
            ? content
            : Text.rich(
                TextSpan(
                  style: const TextStyle(fontSize: 10),
                  children: [WidgetSpan(child: content)],
                ),
              ),
      ),
    );
    if (!singleLine) return chip;
    // Supply one authoritative node, independent of descendant semantics.
    return Semantics(
      container: true,
      excludeSemantics: true,
      button: true,
      label: label,
      onTap: search,
      onLongPress: handleLongPress,
      child: chip,
    );
  }
}
