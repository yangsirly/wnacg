import 'dart:async';

import 'package:flutter/material.dart';
import 'package:wnacg/backend/home.dart' as home_backend;
import 'package:wnacg/basic/cates.dart';
import 'package:wnacg/basic/commons.dart' show defaultToast;
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/configs/themes.dart' show simpleModeEnabled;
import 'package:wnacg/lab/discover/discover_store.dart'
    show normalizeDiscoverOrigin;
import 'package:wnacg/lab/discover/feed_personalization_coordinator.dart';
import 'package:wnacg/screens/browser_screen.dart';
import 'package:wnacg/screens/comic_info_screen.dart';
import 'package:wnacg/screens/search_screen.dart';

import 'components/comic_quick_action_sheet.dart';
import 'components/content_error.dart';
import 'components/content_loading.dart';
import 'components/detail_cover_motion.dart';
import 'components/error_types.dart';
import 'components/images.dart';
import 'components/main_tab_header.dart';
import 'components/quick_resume.dart';

const Key homeCategoryActionKey = Key('HOME_CATEGORY_ACTION');
const Key homeRetryAreaKey = Key('HOME_RETRY_AREA');
const Key homeSwitchMirrorButtonKey = Key('HOME_SWITCH_MIRROR_BUTTON');
const Key homeVerifyWebViewButtonKey = Key('HOME_VERIFY_WEBVIEW_BUTTON');
const Key homeReloginButtonKey = Key('HOME_RELOGIN_BUTTON');

class HomeScreen extends StatefulWidget {
  final VoidCallback? onOpenUpdates;
  @visibleForTesting
  final String? operatingSystemOverride;
  @visibleForTesting
  final Future<bool?> Function(BuildContext context)? onVerifyChallengeForTest;
  @visibleForTesting
  final Future<bool?> Function(BuildContext context)? onReloginForTest;

  const HomeScreen({
    this.onOpenUpdates,
    this.operatingSystemOverride,
    this.onVerifyChallengeForTest,
    this.onReloginForTest,
    super.key,
  });

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  late final QuickResumeRefreshController _quickResume;

  home_backend.HomePageResult? _result;
  bool _loading = true;
  Object? _error;
  int _loadSeq = 0;
  String _loadedHost = '';

  bool get _showQuickResume => _quickResume.hasQuickResume;

