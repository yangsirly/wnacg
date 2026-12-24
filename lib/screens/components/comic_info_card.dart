import 'package:flutter/material.dart';
import 'package:wnacg/backend/cache.dart' show ImageDownloadMetric;
import 'package:wnacg/basic/entities.dart';

import '../../basic/commons.dart';
import '../../configs/content_convert.dart';
import 'images.dart';

class ComicInfoCard extends StatelessWidget {
  final bool link;
  final ComicSimple comic;
  final bool allowErrorRetry;
  final bool enableCoverLongPressMenu;
  final Widget? coverBadge;
  final Widget? trailing;
  final void Function(ImageDownloadMetric metric)? onCoverNetworkMetric;
  final VoidCallback? onCoverNetworkError;

  const ComicInfoCard(
    this.comic, {
    this.link = false,
    this.allowErrorRetry = false,
    this.enableCoverLongPressMenu = true,
    this.coverBadge,
    this.trailing,
    this.onCoverNetworkMetric,
    this.onCoverNetworkError,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    const titleStyle = TextStyle(fontWeight: FontWeight.bold);
    final coverCard = Card(
      clipBehavior: Clip.antiAlias,
      child: ComicImage(
        url: comic.cover,
        width: 100 * coverWidth / coverHeight,
        height: 100,
        enableLongPressMenu: enableCoverLongPressMenu,
        resizeToDisplay: true,
        allowErrorRetry: allowErrorRetry,
        cancelWhenInactive: true,
        onNetworkMetric: onCoverNetworkMetric,
        onNetworkError: onCoverNetworkError,
      ),
    );
    return Container(
      padding: const EdgeInsets.only(top: 5, bottom: 5, left: 10, right: 10),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: Theme.of(context).dividerColor),
        ),
      ),
      child: Row(
        children: [
          if (coverBadge != null)
            Stack(
              children: [
                coverCard,
                Positioned(top: 6, left: 6, child: coverBadge!),
              ],
            )
          else
            coverCard,
          Container(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                link
                    ? GestureDetector(
                        onLongPress: () {
                          confirmCopy(context, comic.title);
                        },
                        child: CcText(
                          comic.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: titleStyle,
                        ),
                      )
                    : CcText(
                        comic.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: titleStyle,
                      ),
                Container(height: 4),
                if (comic.pageCount != null && comic.pageCount! > 0)
                  Text(
                    '${comic.pageCount}P',
                    semanticsLabel: '${comic.pageCount} 页',
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: Theme.of(
                        context,
                      ).colorScheme.onSurface.withValues(alpha: 0.65),
                    ),
                  ),
              ],
            ),
          ),
          if (trailing != null) ...[const SizedBox(width: 4), trailing!],
        ],
      ),
    );
  }
}
