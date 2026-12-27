import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:wnacg/configs/image_cache_clean.dart' show formatImageCacheSize;
import 'package:wnacg/configs/themes.dart';
import 'package:wnacg/configs/view_log_clean.dart' show chooseViewLogClean;
import 'package:wnacg/screens/comic_histories_screen.dart';

import 'reading_stats_access.dart';
import 'reading_stats_repository.dart';

const Key readingStatsRefreshButtonKey = Key('READING_STATS_REFRESH_BUTTON');
const Key readingStatsResetAndHideButtonKey = Key(
  'READING_STATS_RESET_AND_HIDE_BUTTON',
);
const Key readingStatsEnableButtonKey = Key('READING_STATS_ENABLE_BUTTON');
const Key readingStatsOverviewGridKey = Key('READING_STATS_OVERVIEW_GRID');
const Key readingStatsMonthlyChartKey = Key('READING_STATS_MONTHLY_CHART');
const Key readingStatsTopTagsKey = Key('READING_STATS_TOP_TAGS');
const Key readingStatsHistoryShortcutKey = Key(
  'READING_STATS_HISTORY_SHORTCUT',
);
const Key readingStatsBottomSwitchKey = Key('READING_STATS_BOTTOM_SWITCH');

/// Opt-in, on-demand local reading statistics screen.
///
/// Executes zero SQLite queries when [readingStatsEnabled] is `false`, makes
/// zero network requests, and allows users to refresh or reset & hide stats
/// without deleting underlying reading history or downloads.
class ReadingStatsScreen extends StatefulWidget {
  final Future<ReadingStatsSnapshot> Function()? _loadStats;
  final WidgetBuilder? _historyBuilderForTest;

  const ReadingStatsScreen({
    super.key,
    Future<ReadingStatsSnapshot> Function()? loadStats,
    @visibleForTesting WidgetBuilder? historyBuilderForTest,
  }) : _loadStats = loadStats,
       _historyBuilderForTest = historyBuilderForTest;

  @override
  State<ReadingStatsScreen> createState() => _ReadingStatsScreenState();
}

class _ReadingStatsScreenState extends State<ReadingStatsScreen> {
  ReadingStatsSnapshot? _snapshot;
  bool _loading = false;
  bool _savingToggle = false;
  String? _error;
  int _loadGeneration = 0;

  @override
  void initState() {
    super.initState();
    readingStatsEnabled.addListener(_onEnabledChanged);
    unawaited(_bootstrap());
  }

  @override
  void dispose() {
    readingStatsEnabled.removeListener(_onEnabledChanged);
    _loadGeneration++;
    super.dispose();
  }

  void _onEnabledChanged() {
    if (!mounted) {
      return;
    }
    if (!readingStatsEnabled.value) {
      _loadGeneration++;
      setState(() {
        _snapshot = null;
        _loading = false;
        _error = null;
      });
    } else if (_snapshot == null && !_loading) {
      unawaited(_refreshStats());
    }
  }

  Future<void> _bootstrap() async {
    await loadReadingStatsEnabled();
    if (!mounted) {
      return;
    }
    if (readingStatsEnabled.value) {
      await _refreshStats();
    } else {
      setState(() {
        _snapshot = null;
        _loading = false;
      });
    }
  }