  void _openSearch() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) => const SearchScreen(keyword: ''),
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    _loadedHost = host;
    hostEvent.addListener(_onHostChanged);
    _quickResume = QuickResumeRefreshController(
      owner: 'home',
      onStateChanged: () {
        if (mounted) {
          setState(() {});
        }
      },
    );
    unawaited(_loadHome());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _quickResume.syncDependencies(context);
  }

  @override
  void dispose() {
    _loadSeq++;
    _quickResume.dispose();
    hostEvent.removeListener(_onHostChanged);
    super.dispose();
  }

  void _onHostChanged() {
    if (!mounted) {
      return;
    }
    if (_loadedHost == host && _result != null) {
      return;
    }
    _loadedHost = host;
    unawaited(_loadHome(clearExisting: true));
    _quickResume.requestRefresh();
  }

  Future<void> _loadHome({
    bool clearExisting = false,
    bool showErrorToastIfHasData = false,
  }) async {
    final seq = ++_loadSeq;
    final targetHost = host;
    _loadedHost = targetHost;
    if (mounted) {
      setState(() {
        if (clearExisting) {
          _result = null;
        }
        _loading = true;
        _error = null;
      });
    }
    try {
      final fetched = await home_backend.fetchHomePage(host: targetHost);
      if (!mounted ||
          seq != _loadSeq ||
          normalizeDiscoverOrigin(targetHost) !=
              normalizeDiscoverOrigin(host)) {
        return;
      }
      final personalized = await feedPersonalizationCoordinator
          .personalizeHomePage(
            origin: targetHost,
            pageResult: fetched,
            isStillCurrent: () => mounted && seq == _loadSeq,
          );
      if (!mounted ||
          seq != _loadSeq ||
          normalizeDiscoverOrigin(targetHost) !=
              normalizeDiscoverOrigin(host)) {
        return;
      }
      setState(() {
        _result = personalized;
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted || seq != _loadSeq) {
        return;
      }
      if (_result != null && showErrorToastIfHasData) {
        setState(() {
          _loading = false;
        });
        final isNetwork = errorType('$e') == ERROR_TYPE_NETWORK;
        defaultToast(context, isNetwork ? '连接不上啦, 请检查网络' : '刷新失败，请稍后重试');
        return;
      }
      setState(() {
        _loading = false;
        _error = e;
      });
    }
  }

  Future<void> _handleQuickResumeTap() {
    return _quickResume.handleTap(context, canLaunch: _showQuickResume);
  }

  Future<void> _chooseCategory() async {
    final chosen = await chooseCate(context);
    if (!mounted || chosen == null) {
      return;
    }
    final cate = sanitizeCateValue(chosen);
    if (cate.isEmpty) {
      _openUpdatesTab();
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) =>
            BrowserScreen(cate: cate, onOpenUpdates: widget.onOpenUpdates),
      ),
    );
  }

  void _openUpdatesTab() {
    if (widget.onOpenUpdates != null) {
      widget.onOpenUpdates!.call();
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => const BrowserScreen(),
      ),
    );
  }

  void _openSectionMore(home_backend.HomeSection section) {
    final cateId = section.cateId;
    if (cateId == null) {
      return;
    }
    if (cateId.isEmpty) {
      _openUpdatesTab();
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) =>
            BrowserScreen(cate: cateId, onOpenUpdates: widget.onOpenUpdates),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Scaffold(
      appBar: buildMainTabAppBar(
        context: context,
        compactTitleSpacing: _showQuickResume,
        title: QuickResumeTitleBar(
          title: '首页',
          showQuickResume: _showQuickResume,
          busy: _quickResume.opening,
          onQuickResume: _handleQuickResumeTap,
        ),
        extraPrimaryActions: [
          IconButton(
            key: homeCategoryActionKey,
            tooltip: '分类浏览',
            onPressed: _chooseCategory,
            icon: const Icon(Icons.category_outlined),
          ),
        ],
        onDiscovery: () => openRecommendDiscoveryScreen(context),
        onSearch: _openSearch,
      ),
      body: _buildBody(context),
    );
  }

  Widget _buildBody(BuildContext context) {
    final result = _result;
    if (result == null) {
      if (_loading) {
        return const ContentLoading();
      }
      return ContentError(
        error: _error,
        stackTrace: null,
        onRefresh: () => _loadHome(),
        showDetail: false,
        refreshOnHostChange: false,
        fallbackMessage: '首页加载失败',
        retryHint: '(点击重试)',
        fallbackIcon: Icons.sync_problem_rounded,
        retryAreaKey: homeRetryAreaKey,
        verifyWebViewButtonKey: homeVerifyWebViewButtonKey,
        reloginButtonKey: homeReloginButtonKey,
        switchMirrorButtonKey: homeSwitchMirrorButtonKey,
        onVerifyChallenge: widget.onVerifyChallengeForTest,
        onRelogin: widget.onReloginForTest,
        operatingSystemOverride: widget.operatingSystemOverride,
      );
    }

    return RefreshIndicator(
      onRefresh: () => _loadHome(showErrorToastIfHasData: true),
      child: ListView.builder(
        key: const PageStorageKey<String>('home_sections_list'),
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.only(bottom: 16),
        itemCount: result.sections.length,
        itemBuilder: (BuildContext context, int index) {
          final section = result.sections[index];
          return _HomeSectionBlock(
            section: section,
            showDivider: index > 0,
            onMore: section.cateId != null
                ? () => _openSectionMore(section)
                : null,
          );
        },
      ),
    );
  }
}

class _HomeSectionBlock extends StatelessWidget {
  final home_backend.HomeSection section;
  final bool showDivider;
  final VoidCallback? onMore;

