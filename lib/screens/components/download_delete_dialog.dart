import 'package:flutter/material.dart';

import '../../configs/content_convert.dart';

/// Displays the standard destructive confirmation dialog before deleting one
/// or more offline comic downloads, rendering [message] through [CcText].
Future<bool> confirmDeleteDownloadDialog(
  BuildContext context, {
  required String message,
}) async {
  final colorScheme = Theme.of(context).colorScheme;
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (BuildContext dialogContext) {
      return AlertDialog(
        title: const Text('确认删除下载'),
        content: CcText(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            style: TextButton.styleFrom(foregroundColor: colorScheme.error),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('删除'),
          ),
        ],
      );
    },
  );
  return confirmed == true;
}
