import 'dart:async';

import 'package:flutter/material.dart';
import 'package:wnacg/configs/themes.dart';
import 'package:wnacg/lab/discover/creator_watch_screen.dart';
import 'package:wnacg/lab/discover/discover_access.dart';
import 'package:wnacg/lab/discover/discover_screen.dart';
import 'package:wnacg/lab/stats/reading_stats_access.dart';
import 'package:wnacg/lab/stats/reading_stats_screen.dart';
import 'package:wnacg/screens/settings_search.dart';

// Kept for test symbol compatibility; 阅读偏好 moved out of Lab to FavouriteScreen AppBar.
const Key labRecommendEntryKey = Key('LAB_RECOMMEND_ENTRY');
const Key labDiscoverEntryKey = Key('LAB_DISCOVER_ENTRY');
const Key labCreatorWatchEntryKey = Key('LAB_CREATOR_WATCH_ENTRY');
const Key labDiscoverSwitchKey = Key('LAB_DISCOVER_SWITCH');
const Key labDiscoverErrorKey = Key('LAB_DISCOVER_ERROR');
const Key labReadingStatsEntryKey = Key('LAB_READING_STATS_ENTRY');
const Key labReadingStatsSwitchKey = Key('LAB_READING_STATS_SWITCH');
const Key labReadingStatsErrorKey = Key('LAB_READING_STATS_ERROR');

class LabScreen extends StatefulWidget {
  final String? highlightSettingId;
  final WidgetBuilder? _discoverBuilderForTest;
  final WidgetBuilder? _creatorWatchBuilderForTest;
  final WidgetBuilder? _readingStatsBuilderForTest;

  const LabScreen({
    super.key,
    this.highlightSettingId,
    @visibleForTesting WidgetBuilder? discoverBuilderForTest,
    @visibleForTesting WidgetBuilder? creatorWatchBuilderForTest,
    @visibleForTesting WidgetBuilder? readingStatsBuilderForTest,
  }) : _discoverBuilderForTest = discoverBuilderForTest,
       _creatorWatchBuilderForTest = creatorWatchBuilderForTest,
       _readingStatsBuilderForTest = readingStatsBuilderForTest;

  @override
  State<LabScreen> createState() => _LabScreenState();
}

class _LabScreenState extends State<LabScreen> {
  bool _discoverLoading = true;
  bool _discoverSaving = false;
  String? _discoverError;
  bool _readingStatsLoading = true;
  bool _readingStatsSaving = false;
  String? _readingStatsError;
  String? _activeHighlightId;
  Timer? _highlightTimer;
  final GlobalKey _discoverSlotKey = GlobalKey();
  final GlobalKey _creatorWatchSlotKey = GlobalKey();
  final GlobalKey _readingStatsSlotKey = GlobalKey();

  bool get _discoverBusy => _discoverLoading || _discoverSaving;
  bool get _readingStatsBusy => _readingStatsLoading || _readingStatsSaving;

