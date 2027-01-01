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

/// Shared filter-empty recovery view rendered when all loaded comics are hidden
/// by feed exclusions or search tag exclusions.
///
/// When [filterContext] is `null`, renders in non-paginated mode (e.g. Home) by
/// omitting the load-next-page button and pagination error text while preserving
/// [AlwaysScrollableScrollPhysics] for pull-to-refresh.
class ComicFilterEmptyView extends StatelessWidget {
  final ComicPagerFilterEmptyContext? filterContext;
  final String titleText;
  final String subtitleText;
  final VoidCallback onShowAll;
  final String secondaryActionLabel;
  final VoidCallback onSecondaryAction;
  final Key? scrollViewKey;
  final Key? errorKey;
  final Key? loadNextButtonKey;
  final Key? showAllButtonKey;
  final Key? secondaryActionButtonKey;

  const ComicFilterEmptyView({
    this.filterContext,
    required this.titleText,
    required this.subtitleText,
    required this.onShowAll,
    required this.secondaryActionLabel,
    required this.onSecondaryAction,
    this.scrollViewKey,
    this.errorKey,
    this.loadNextButtonKey,
    this.showAllButtonKey,
    this.secondaryActionButtonKey,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    return ComicFilterEmptyScaffold(
      filterContext: filterContext,
      titleText: titleText,
      subtitleText: subtitleText,
      scrollViewKey: scrollViewKey,
      errorKey: errorKey,
      loadNextButtonKey: loadNextButtonKey,
      secondaryActionSpacing: 12,
      secondaryAction: Wrap(
        spacing: 12,
        runSpacing: 8,
        alignment: WrapAlignment.center,
        children: [
          FilledButton.tonal(
            key: showAllButtonKey,
            style: FilledButton.styleFrom(minimumSize: const Size(88, 44)),
            onPressed: onShowAll,
            child: const Text('查看全部'),
          ),
          OutlinedButton(
            key: secondaryActionButtonKey,
            style: OutlinedButton.styleFrom(minimumSize: const Size(88, 44)),
            onPressed: onSecondaryAction,
            child: Text(secondaryActionLabel),
          ),
        ],
      ),
    );
  }
}

/// Shared filter-empty recovery view rendered by [ComicPager.filterEmptyBuilder]
/// (Updates / Ranking) or non-paginated feeds ([HomeScreen]) when all loaded
/// items are hidden by feed exclusions.
class FeedExclusionEmptyView extends StatelessWidget {
  final ComicPagerFilterEmptyContext? filterContext;
  final int? hiddenCount;
  final VoidCallback onShowAll;
  final VoidCallback onOpenPreferences;

  const FeedExclusionEmptyView({
    required ComicPagerFilterEmptyContext this.filterContext,
    required this.onShowAll,
    required this.onOpenPreferences,
    super.key,
  }) : hiddenCount = null;

  const FeedExclusionEmptyView.nonPaginated({
    required int this.hiddenCount,
    required this.onShowAll,
    required this.onOpenPreferences,
    super.key,
  }) : filterContext = null;

  @override
  Widget build(BuildContext context) {
    final pagerContext = filterContext;
    final String titleText;
    final String subtitleText;
    if (pagerContext != null) {
      final totalLoadedCount = pagerContext.totalLoadedCount;
      final loadedPages = pagerContext.loadedPages;
      final maxPage = pagerContext.maxPage;
      final hasMorePages = pagerContext.hasMorePages;
      titleText = maxPage > 1
          ? '已加载 $loadedPages / $maxPage 页，共隐藏 $totalLoadedCount 项'
          : '当前页已隐藏 $totalLoadedCount 项';
      subtitleText = hasMorePages
          ? '当前页内容均被阅读偏好或过滤规则隐藏，可继续加载下一页、临时查看全部或调整偏好。'
          : '已加载全部 $loadedPages / $maxPage 页，所有内容均被阅读偏好或过滤规则隐藏，可临时查看全部或调整偏好。';
    } else {
      final count = hiddenCount ?? 0;
      titleText = '首页已隐藏 $count 项';
      subtitleText = '当前首页内容均被阅读偏好或过滤规则隐藏，可临时查看全部或调整偏好。';
    }
    return ComicFilterEmptyView(
      filterContext: pagerContext,
      titleText: titleText,
      subtitleText: subtitleText,
      onShowAll: onShowAll,
      secondaryActionLabel: '调整偏好',
      onSecondaryAction: onOpenPreferences,
      scrollViewKey: feedExclusionEmptyViewKey,
      errorKey: feedExclusionEmptyErrorKey,
      loadNextButtonKey: feedExclusionEmptyLoadNextKey,
      showAllButtonKey: feedExclusionEmptyShowAllKey,
      secondaryActionButtonKey: feedExclusionEmptyPreferencesKey,
    );
  }
}