  const _HomeSectionBlock({
    required this.section,
    required this.showDivider,
    this.onMore,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final screenWidth = MediaQuery.sizeOf(context).width;
    final cardWidth = screenWidth < 360
        ? 106.0
        : screenWidth < 440
        ? 120.0
        : 130.0;
    final coverH = (cardWidth * coverHeight / coverWidth).roundToDouble();
    final textScale = MediaQuery.textScalerOf(context);
    final hasSubtitles = section.items.any((item) => item.subtitle.isNotEmpty);
    final titleHeight = (textScale.scale(13) * 2 * 1.3).ceilToDouble() + 8;
    final subtitleHeight = hasSubtitles
        ? (textScale.scale(11) * 1.3).ceilToDouble() + 4
        : 0.0;
    final railHeight = coverH + titleHeight + subtitleHeight + 8;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (showDivider)
          Padding(
            padding: EdgeInsets.symmetric(
              horizontal: simpleModeEnabled ? 0 : 14,
            ),
            child: const Divider(height: 1),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 4, 8, 4),
          child: Row(
            children: [
              Expanded(
                child: CcText(
                  section.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: simpleModeEnabled
                        ? FontWeight.w600
                        : FontWeight.w700,
                  ),
                ),
              ),
              if (onMore != null)
                TextButton(
                  key: Key('HOME_SECTION_MORE_${section.id}'),
                  onPressed: onMore,
                  style: TextButton.styleFrom(
                    foregroundColor: theme.colorScheme.onSurface,
                    minimumSize: const Size(48, 48),
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [Text('更多'), Icon(Icons.chevron_right, size: 16)],
                  ),
                ),
            ],
          ),
        ),
        SizedBox(
          height: railHeight,
          child: ListView.separated(
            key: PageStorageKey<String>('home_section_${section.id}'),
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            itemCount: section.items.length,
            separatorBuilder: (_, _) => const SizedBox(width: 10),
            itemBuilder: (BuildContext context, int index) {
              return _HomeComicCard(
                item: section.items[index],
                width: cardWidth,
                coverHeight: coverH,
              );
            },
          ),
        ),
      ],
    );
  }
}

class _HomeComicCard extends StatelessWidget {
  final home_backend.HomeComicItem item;
  final double width;
  final double coverHeight;

  const _HomeComicCard({
    required this.item,
    required this.width,
    required this.coverHeight,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final subtitleColor = theme.colorScheme.onSurfaceVariant;
    final coverRadius = BorderRadius.circular(simpleModeEnabled ? 6 : 10);
    return ComicDetailCoverRegion(
      key: ValueKey<int>(item.comic.id),
      builder:
          (BuildContext context, ComicDetailCoverSourceHandle coverHandle) {
            return SizedBox(
              width: width,
              child: InkWell(
                borderRadius: coverRadius,
                onTap: () {
                  pushComicDetailRoute<void>(
                    context,
                    source: coverHandle,
                    builder: (BuildContext context) =>
                        ComicInfoScreen(item.comic),
                  );
                },
                onLongPress: () {
                  unawaited(
                    showComicQuickActionSheet(context, comic: item.comic),
                  );
                },
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: width,
                      height: coverHeight,
                      child: ClipRRect(
                        borderRadius: coverRadius,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            ComicDetailCoverSource(
                              handle: coverHandle,
                              borderRadius: coverRadius,
                              child: ComicImage(
                                url: item.comic.cover,
                                width: width,
                                height: coverHeight,
                                ignoreFormat: true,
                                resizeToDisplay: true,
                                enableLongPressMenu: false,
                              ),
                            ),
                            if (item.badges.isNotEmpty)
                              Positioned(
                                top: 4,
                                left: 4,
                                right: 4,
                                child: Wrap(
                                  runSpacing: 3,
                                  children: [
                                    for (final badge in item.badges)
                                      Container(
                                        margin: const EdgeInsets.only(right: 3),
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 5,
                                          vertical: 1.5,
                                        ),
                                        decoration: BoxDecoration(
                                          color: Colors.black.withValues(
                                            alpha: 0.7,
                                          ),
                                          borderRadius: BorderRadius.circular(
                                            4,
                                          ),
                                        ),
                                        child: CcText(
                                          badge,
                                          maxLines: 1,
                                          style: const TextStyle(
                                            color: Colors.white,
                                            fontSize: 10,
                                            height: 1.15,
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 5),
                    CcText(
                      item.comic.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13, height: 1.25),
                    ),
                    if (item.subtitle.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      CcText(
                        item.subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          height: 1.2,
                          color: subtitleColor,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            );
          },
    );
  }
}
