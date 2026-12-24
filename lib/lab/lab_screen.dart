import 'dart:async';

import 'package:flutter/material.dart';
import 'package:wnacg/lab/discover/creator_watch_screen.dart';
import 'package:wnacg/lab/discover/discover_access.dart';
import 'package:wnacg/lab/discover/discover_screen.dart';
import 'package:wnacg/lab/recommend/recommend_screen.dart';

const Key labRecommendEntryKey = Key('LAB_RECOMMEND_ENTRY');
const Key labDiscoverEntryKey = Key('LAB_DISCOVER_ENTRY');
const Key labCreatorWatchEntryKey = Key('LAB_CREATOR_WATCH_ENTRY');
const Key labDiscoverSwitchKey = Key('LAB_DISCOVER_SWITCH');
const Key labDiscoverErrorKey = Key('LAB_DISCOVER_ERROR');

class LabScreen extends StatefulWidget {
  final WidgetBuilder? _recommendBuilderForTest;
  final WidgetBuilder? _discoverBuilderForTest;
  final WidgetBuilder? _creatorWatchBuilderForTest;

  const LabScreen({
    super.key,
    @visibleForTesting WidgetBuilder? recommendBuilderForTest,
    @visibleForTesting WidgetBuilder? discoverBuilderForTest,
    @visibleForTesting WidgetBuilder? creatorWatchBuilderForTest,
  }) : _recommendBuilderForTest = recommendBuilderForTest,
       _discoverBuilderForTest = discoverBuilderForTest,
       _creatorWatchBuilderForTest = creatorWatchBuilderForTest;

  @override
  State<LabScreen> createState() => _LabScreenState();
}

class _LabScreenState extends State<LabScreen> {
  bool _discoverLoading = true;
  bool _discoverSaving = false;
  String? _discoverError;

  bool get _discoverBusy => _discoverLoading || _discoverSaving;

  @override
  void initState() {
    super.initState();
    unawaited(_loadDiscoverState());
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

  void _openRecommend(BuildContext context) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder:
            widget._recommendBuilderForTest ?? (_) => const RecommendScreen(),
      ),
    );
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
                  Semantics(
                    container: true,
                    child: ListTile(
                      key: labRecommendEntryKey,
                      leading: const Icon(Icons.auto_awesome_outlined),
                      title: const Text('阅读偏好'),
                      subtitle: const Text('本机标签排序、个性发现、导入与偏好分享'),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => _openRecommend(context),
                    ),
                  ),
                  const Divider(height: 1),
                  ValueListenableBuilder<bool>(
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
                  Semantics(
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
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