  Future<void> _refreshStats() async {
    if (!readingStatsEnabled.value) {
      return;
    }
    final generation = ++_loadGeneration;
    final sessionEpoch = readingStatsSessionEpoch;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final loader = widget._loadStats ?? computeLocalReadingStats;
      final result = await loader();
      if (!mounted ||
          generation != _loadGeneration ||
          !readingStatsEnabled.value ||
          sessionEpoch != readingStatsSessionEpoch) {
        return;
      }
      setState(() {
        _snapshot = result;
        _loading = false;
      });
    } catch (_) {
      if (!mounted ||
          generation != _loadGeneration ||
          !readingStatsEnabled.value) {
        return;
      }
      setState(() {
        _loading = false;
        _error = '读取本地统计失败，请稍后重试';
      });
    }
  }

  Future<void> _setEnabled(bool nextValue) async {
    if (_savingToggle) {
      return;
    }
    setState(() {
      _savingToggle = true;
      _error = null;
    });
    var ok = false;
    try {
      ok = await setReadingStatsEnabled(nextValue);
    } catch (_) {
      ok = false;
    }
    if (!mounted) {
      return;
    }
    if (!ok) {
      setState(() {
        _savingToggle = false;
        _error = nextValue ? '未能开启阅读统计，请重试' : '未能关闭阅读统计，请重试';
      });
      return;
    }
    if (!nextValue) {
      _loadGeneration++;
      setState(() {
        _savingToggle = false;
        _snapshot = null;
        _loading = false;
        _error = null;
      });
    } else {
      setState(() {
        _savingToggle = false;
      });
      if (!_loading && _snapshot == null) {
        await _refreshStats();
      }
    }
  }

  Future<void> _openHistoryScreen() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder:
            widget._historyBuilderForTest ??
            (_) => const ComicHistoriesScreen(),
      ),
    );
    if (mounted && readingStatsEnabled.value) {
      await _refreshStats();
    }
  }

  String _formatCount(int value) {
    final str = value.toString();
    if (str.length <= 3) {
      return str;
    }
    final buffer = StringBuffer();
    for (var i = 0; i < str.length; i++) {
      if (i > 0 && (str.length - i) % 3 == 0) {
        buffer.write(',');
      }
      buffer.write(str[i]);
    }
    return buffer.toString();
  }

  ({String value, String? hint}) _formatDownloadStorage(
    ReadingStatsSnapshot stats,
  ) {
    if (stats.completedDownloadsCount == 0) {
      return (value: '0 B', hint: null);
    }
    if (stats.uncachedDownloadSizeCount >= stats.completedDownloadsCount) {
      return (value: '未知', hint: '大小尚未缓存');
    }
    final formatted = formatImageCacheSize(stats.cachedDownloadSizeBytes);
    if (stats.uncachedDownloadSizeCount > 0) {
      return (
        value: '$formatted+',
        hint: '另有 ${stats.uncachedDownloadSizeCount} 本未计算',
      );
    }
    return (value: formatted, hint: null);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final reduceMotion = appShouldReduceMotion(context);

    return ValueListenableBuilder<bool>(
      valueListenable: readingStatsEnabled,
      builder: (BuildContext context, bool enabled, Widget? _) {
        return Scaffold(
          appBar: AppBar(
            centerTitle: false,
            title: const Text('阅读统计'),
            actions: <Widget>[
              if (enabled)
                IconButton(
                  key: readingStatsRefreshButtonKey,
                  tooltip: '刷新统计',
                  icon: const Icon(Icons.refresh),
                  onPressed: _loading ? null : _refreshStats,
                ),
            ],
          ),
          body: SafeArea(
            child: enabled
                ? _buildEnabledBody(context, theme, colorScheme, reduceMotion)
                : _buildDisabledBody(context, theme, colorScheme),
          ),
        );
      },
    );
  }

  Widget _buildDisabledBody(
    BuildContext context,
    ThemeData theme,
    ColorScheme colorScheme,
  ) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 24),
      children: <Widget>[
        _buildPrivacyBanner(theme, colorScheme),
        const SizedBox(height: 16),
        Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Icon(
                      Icons.bar_chart_rounded,
                      size: 28,
                      color: colorScheme.primary,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        '阅读统计已关闭',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  '默认关闭，不执行任何统计查询，也不在首页展示阅读偏好。开启后将仅在打开此页面时按需统计本地阅读记录、离线下载与书签。',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    _error!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.error,
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    key: readingStatsEnableButtonKey,
                    onPressed: _savingToggle ? null : () => _setEnabled(true),
                    icon: const Icon(Icons.insights_outlined),
                    label: Text(_savingToggle ? '正在开启...' : '开启本地阅读统计'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildEnabledBody(
    BuildContext context,
    ThemeData theme,
    ColorScheme colorScheme,
    bool reduceMotion,
  ) {
    final snapshot = _snapshot;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
      children: <Widget>[
        _buildPrivacyBanner(theme, colorScheme),
        const SizedBox(height: 12),
        if (_loading && snapshot == null)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 48),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (_error != null && snapshot == null)
          Card(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    _error!,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colorScheme.error,
                    ),
                  ),
                  const SizedBox(height: 12),
                  FilledButton.tonal(
                    onPressed: _refreshStats,
                    child: const Text('重试'),
                  ),
                ],
              ),
            ),
          )
        else if (snapshot != null) ...[
          if (_loading) ...[
            const LinearProgressIndicator(),
            const SizedBox(height: 12),
          ],
          if (_error != null) ...[
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(
                _error!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.error,
                ),
              ),
            ),
          ],
          _buildOverviewGrid(theme, colorScheme, snapshot),
          if (snapshot.isEmpty) ...[
            const SizedBox(height: 12),
            Card(
              margin: EdgeInsets.zero,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  '暂无本地阅读数据，浏览、阅读或下载漫画后点击右上角刷新即可查看统计。',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
          ],
          const SizedBox(height: 16),
          _buildMonthlyChartCard(theme, colorScheme, snapshot, reduceMotion),
          const SizedBox(height: 16),
          _buildTopTagsCard(theme, colorScheme, snapshot, reduceMotion),
          const SizedBox(height: 16),
          _buildHistoryControlsCard(context, theme, colorScheme),
          const SizedBox(height: 16),
          _buildPrivacyControlsCard(theme, colorScheme),
        ],
      ],
    );
  }

  Widget _buildPrivacyBanner(ThemeData theme, ColorScheme colorScheme) {
    return Card(
      margin: EdgeInsets.zero,
      color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.55),
      elevation: 0,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Icon(
              Icons.privacy_tip_outlined,
              size: 20,
              color: colorScheme.primary,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                '仅在本地按需计算，不上传任何数据，不发起网络请求，也不会在首页展示。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildOverviewGrid(
    ThemeData theme,
    ColorScheme colorScheme,
    ReadingStatsSnapshot stats,
  ) {
    final downloadStorage = _formatDownloadStorage(stats);
    final completionHint = stats.inProgressCount > 0
        ? '进行中 ${_formatCount(stats.inProgressCount)}'
        : (stats.unknownCompletionCount > 0 && stats.completedCount == 0
              ? '页数未知 ${stats.unknownCompletionCount}'
              : null);

    final tiles = <_OverviewMetric>[
      _OverviewMetric(
        label: '已读漫画',
        value: _formatCount(stats.totalComicsRead),
        icon: Icons.menu_book_outlined,
      ),
      _OverviewMetric(
        label: '已读完',
        value: _formatCount(stats.completedCount),
        hint: completionHint,
        icon: Icons.check_circle_outline,
      ),
      _OverviewMetric(
        label: '估算阅读页数',
        value: _formatCount(stats.estimatedPagesRead),
        hint: '按历史页码估算',
        icon: Icons.auto_stories_outlined,
      ),
      _OverviewMetric(
        label: '离线下载',
        value: _formatCount(stats.completedDownloadsCount),
        icon: Icons.download_done_outlined,
      ),
      _OverviewMetric(
        label: '下载占用',
        value: downloadStorage.value,
        hint: downloadStorage.hint,
        icon: Icons.sd_storage_outlined,
      ),
      _OverviewMetric(
        label: '阅读书签',
        value: _formatCount(stats.bookmarkCount),
        icon: Icons.bookmark_outline,
      ),
    ];

    return GridView.builder(
      key: readingStatsOverviewGridKey,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      itemCount: tiles.length,
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 2,
        mainAxisSpacing: 10,
        crossAxisSpacing: 10,
        childAspectRatio: 1.55,
      ),
      itemBuilder: (BuildContext context, int index) {
        final metric = tiles[index];
        return Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Icon(metric.icon, size: 18, color: colorScheme.primary),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        metric.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
                Text(
                  metric.value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (metric.hint != null)
                  Text(
                    metric.hint!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  )
                else
                  const SizedBox(height: 14),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildMonthlyChartCard(
    ThemeData theme,
    ColorScheme colorScheme,
    ReadingStatsSnapshot stats,
    bool reduceMotion,
  ) {
    final maxCount = stats.monthlyCounts.fold<int>(
      0,
      (prev, item) => math.max(prev, item.count),
    );
    return Card(
      key: readingStatsMonthlyChartKey,
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: <Widget>[
                Text(
                  '近 12 个月阅读趋势',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (maxCount > 0)
                  Text(
                    '单月最高 $maxCount 本',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            SizedBox(
              height: 132,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: <Widget>[
                  for (final bucket in stats.monthlyCounts)
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 2),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: <Widget>[
                            if (bucket.count > 0)
                              Text(
                                '${bucket.count}',
                                maxLines: 1,
                                overflow: TextOverflow.clip,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  fontSize: 10,
                                  color: colorScheme.onSurfaceVariant,
                                ),
                              )
                            else
                              const SizedBox(height: 14),
                            const SizedBox(height: 4),
                            Expanded(
                              child: Align(
                                alignment: Alignment.bottomCenter,
                                child: FractionallySizedBox(
                                  widthFactor: 0.72,
                                  heightFactor: maxCount > 0 && bucket.count > 0
                                      ? math.max(0.08, bucket.count / maxCount)
                                      : 0.04,
                                  child: AnimatedContainer(
                                    duration: reduceMotion
                                        ? Duration.zero
                                        : const Duration(milliseconds: 200),
                                    decoration: BoxDecoration(
                                      color: bucket.count > 0
                                          ? colorScheme.primary
                                          : colorScheme.outlineVariant
                                                .withValues(alpha: 0.45),
                                      borderRadius: const BorderRadius.vertical(
                                        top: Radius.circular(4),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              '${bucket.month}月',
                              maxLines: 1,
                              overflow: TextOverflow.clip,
                              style: theme.textTheme.labelSmall?.copyWith(
                                fontSize: 10,
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTopTagsCard(
    ThemeData theme,
    ColorScheme colorScheme,
    ReadingStatsSnapshot stats,
    bool reduceMotion,
  ) {
    final maxTagCount = stats.topTags.isNotEmpty
        ? stats.topTags.first.count
        : 0;
    return Card(
      key: readingStatsTopTagsKey,
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              '高频本地标签',
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 12),
            if (stats.topTags.isEmpty)
              Text(
                '暂无已缓存的本地标签数据。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              )
            else
              Column(
                children: <Widget>[
                  for (var i = 0; i < stats.topTags.length; i++) ...[
                    if (i > 0) const SizedBox(height: 10),
                    _buildTagRow(
                      theme,
                      colorScheme,
                      rank: i + 1,
                      item: stats.topTags[i],
                      maxCount: maxTagCount,
                      reduceMotion: reduceMotion,
                    ),
                  ],
                ],
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildTagRow(
    ThemeData theme,
    ColorScheme colorScheme, {
    required int rank,
    required TagFrequency item,
    required int maxCount,
    required bool reduceMotion,
  }) {
    final ratio = maxCount > 0 ? item.count / maxCount : 0.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            SizedBox(
              width: 24,
              child: Text(
                '#$rank',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: colorScheme.primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            Expanded(
              child: Text(
                item.tag,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium,
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '${item.count} 本',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: TweenAnimationBuilder<double>(
            tween: Tween<double>(begin: ratio, end: ratio),
            duration: reduceMotion
                ? Duration.zero
                : const Duration(milliseconds: 200),
            builder: (BuildContext context, double value, Widget? _) {
              return LinearProgressIndicator(
                value: value,
                minHeight: 6,
                backgroundColor: colorScheme.surfaceContainerHighest,
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildHistoryControlsCard(
    BuildContext context,
    ThemeData theme,
    ColorScheme colorScheme,
  ) {
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: <Widget>[
          ListTile(
            key: readingStatsHistoryShortcutKey,
            leading: const Icon(Icons.history_outlined),
            title: const Text('管理阅读历史'),
            subtitle: const Text('查看或清除本地阅读记录，返回后自动刷新统计'),
            trailing: const Icon(Icons.chevron_right),
            onTap: _openHistoryScreen,
          ),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.auto_delete_outlined),
            title: const Text('阅读记录保存时长'),
            subtitle: const Text('调整本地历史记录自动清理周期'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => chooseViewLogClean(context),
          ),
        ],
      ),
    );
  }

  Widget _buildPrivacyControlsCard(ThemeData theme, ColorScheme colorScheme) {
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          SwitchListTile.adaptive(
            key: readingStatsBottomSwitchKey,
            secondary: const Icon(Icons.bar_chart_rounded),
            title: const Text('启用本地阅读统计'),
            subtitle: const Text('关闭后立即隐藏统计结果，不删除历史与下载'),
            value: true,
            onChanged: _savingToggle
                ? null
                : (bool value) => _setEnabled(value),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: OutlinedButton.icon(
              key: readingStatsResetAndHideButtonKey,
              style: OutlinedButton.styleFrom(
                foregroundColor: colorScheme.error,
                side: BorderSide(
                  color: colorScheme.error.withValues(alpha: 0.6),
                ),
              ),
              onPressed: _savingToggle ? null : () => _setEnabled(false),
              icon: const Icon(Icons.visibility_off_outlined),
              label: Text(_savingToggle ? '正在处理...' : '重置并隐藏统计'),
            ),
          ),
        ],
      ),
    );
  }
}

class _OverviewMetric {
  final String label;
  final String value;
  final String? hint;
  final IconData icon;

  const _OverviewMetric({
    required this.label,
    required this.value,
    this.hint,
    required this.icon,
  });
}
