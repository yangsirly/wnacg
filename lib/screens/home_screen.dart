import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:wnacg/backend/home.dart' as home_backend;
import 'package:wnacg/basic/cates.dart';
import 'package:wnacg/basic/commons.dart' show defaultToast;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/configs/themes.dart'
    show appShouldReduceMotion, simpleModeEnabled;
import 'package:wnacg/lab/discover/discover_models.dart';
import 'package:wnacg/lab/discover/discover_store.dart'
    show normalizeDiscoverOrigin;
import 'package:wnacg/lab/discover/feed_personalization_coordinator.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart'
    show labTagRecommendController;
import 'package:wnacg/screens/browser_screen.dart';
import 'package:wnacg/screens/comic_info_screen.dart';
import 'package:wnacg/screens/search_screen.dart';

import 'components/comic_quick_action_sheet.dart';
import 'components/content_error.dart';
import 'components/detail_cover_motion.dart';
import 'components/error_types.dart';
import 'components/feed_exclusion_controller.dart';
import 'components/feed_exclusion_widgets.dart';
import 'components/images.dart';
import 'components/main_tab_header.dart';
import 'components/quick_resume.dart';
import 'components/skeleton_loader.dart'
    show HomeScreenSkeleton, SkeletonContentSwitcher;

const Key homeCategoryActionKey = Key('HOME_CATEGORY_ACTION');
const Key homeDiscoveryEntryCardKey = Key('HOME_DISCOVERY_ENTRY_CARD');
const Key homeRetryAreaKey = Key('HOME_RETRY_AREA');
const Key homeSwitchMirrorButtonKey = Key('HOME_SWITCH_MIRROR_BUTTON');
const Key homeVerifyWebViewButtonKey = Key('HOME_VERIFY_WEBVIEW_BUTTON');
const Key homeReloginButtonKey = Key('HOME_RELOGIN_BUTTON');

class HomeScreen extends StatefulWidget {
  final VoidCallback? onOpenUpdates;
  final ValueListenable<int>? reselectListenable;
  @visibleForTesting
  final String? operatingSystemOverride;
  @visibleForTesting
  final Future<bool?> Function(BuildContext context)? onVerifyChallengeForTest;

  const HomeScreen({
    this.onOpenUpdates,
    this.reselectListenable,
    this.operatingSystemOverride,
    this.onVerifyChallengeForTest,
    super.key,
  });

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  static const String _exclusionScopeKey = 'home';

  late final QuickResumeRefreshController _quickResume;
  final ScrollController _scrollController = ScrollController();
  late final FeedExclusionController _exclusionController =
      FeedExclusionController(
        source: DiscoverSource.updates,
        sources: DiscoverSource.values,
        discoverFeedExclusionsEnabledReader: () =>
            feedPersonalizationCoordinator.discoverFeedExclusionsActive,
        loadSourceRules: (source) =>
            feedPersonalizationCoordinator.loadSourceRules(source),
        loadBridgedPreferences: () =>
            feedPersonalizationCoordinator.loadBridgedPreferences(),
        ensureMatcherLoaded: () =>
            feedPersonalizationCoordinator.ensureMatcherLoaded(),
        metadataIndexProvider: () =>
            feedPersonalizationCoordinator.metadataIndex,
        tagCacheProvider: () => feedPersonalizationCoordinator.tagCache,
      );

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
    widget.reselectListenable?.addListener(_onTabReselected);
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
  void didUpdateWidget(covariant HomeScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.reselectListenable != widget.reselectListenable) {
      oldWidget.reselectListenable?.removeListener(_onTabReselected);
      widget.reselectListenable?.addListener(_onTabReselected);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _quickResume.syncDependencies(context);
  }

  @override
  void dispose() {
    _loadSeq++;
    widget.reselectListenable?.removeListener(_onTabReselected);
    _scrollController.dispose();
    _quickResume.dispose();
    _exclusionController.dispose();
    hostEvent.removeListener(_onHostChanged);
    super.dispose();
  }

