import 'package:flutter/material.dart';
import 'package:wnacg/backend/downloads.dart'
    show downloadStatusPending, downloadStatusSuccess;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/feed_network.dart';

const Key batchDownloadConfirmDialogKey = Key('BATCH_DOWNLOAD_CONFIRM_DIALOG');
const Key batchDownloadConfirmButtonKey = Key('BATCH_DOWNLOAD_CONFIRM_BUTTON');
const Key batchDownloadCancelButtonKey = Key('BATCH_DOWNLOAD_CANCEL_BUTTON');
const Key batchDownloadWifiNoticeKey = Key('BATCH_DOWNLOAD_WIFI_NOTICE');

/// Looks up existing download statuses by comic ID. Injectable for tests.
typedef BatchDownloadStatusLookup =
    Future<Map<int, int>> Function(Iterable<int> ids);

/// Enqueues a batch of comics into the local download queue. Injectable for tests.
typedef BatchDownloadPusher = Future<void> Function(List<ComicSimple> comics);

/// Outcome of [confirmAndEnqueueBatchDownload].
class BatchDownloadOutcome {
  final bool confirmed;
  final int queuedCount;
  final int skippedCount;
  final bool wifiPausedNoticeShown;

  const BatchDownloadOutcome({
    required this.confirmed,
    required this.queuedCount,
    required this.skippedCount,
    required this.wifiPausedNoticeShown,
  });

  static const BatchDownloadOutcome cancelled = BatchDownloadOutcome(
    confirmed: false,
    queuedCount: 0,
    skippedCount: 0,
    wifiPausedNoticeShown: false,
  );
}

/// Deduplicates [comics] by positive comic ID, skips completed or already
/// pending downloads, shows a confirmation dialog (including a Wi-Fi-only pause
/// notice when applicable), and enqueues eligible items via
/// [methods.pushToDownloads].
Future<BatchDownloadOutcome> confirmAndEnqueueBatchDownload(
  BuildContext context, {
  required Iterable<ComicSimple> comics,
  String? sourceLabel,
  BatchDownloadStatusLookup? statusLookupForTest,
  BatchDownloadPusher? pushToDownloadsForTest,
  FeedNetworkPolicy? networkPolicyForTest,
}) async {
  final unique = <ComicSimple>[];
  final seenIds = <int>{};
  for (final comic in comics) {
    if (comic.id <= 0 || !seenIds.add(comic.id)) {
      continue;
    }
    unique.add(comic);
  }
  if (unique.isEmpty) {
    if (context.mounted) {
      _showBatchDownloadSnackBar(context, '没有可下载的作品');
    }
    return BatchDownloadOutcome.cancelled;
  }

  final statusLookup = statusLookupForTest ?? methods.downloadStatusesByIds;
  final Map<int, int> statuses;
  try {
    statuses = await statusLookup(unique.map((comic) => comic.id));
  } catch (_) {
    if (context.mounted) {
      _showBatchDownloadSnackBar(context, '检查下载状态失败，请重试');
    }
    return BatchDownloadOutcome.cancelled;
  }
  if (!context.mounted) {
    return BatchDownloadOutcome.cancelled;
  }

  final eligible = <ComicSimple>[];
  for (final comic in unique) {
    final status = statuses[comic.id];
    if (status == downloadStatusSuccess || status == downloadStatusPending) {
      continue;
    }
    eligible.add(comic);
  }
  final skippedCount = unique.length - eligible.length;

  if (eligible.isEmpty) {
    _showBatchDownloadSnackBar(context, '所选作品均已下载或在下载队列中');
    return BatchDownloadOutcome(
      confirmed: false,
      queuedCount: 0,
      skippedCount: skippedCount,
      wifiPausedNoticeShown: false,
    );
  }

  final policy = networkPolicyForTest ?? feedNetwork;
  final showWifiNotice = policy.downloadOnlyWifi && !policy.canRunDownloads;
  final cleanSource = (sourceLabel ?? '').trim();

  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) {
      final theme = Theme.of(dialogContext);
      final colorScheme = theme.colorScheme;
      return AlertDialog(
        key: batchDownloadConfirmDialogKey,
        title: const Text('批量下载确认'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (cleanSource.isNotEmpty) ...[
                Text(
                  '来源：$cleanSource',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 8),
              ],
              Text(
                '将加入下载队列：${eligible.length} 部作品',
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (skippedCount > 0) ...[
                const SizedBox(height: 4),
                Text(
                  '已跳过：$skippedCount 部（已下载或在下载队列中）',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
              if (showWifiNotice) ...[
                const SizedBox(height: 12),
                Container(
                  key: batchDownloadWifiNoticeKey,
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: colorScheme.secondaryContainer.withValues(
                      alpha: 0.7,
                    ),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.wifi_off_outlined,
                        size: 18,
                        color: colorScheme.onSecondaryContainer,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '当前已开启“仅 Wi-Fi 下载”且未连接 Wi-Fi，任务会先加入队列并在连接 Wi-Fi 后自动开始。',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colorScheme.onSecondaryContainer,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            key: batchDownloadCancelButtonKey,
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: batchDownloadConfirmButtonKey,
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('确认下载'),
          ),
        ],
      );
    },
  );

  if (confirmed != true || !context.mounted) {
    return BatchDownloadOutcome(
      confirmed: false,
      queuedCount: 0,
      skippedCount: skippedCount,
      wifiPausedNoticeShown: showWifiNotice,
    );
  }

  final pusher = pushToDownloadsForTest ?? methods.pushToDownloads;
  try {
    await pusher(List<ComicSimple>.unmodifiable(eligible));
  } catch (_) {
    if (context.mounted) {
      _showBatchDownloadSnackBar(context, '加入下载队列失败，请重试');
    }
    return BatchDownloadOutcome(
      confirmed: false,
      queuedCount: 0,
      skippedCount: skippedCount,
      wifiPausedNoticeShown: showWifiNotice,
    );
  }

  if (context.mounted) {
    final message = skippedCount > 0
        ? '已将 ${eligible.length} 部作品加入下载队列（已跳过 $skippedCount 部）'
        : '已将 ${eligible.length} 部作品加入下载队列';
    _showBatchDownloadSnackBar(context, message);
  }

  return BatchDownloadOutcome(
    confirmed: true,
    queuedCount: eligible.length,
    skippedCount: skippedCount,
    wifiPausedNoticeShown: showWifiNotice,
  );
}

void _showBatchDownloadSnackBar(BuildContext context, String message) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null || !messenger.mounted) {
    return;
  }
  messenger
    ..clearSnackBars()
    ..removeCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(message),
        duration: const Duration(seconds: 3),
        persist: false,
      ),
    );
}