  @override
  void initState() {
    super.initState();
    _activeHighlightId = widget.highlightSettingId;
    if (_activeHighlightId != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final targetKey = _activeHighlightId == 'lab_discover'
            ? _discoverSlotKey
            : _activeHighlightId == 'lab_creator_watch'
            ? _creatorWatchSlotKey
            : _activeHighlightId == 'lab_reading_stats'
            ? _readingStatsSlotKey
            : null;
        final targetContext = targetKey?.currentContext;
        if (targetContext != null) {
          final reduceMotion = appShouldReduceMotion(context);
          Scrollable.ensureVisible(
            targetContext,
            alignment: 0.2,
            duration: reduceMotion
                ? Duration.zero
                : const Duration(milliseconds: 260),
          );
        }
        _highlightTimer = Timer(const Duration(milliseconds: 1400), () {
          if (mounted) {
            setState(() => _activeHighlightId = null);
          }
        });
      });
    }
    unawaited(_loadDiscoverState());
    unawaited(_loadReadingStatsState());
  }

  @override
  void dispose() {
    _highlightTimer?.cancel();
    super.dispose();
  }

  Future<void> _loadDiscoverState() async {
    try {
      await loadDiscoverEnabled();
      if (!mounted) {
        return;
      }
      setState(() {
        _discoverLoading = false;
      });
    } catch (_) {
      if (!mounted) {
        return;
      }
      setState(() {
        _discoverLoading = false;
        _discoverError = '读取状态失败，请稍后重试';
      });
    }
  }

  Future<void> _toggleDiscover(bool nextValue) async {
    if (_discoverBusy) {
      return;
    }
    setState(() {
      _discoverSaving = true;
      _discoverError = null;
    });
    bool ok = false;
    try {
      ok = await setDiscoverEnabled(nextValue);
    } catch (_) {
      ok = false;
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _discoverSaving = false;
      if (!ok) {
        _discoverError = nextValue ? '未能保存开启状态，请重试' : '未能保存关闭状态，请重试';
      }
    });
  }

  void _openDiscover(BuildContext context) {
    if (_discoverBusy) {
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder:
            widget._discoverBuilderForTest ?? (_) => const DiscoverScreen(),
      ),
    );
  }

  Future<void> _loadReadingStatsState() async {
    try {
      await loadReadingStatsEnabled();
      if (!mounted) {
        return;
      }
      setState(() {
        _readingStatsLoading = false;
      });
    } catch (_) {
      if (!mounted) {
        return;
      }
      setState(() {
        _readingStatsLoading = false;
        _readingStatsError = '读取状态失败，请稍后重试';
      });
    }
  }

  Future<void> _toggleReadingStats(bool nextValue) async {
    if (_readingStatsBusy) {
      return;
    }
    setState(() {
      _readingStatsSaving = true;
      _readingStatsError = null;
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
    setState(() {
      _readingStatsSaving = false;
      if (!ok) {
        _readingStatsError = nextValue ? '未能保存开启状态，请重试' : '未能保存关闭状态，请重试';
      }
    });
  }

  void _openReadingStats(BuildContext context) {
    if (_readingStatsBusy) {
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder:
            widget._readingStatsBuilderForTest ??
            (_) => const ReadingStatsScreen(),
      ),
    );
  }

  void _openCreatorWatch(BuildContext context) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder:
            widget._creatorWatchBuilderForTest ??
            (_) => const CreatorWatchScreen(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final mutedColor = colorScheme.onSurface.withValues(alpha: 0.68);

    return Scaffold(
      appBar: AppBar(centerTitle: false, title: const Text('实验室')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.only(left: 4, bottom: 8),
              child: Text(
                '可选功能',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                  color: mutedColor,
                ),
              ),
            ),
            Card(
              margin: EdgeInsets.zero,
              clipBehavior: Clip.antiAlias,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  SettingsHighlightContainer(
                    key: _discoverSlotKey,
                    settingId: 'lab_discover',
                    highlighted: _activeHighlightId == 'lab_discover',
                    child: ValueListenableBuilder<bool>(
                      valueListenable: discoverEnabled,
                      builder: (BuildContext context, bool enabled, Widget? _) {
                        if (!enabled) {
                          return SwitchListTile.adaptive(
                            key: labDiscoverSwitchKey,
                            secondary: const Icon(Icons.tune_rounded),
                            title: const Text('发现筛选'),
                            subtitle: Text(
                              _discoverSaving
                                  ? '正在保存...'
                                  : '默认关闭，开启后可筛选已加载的更新与排行',
                            ),
                            value: false,
                            onChanged: _discoverBusy
                                ? null
                                : (bool value) => _toggleDiscover(value),
                          );
                        }
                        return Semantics(
                          container: true,
                          child: ListTile(
                            key: labDiscoverEntryKey,
                            leading: const Icon(Icons.tune_rounded),
                            title: const Text('发现筛选'),
                            subtitle: Text(
                              _discoverSaving ? '正在保存...' : '已开启，点按进入关键词订阅与筛选',
                            ),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Tooltip(
                                  message: '关闭发现筛选',
                                  child: Semantics(
                                    label: '关闭发现筛选',
                                    child: Switch.adaptive(
                                      key: labDiscoverSwitchKey,
                                      value: true,
                                      onChanged: _discoverBusy
                                          ? null
                                          : (bool value) =>
                                                _toggleDiscover(value),
                                    ),
                                  ),
                                ),
                                const Icon(Icons.chevron_right),
                              ],
                            ),
                            onTap: _discoverBusy
                                ? null
                                : () => _openDiscover(context),
                          ),
                        );
                      },
                    ),
                  ),
                  if (_discoverError != null)
                    Padding(
                      key: labDiscoverErrorKey,
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                      child: Text(
                        _discoverError!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.error,
                        ),
                      ),
                    ),
                  const Divider(height: 1),
                  SettingsHighlightContainer(
                    key: _creatorWatchSlotKey,
                    settingId: 'lab_creator_watch',
                    highlighted: _activeHighlightId == 'lab_creator_watch',
                    child: Semantics(
                      container: true,
                      child: ListTile(
                        key: labCreatorWatchEntryKey,
                        leading: const Icon(Icons.people_outline),
                        title: const Text('画师关注'),
                        subtitle: const Text('关注画师名称与别名，查看标题匹配候选'),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => _openCreatorWatch(context),
                      ),
                    ),
                  ),
                  const Divider(height: 1),
                  SettingsHighlightContainer(
                    key: _readingStatsSlotKey,
                    settingId: 'lab_reading_stats',
                    highlighted: _activeHighlightId == 'lab_reading_stats',
                    child: ValueListenableBuilder<bool>(
                      valueListenable: readingStatsEnabled,
                      builder: (BuildContext context, bool enabled, Widget? _) {
                        if (!enabled) {
                          return SwitchListTile.adaptive(
                            key: labReadingStatsSwitchKey,
                            secondary: const Icon(Icons.bar_chart_rounded),
                            title: const Text('阅读统计'),
                            subtitle: Text(
                              _readingStatsSaving
                                  ? '正在保存...'
                                  : '默认关闭，开启后按需统计本地阅读记录、下载与书签',
                            ),
                            value: false,
                            onChanged: _readingStatsBusy
                                ? null
                                : (bool value) => _toggleReadingStats(value),
                          );
                        }
                        return Semantics(
                          container: true,
                          child: ListTile(
                            key: labReadingStatsEntryKey,
                            leading: const Icon(Icons.bar_chart_rounded),
                            title: const Text('阅读统计'),
                            subtitle: Text(
                              _readingStatsSaving
                                  ? '正在保存...'
                                  : '已开启，点按查看本地阅读总量、标签与趋势',
                            ),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Tooltip(
                                  message: '关闭阅读统计',
                                  child: Semantics(
                                    label: '关闭阅读统计',
                                    child: Switch.adaptive(
                                      key: labReadingStatsSwitchKey,
                                      value: true,
                                      onChanged: _readingStatsBusy
                                          ? null
                                          : (bool value) =>
                                                _toggleReadingStats(value),
                                    ),
                                  ),
                                ),
                                const Icon(Icons.chevron_right),
                              ],
                            ),
                            onTap: _readingStatsBusy
                                ? null
                                : () => _openReadingStats(context),
                          ),
                        );
                      },
                    ),
                  ),
                  if (_readingStatsError != null)
                    Padding(
                      key: labReadingStatsErrorKey,
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                      child: Text(
                        _readingStatsError!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.error,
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
}
