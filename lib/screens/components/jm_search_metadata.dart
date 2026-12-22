import 'package:flutter/material.dart';

/// Selectable JM original title and author lines for the search header.
///
/// The title line is shown only when the trimmed field differs from [title].
/// The author line is shown when [author] is non-blank. Neither line is
/// reserved when hidden.
class JmSearchMetadata extends StatelessWidget {
  const JmSearchMetadata({
    super.key,
    required this.title,
    required this.author,
    required this.titleController,
  });

  final String title;
  final String? author;
  final TextEditingController titleController;

  static const Key _titleKey = ValueKey<String>('jm-search-metadata-title');
  static const Key _authorKey = ValueKey<String>('jm-search-metadata-author');

  @override
  Widget build(BuildContext context) {
    final original = title.trim();
    final authorLabel = author?.trim() ?? '';
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: titleController,
      // Passed through unchanged on field edits so the author selection stays.
      child: authorLabel.isEmpty
          ? null
          : SelectionArea(
              key: _authorKey,
              child: Text('作者：$authorLabel'),
            ),
      builder: (context, value, authorArea) {
        final showOriginal =
            original.isNotEmpty && value.text.trim() != original;
        if (!showOriginal && authorArea == null) {
          return const SizedBox.shrink();
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (showOriginal)
              SelectionArea(
                key: _titleKey,
                child: Text('JM 原标题：$original'),
              ),
            ?authorArea,
          ],
        );
      },
    );
  }
}
