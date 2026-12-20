import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Keeps search on the original tag and copies only its visible label.
class ComicDetailTagChip extends StatelessWidget {
  const ComicDetailTagChip({
    super.key,
    required this.tag,
    required this.label,
    required this.onSearch,
    this.maxLines,
  }) : assert(maxLines == null || maxLines > 0);

  final String tag;
  final String label;
  final ValueChanged<String> onSearch;

  /// Defaults to the enclosing text layout; expanded tags remain unrestricted.
  final int? maxLines;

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
    void copy() => _copy(context);
    final chip = GestureDetector(
      onTap: search,
      onLongPress: copy,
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
      onLongPress: copy,
      child: chip,
    );
  }
}
