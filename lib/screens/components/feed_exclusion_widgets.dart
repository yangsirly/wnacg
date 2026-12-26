import 'package:flutter/material.dart';
import 'package:wnacg/lab/recommend/recommend_screen.dart';

import 'comic_pager.dart';

const Key feedExclusionStatusStripKey = Key('FEED_EXCLUSION_STATUS_STRIP');
const Key feedExclusionShowAllButtonKey = Key('FEED_EXCLUSION_SHOW_ALL_BUTTON');
const Key feedExclusionPreferencesButtonKey = Key(
  'FEED_EXCLUSION_PREFERENCES_BUTTON',
);
const Key feedExclusionEmptyViewKey = Key('FEED_EXCLUSION_EMPTY_VIEW');
const Key feedExclusionEmptyLoadNextKey = Key('FEED_EXCLUSION_EMPTY_LOAD_NEXT');
const Key feedExclusionEmptyShowAllKey = Key('FEED_EXCLUSION_EMPTY_SHOW_ALL');
const Key feedExclusionEmptyPreferencesKey = Key(
  'FEED_EXCLUSION_EMPTY_PREFERENCES',
);
const Key feedExclusionEmptyErrorKey = Key('FEED_EXCLUSION_EMPTY_ERROR');

void openReadingPreferencesScreen(BuildContext context) {
  Navigator.of(
    context,
  ).push(MaterialPageRoute<void>(builder: (_) => const RecommendScreen()));
}

/// Slim status strip displayed above Updates / Ranking feeds when exclusions
/// hide one or more loaded comics or when temporary show-all is active.
class FeedExclusionStatusStrip extends StatelessWidget {
  final int hiddenCount;
  final bool showAllExcluded;
  final VoidCallback onToggleShowAll;
  final VoidCallback onOpenPreferences;

  const FeedExclusionStatusStrip({
    required this.hiddenCount,
    required this.showAllExcluded,
    required this.onToggleShowAll,
    required this.onOpenPreferences,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    if (hiddenCount <= 0 && !showAllExcluded) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final label = showAllExcluded
        ? (hiddenCount > 0 ? '已临时显示全部（原隐藏 $hiddenCount 项）' : '已临时显示全部')
        : '已隐藏 $hiddenCount 项';
    final buttonStyle = TextButton.styleFrom(
      minimumSize: const Size(44, 44),
      padding: const EdgeInsets.symmetric(horizontal: 10),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      foregroundColor: colors.primary,
      textStyle: theme.textTheme.labelLarge,
    );
    return Material(
      key: feedExclusionStatusStripKey,
      color: theme.scaffoldBackgroundColor,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 8, 0),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      label,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  TextButton(
                    key: feedExclusionShowAllButtonKey,
                    style: buttonStyle,
                    onPressed: onToggleShowAll,
                    child: Text(showAllExcluded ? '恢复过滤' : '查看全部'),
                  ),
                  TextButton(
                    key: feedExclusionPreferencesButtonKey,
                    style: buttonStyle,
                    onPressed: onOpenPreferences,
                    child: const Text('调整偏好'),
                  ),
                ],
              ),
            ),
          ),
          Divider(
            height: 1,
            thickness: 1,
            color: colors.outlineVariant.withValues(alpha: 0.5),
          ),
        ],
      ),
    );
  }
}

/// Shared filter-empty recovery view rendered by [ComicPager.filterEmptyBuilder]
/// when all loaded items on the current page(s) are hidden by feed exclusions.
class FeedExclusionEmptyView extends StatelessWidget {
  final ComicPagerFilterEmptyContext filterContext;
  final VoidCallback onShowAll;
  final VoidCallback onOpenPreferences;

