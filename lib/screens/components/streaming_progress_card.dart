import 'package:flutter/material.dart';

/// Displays live streaming progress for a pauseable batch operation.
class StreamingProgressCard extends StatelessWidget {
  const StreamingProgressCard({
    super.key,
    required this.title,
    this.progress,
    required this.pausing,
    required this.onPause,
    this.statusLine,
  });

  final String title;
  final double? progress;
  final bool pausing;
  final VoidCallback onPause;
  final String? statusLine;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final status = statusLine;
    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: colors.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(child: Text(title, style: theme.textTheme.titleSmall)),
                TextButton(
                  onPressed: pausing ? null : onPause,
                  child: Text(pausing ? '正在暂停…' : '暂停'),
                ),
              ],
            ),
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: LinearProgressIndicator(value: progress, minHeight: 6),
            ),
            if (status != null) ...[
              const SizedBox(height: 8),
              Text(
                status,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
