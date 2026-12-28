import 'package:flutter/material.dart';
import 'package:wnacg/backend/download_storage.dart'
    show isDownloadPathOnUnavailableVolume;
import 'package:wnacg/backend/downloads.dart'
    show downloadStatusFailed, downloadStatusPaused, downloadStatusSuccess;
import 'package:wnacg/basic/entities.dart';

import '../../basic/commons.dart';
import '../../basic/methods.dart';
import '../../configs/content_convert.dart';
import '../../configs/host.dart' show formatMirrorHostLabel;
import '../../configs/image_cache_clean.dart' show formatImageCacheSize;
import 'images.dart';

class DownloadInfoCard extends StatelessWidget {
  final bool link;
  final ComicDownloadDto comic;
  final Widget? trailing;
  final Widget? footer;
  final bool selected;
  final bool showProgressBar;
  final int? sizeBytes;

  const DownloadInfoCard(
    this.comic, {
    this.link = false,
    this.trailing,
    this.footer,
    this.selected = false,
    this.showProgressBar = true,
    this.sizeBytes,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    const titleStyle = TextStyle(fontWeight: FontWeight.bold);

    final bool isDeleting = comic.deleting;
    final bool isFailed = !isDeleting && comic.status == downloadStatusFailed;
    final bool isSuccess = !isDeleting && comic.status == downloadStatusSuccess;
    final bool isVolumeUnavailable =
        !isDeleting &&
        comic.coverPath.isNotEmpty &&
        isDownloadPathOnUnavailableVolume(comic.coverPath);
    final bool isPaused = !isDeleting && comic.status == downloadStatusPaused;
    final bool isPreparing =
        !isDeleting &&
        !isFailed &&
        !isSuccess &&
        !isPaused &&
        (!comic.fetchedInfo || !comic.fetchPage);

    final String statusText = isDeleting
        ? "删除中"
        : isVolumeUnavailable
        ? "存储卷不可用"
        : isFailed
        ? "下载失败"
        : isSuccess
        ? "下载成功"
        : isPaused
        ? "已暂停"
        : isPreparing
        ? "准备中"
        : "下载中";

    final Color statusColor = (isDeleting || isFailed || isVolumeUnavailable)
        ? colorScheme.error
        : isSuccess
        ? (theme.brightness == Brightness.dark
              ? Colors.green.shade300
              : Colors.green.shade700)
        : isPaused
        ? (theme.brightness == Brightness.dark
              ? Colors.amber.shade300
              : Colors.amber.shade800)
        : colorScheme.primary;

    final bool hasDeterminateProgress =
        showProgressBar && !isDeleting && !isSuccess && comic.pageCount > 0;
    final double progressValue = hasDeterminateProgress
        ? (comic.pageDown / comic.pageCount).clamp(0.0, 1.0)
        : 0.0;
    final String errorReason = isFailed ? comic.lastErrorMessage.trim() : '';
    final String errorHostLabel = isFailed
        ? formatMirrorHostLabel(
            comic.lastErrorHost.trim().isNotEmpty
                ? comic.lastErrorHost
                : comic.host,
          )
        : '';

    final Widget titleWidget = CcText(
      comic.title,
      style: titleStyle,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    );

    return Container(
      padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 10),
      decoration: BoxDecoration(
        color: selected ? colorScheme.primaryContainer.withAlpha(72) : null,
        border: Border(bottom: BorderSide(color: theme.dividerColor)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Card(
            margin: const EdgeInsets.all(2),
            clipBehavior: Clip.antiAlias,
            child: ComicImage(
              key: ValueKey(
                'download_cover_${comic.id}_${comic.coverDownload}_${comic.coverPath}',
              ),
              url: methods.offlineDownloadCoverUri(comic.id),
              width: 100 * coverWidth / coverHeight,
              height: 100,
              resizeToDisplay: true,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                link
                    ? GestureDetector(
                        onLongPress: () {
                          confirmCopy(context, comic.title);
                        },
                        child: titleWidget,
                      )
                    : titleWidget,
                const SizedBox(height: 6),
                Wrap(
                  spacing: 12,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      statusText,
                      style: TextStyle(
                        color: statusColor,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    Text(
                      "${comic.pageDown} / ${comic.pageCount}",
                      style: theme.textTheme.bodySmall,
                    ),
                    if (sizeBytes != null)
                      Text(
                        formatImageCacheSize(sizeBytes!),
                        key: Key('DOWNLOAD_CARD_SIZE_${comic.id}'),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                  ],
                ),
                if (isVolumeUnavailable) ...[
                  const SizedBox(height: 4),
                  Text(
                    '所在 SD 卡或外部存储未挂载，重新插入后可继续阅读',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.error,
                    ),
                  ),
                ],
                if (isFailed &&
                    (errorReason.isNotEmpty || errorHostLabel.isNotEmpty)) ...[
                  const SizedBox(height: 4),
                  if (errorReason.isNotEmpty)
                    Text(
                      errorReason,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.error,
                      ),
                    ),
                  if (errorHostLabel.isNotEmpty)
                    Text(
                      '失败分流：$errorHostLabel',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                ],
                if (hasDeterminateProgress) ...[
                  const SizedBox(height: 6),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(2),
                    child: LinearProgressIndicator(
                      value: progressValue,
                      minHeight: 4,
                      color: isFailed
                          ? colorScheme.error
                          : isPaused
                          ? colorScheme.outline
                          : colorScheme.primary,
                      backgroundColor: colorScheme.surfaceContainerHighest,
                    ),
                  ),
                ],
                if (footer != null) ...[const SizedBox(height: 6), footer!],
              ],
            ),
          ),
          if (trailing != null) ...[const SizedBox(width: 4), trailing!],
        ],
      ),
    );
  }
}