  const FeedExclusionEmptyView({
    required this.filterContext,
    required this.onShowAll,
    required this.onOpenPreferences,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final iconColor = colors.onSurface.withValues(alpha: 0.55);
    final totalLoadedCount = filterContext.totalLoadedCount;
    final loadedPages = filterContext.loadedPages;
    final maxPage = filterContext.maxPage;
    final hasMorePages = filterContext.hasMorePages;
    final isLoadingNextPage = filterContext.isLoadingNextPage;
    final hasError = filterContext.loadNextPageError != null;
    final titleText = maxPage > 1
        ? '已加载 $loadedPages / $maxPage 页，共隐藏 $totalLoadedCount 项'
        : '当前页已隐藏 $totalLoadedCount 项';
    final subtitleText = hasMorePages
        ? '当前页内容均被阅读偏好或过滤规则隐藏，可继续加载下一页、临时查看全部或调整偏好。'
        : '已加载全部 $loadedPages / $maxPage 页，所有内容均被阅读偏好或过滤规则隐藏，可临时查看全部或调整偏好。';
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        return SingleChildScrollView(
          key: feedExclusionEmptyViewKey,
          physics: const AlwaysScrollableScrollPhysics(),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: constraints.maxHeight),
            child: Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 24,
                  vertical: 28,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 64,
                      height: 64,
                      decoration: BoxDecoration(
                        color: colors.surfaceContainerLow,
                        shape: BoxShape.circle,
                      ),
                      alignment: Alignment.center,
                      child: Icon(
                        Icons.filter_alt_off_outlined,
                        size: 32,
                        color: iconColor,
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      titleText,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.titleMedium,
                    ),
                    const SizedBox(height: 6),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 280),
                      child: Text(
                        subtitleText,
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ),
                    if (hasError) ...[
                      const SizedBox(height: 10),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 280),
                        child: Text(
                          '加载下一页失败，请检查网络后重试。',
                          key: feedExclusionEmptyErrorKey,
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.error,
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: 20),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 260),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (hasMorePages) ...[
                            SizedBox(
                              width: double.infinity,
                              child: FilledButton(
                                key: feedExclusionEmptyLoadNextKey,
                                style: FilledButton.styleFrom(
                                  minimumSize: const Size(double.infinity, 44),
                                ),
                                onPressed: isLoadingNextPage
                                    ? null
                                    : filterContext.onLoadNextPage,
                                child: isLoadingNextPage
                                    ? const Row(
                                        mainAxisSize: MainAxisSize.min,
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        children: [
                                          SizedBox(
                                            width: 16,
                                            height: 16,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                            ),
                                          ),
                                          SizedBox(width: 8),
                                          Flexible(
                                            child: Text(
                                              '正在加载下一页…',
                                              textAlign: TextAlign.center,
                                            ),
                                          ),
                                        ],
                                      )
                                    : Row(
                                        mainAxisSize: MainAxisSize.min,
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        children: [
                                          Flexible(
                                            child: Text(
                                              hasError ? '重试加载下一页' : '加载下一页',
                                              textAlign: TextAlign.center,
                                            ),
                                          ),
                                          const SizedBox(width: 6),
                                          Icon(
                                            hasError
                                                ? Icons.refresh_rounded
                                                : Icons.arrow_downward_rounded,
                                            size: 18,
                                          ),
                                        ],
                                      ),
                              ),
                            ),
                            const SizedBox(height: 12),
                          ],
                          Wrap(
                            spacing: 12,
                            runSpacing: 8,
                            alignment: WrapAlignment.center,
                            children: [
                              FilledButton.tonal(
                                key: feedExclusionEmptyShowAllKey,
                                style: FilledButton.styleFrom(
                                  minimumSize: const Size(88, 44),
                                ),
                                onPressed: onShowAll,
                                child: const Text('查看全部'),
                              ),
                              OutlinedButton(
                                key: feedExclusionEmptyPreferencesKey,
                                style: OutlinedButton.styleFrom(
                                  minimumSize: const Size(88, 44),
                                ),
                                onPressed: onOpenPreferences,
                                child: const Text('调整偏好'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