  void _onTabReselected() {
    if (!mounted || !_scrollController.hasClients) {
      return;
    }
    final position = _scrollController.position;
    if (position.pixels <= 0) {
      return;
    }
    if (appShouldReduceMotion(context) ||
        MediaQuery.disableAnimationsOf(context)) {
      _scrollController.jumpTo(0.0);
    } else {
      unawaited(
        _scrollController.animateTo(
          0.0,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
        ),
      );
    }
  }

  void _onHostChanged() {
    if (!mounted) {
      return;
    }
    if (_loadedHost == host && _result != null) {
      return;
    }
    _loadedHost = host;
    _exclusionController.clearAllScopes(resetShowAll: true);
    unawaited(_loadHome(clearExisting: true));
    _quickResume.requestRefresh();
  }

  Future<void> _loadHome({
    bool clearExisting = false,
    bool showErrorToastIfHasData = false,
    bool resetShowAll = false,
  }) async {
    final seq = ++_loadSeq;
    final targetHost = host;
    _loadedHost = targetHost;
    if (resetShowAll) {
      _exclusionController.resetShowAllExcluded();
    }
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
      final allComics = <ComicSimple>[
        for (final section in fetched.sections)
          for (final item in section.items) item.comic,
      ];
      feedPersonalizationCoordinator.observeHomeComics(
        origin: targetHost,
        comics: allComics,
        isStillCurrent: () => mounted && seq == _loadSeq,
      );
      await _exclusionController.preparePage(
        origin: targetHost,
        scopeKey: _exclusionScopeKey,
        comics: allComics,
        channelKey: 'home',
        channelLabel: '首页',
        page: 1,
        isStillCurrent: () =>
            mounted &&
            seq == _loadSeq &&
            normalizeDiscoverOrigin(targetHost) ==
                normalizeDiscoverOrigin(host),
      );
      if (!mounted ||
          seq != _loadSeq ||
          normalizeDiscoverOrigin(targetHost) !=
              normalizeDiscoverOrigin(host)) {
        return;
      }
      _exclusionController.syncLoadedItems(
        _exclusionScopeKey,
        allComics,
        origin: targetHost,
        channelKey: 'home',
        channelLabel: '首页',
      );
      setState(() {
        _result = fetched;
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
        final isNetwork = errorType('$e') == errorTypeNetwork;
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
      body: SkeletonContentSwitcher(child: _buildBody(context)),
    );
  }

  Widget _buildBody(BuildContext context) {
    final result = _result;
    if (result == null) {
      if (_loading) {
        return const HomeScreenSkeleton();
      }
      return ContentError(
        key: const ValueKey<String>('home_body_error'),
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
        operatingSystemOverride: widget.operatingSystemOverride,
      );
    }

    return ListenableBuilder(
      key: const ValueKey<String>('home_body_content'),
      listenable: _exclusionController,
      builder: (context, _) {
        final itemFilter = _exclusionController.itemFilterFor(
          _exclusionScopeKey,
        );
        final hiddenCount = _exclusionController.hiddenCountFor(
          _exclusionScopeKey,
        );
        final showAllExcluded = _exclusionController.showAllExcluded;
        final List<home_backend.HomeSection> visibleSections;
        if (itemFilter == null) {
          visibleSections = result.sections;
        } else {
          final filtered = <home_backend.HomeSection>[];
          for (final section in result.sections) {
            final visibleItems = <home_backend.HomeComicItem>[
              for (final item in section.items)
                if (itemFilter(item.comic)) item,
            ];
            if (visibleItems.isEmpty) {
              continue;
            }
            filtered.add(
              home_backend.HomeSection(
                id: section.id,
                title: section.title,
                morePath: section.morePath,
                cateId: section.cateId,
                items: List<home_backend.HomeComicItem>.unmodifiable(
                  visibleItems,
                ),
              ),
            );
          }
          visibleSections = filtered;
        }
        final allExcluded =
            itemFilter != null && visibleSections.isEmpty && hiddenCount > 0;
        return Column(
          children: [
            FeedExclusionStatusStrip(
              hiddenCount: hiddenCount,
              showAllExcluded: showAllExcluded,
              onToggleShowAll: _exclusionController.toggleShowAllExcluded,
              onOpenPreferences: () => openReadingPreferencesScreen(context),
            ),
            Expanded(
              child: RefreshIndicator(
                onRefresh: () => _loadHome(
                  showErrorToastIfHasData: true,
                  resetShowAll: true,
                ),
                child: allExcluded
                    ? FeedExclusionEmptyView.nonPaginated(
                        hiddenCount: hiddenCount,
                        onShowAll: () =>
                            _exclusionController.setShowAllExcluded(true),
                        onOpenPreferences: () =>
                            openReadingPreferencesScreen(context),
                      )
                    : ListView.builder(
                        key: const PageStorageKey<String>('home_sections_list'),
                        controller: _scrollController,
                        physics: const AlwaysScrollableScrollPhysics(),
                        padding: const EdgeInsets.only(bottom: 16),
                        itemCount: visibleSections.length + 1,
                        itemBuilder: (BuildContext context, int index) {
                          if (index == 0) {
                            return _HomeDiscoveryEntryCard(
                              onTap: () =>
                                  openRecommendDiscoveryScreen(context),
                            );
                          }
                          final sectionIndex = index - 1;
                          final section = visibleSections[sectionIndex];
                          return _HomeSectionBlock(
                            section: section,
                            showDivider: sectionIndex > 0,
                            onMore: section.cateId != null
                                ? () => _openSectionMore(section)
                                : null,
                          );
                        },
                      ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _HomeDiscoveryEntryCard extends StatelessWidget {
  final VoidCallback onTap;

  const _HomeDiscoveryEntryCard({required this.onTap});

  String _subtitleText() {
    if (!labTagRecommendController.isEnabled) {
      return '按偏好标签发现相似作品，本地计算，按需开启';
    }
    final snapshot = labTagRecommendController.snapshot;
    final tags = <String>[];
    final profile = snapshot.ranking?.profile;
    if (profile != null) {
      for (final entry in profile.topPositiveTags(limit: 3)) {
        final label = entry.displayTag.trim().isNotEmpty
            ? entry.displayTag.trim()
            : entry.canonicalTag.trim();
        if (label.isNotEmpty && !tags.contains(label)) {
          tags.add(label);
        }
      }
    }
    if (tags.isEmpty) {
      for (final raw in snapshot.stored.importedTags.orderedTags) {
        final trimmed = raw.trim();
        if (trimmed.isNotEmpty && !tags.contains(trimmed)) {
          tags.add(trimmed);
          if (tags.length >= 3) {
            break;
          }
        }
      }
    }
    if (tags.isNotEmpty) {
      return '当前偏好：${tags.join(' · ')}';
    }
    return '根据本地阅读偏好发现更多作品';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final enabled = labTagRecommendController.isEnabled;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
      child: Material(
        key: homeDiscoveryEntryCardKey,
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(simpleModeEnabled ? 8 : 12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: colors.primaryContainer.withValues(alpha: 0.7),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  alignment: Alignment.center,
                  child: Icon(
                    Icons.explore_outlined,
                    size: 18,
                    color: colors.onPrimaryContainer,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Wrap(
                        spacing: 6,
                        runSpacing: 2,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            '个性发现',
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: enabled
                                  ? colors.primary.withValues(alpha: 0.12)
                                  : colors.onSurface.withValues(alpha: 0.08),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              enabled ? '已开启偏好' : '按需开启',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: enabled
                                    ? colors.primary
                                    : colors.onSurfaceVariant,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        _subtitleText(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                Icon(
                  Icons.chevron_right,
                  size: 18,
                  color: colors.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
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
