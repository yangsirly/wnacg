import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/home.dart' as home_backend;
import 'package:wnacg/basic/cates.dart';
import 'package:wnacg/basic/commons.dart' show defaultToast;
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/configs/login_state.dart' as login_state;
import 'package:wnacg/configs/themes.dart' show simpleModeEnabled;
import 'package:wnacg/screens/browser_screen.dart';
import 'package:wnacg/screens/comic_info_screen.dart';
import 'package:wnacg/screens/search_screen.dart';
import 'package:wnacg/screens/site_challenge_screen.dart';
import 'package:wnacg/screens/site_login_screen.dart';

import 'components/content_error.dart';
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
    hostEvent.subscribe(_onHostChanged);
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
    hostEvent.unsubscribe(_onHostChanged);
    super.dispose();
  }

  void _onHostChanged(_) {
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
      if (!mounted || seq != _loadSeq) {
        return;
      }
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
        onSearch: _openSearch,
      ),
      body: _buildBody(context),
    );
  }

  Widget _buildBody(BuildContext context) {
    final result = _result;
    if (result == null) {
      if (_loading) {
        return const Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(),
              SizedBox(height: 10),
              Text('加载中'),
            ],
          ),
        );
      }
      return _buildErrorView(context);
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

  Future<void> _handleVerifyChallenge(BuildContext context) async {
    final handler = widget.onVerifyChallengeForTest;
    final bool? verified;
    if (handler != null) {
      verified = await handler(context);
    } else {
      verified = await Navigator.of(context).push<bool>(
        MaterialPageRoute<bool>(builder: (_) => const SiteChallengeScreen()),
      );
    }
    if (verified != true || !mounted) {
      return;
    }
    await _loadHome();
  }

  Future<void> _handleRelogin(BuildContext context) async {
    final handler = widget.onReloginForTest;
    final bool? loggedIn;
    if (handler != null) {
      loggedIn = await handler(context);
    } else {
      loggedIn = await Navigator.of(context).push<bool>(
        MaterialPageRoute<bool>(
          builder: (_) =>
              const SiteLoginScreen(path: account.verifiedLoginPath),
        ),
      );
      if (loggedIn == true) {
        unawaited(login_state.reloadLogin());
      }
    }
    if (loggedIn != true || !mounted) {
      return;
    }
    await _loadHome();
  }

  Widget _buildErrorView(BuildContext context) {
    final failure = firstLoadFailureCopy(_error);
    final isNetworkError =
        failure?.isNetwork ??
        (errorType('${_error ?? ''}') == ERROR_TYPE_NETWORK);
    final isChallenge = isChallengeOrBlockError(_error);
    final message =
        failure?.message ?? (isNetworkError ? '连接不上啦, 请检查网络' : '首页加载失败');
    final os = widget.operatingSystemOverride ?? Platform.operatingSystem;
    final showVerifyWebView =
        isChallenge && LoginWebViewPolicy.isSupportedOperatingSystem(os);
    final showRelogin = isReloginRecoverableError(_error);
    final showSwitchMirror = isMirrorSwitchableError(_error);
    final actionButtons = <Widget>[
      if (showVerifyWebView)
        FilledButton.icon(
          key: homeVerifyWebViewButtonKey,
          onPressed: () => unawaited(_handleVerifyChallenge(context)),
          style: FilledButton.styleFrom(minimumSize: const Size(48, 44)),
          icon: const Icon(Icons.verified_user_outlined, size: 18),
          label: const Text('前往验证'),
        ),
      if (showRelogin)
        FilledButton.icon(
          key: homeReloginButtonKey,
          onPressed: () => unawaited(_handleRelogin(context)),
          style: FilledButton.styleFrom(minimumSize: const Size(48, 44)),
          icon: const Icon(Icons.login_rounded, size: 18),
          label: const Text('重新登录'),
        ),
      if (showSwitchMirror)
        OutlinedButton.icon(
          key: homeSwitchMirrorButtonKey,
          onPressed: () {
            unawaited(chooseHost(context));
          },
          style: OutlinedButton.styleFrom(minimumSize: const Size(48, 44)),
          icon: const Icon(Icons.swap_horiz_rounded, size: 18),
          label: const Text('切换分流'),
        ),
    ];
    final iconColor = Theme.of(
      context,
    ).colorScheme.onSurface.withValues(alpha: 0.55);
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        return SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: constraints.maxHeight),
            child: Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 24,
                  vertical: 20,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    InkWell(
                      key: homeRetryAreaKey,
                      borderRadius: BorderRadius.circular(12),
                      onTap: () {
                        unawaited(_loadHome());
                      },
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 16,
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              isNetworkError
                                  ? Icons.wifi_off_rounded
                                  : (isChallenge
                                        ? Icons.verified_user_outlined
                                        : Icons.sync_problem_rounded),
                              size: 56,
                              color: iconColor,
                            ),
                            const SizedBox(height: 12),
                            Text(
                              message,
                              textAlign: TextAlign.center,
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                            const SizedBox(height: 6),
                            Text(
                              '(点击重试)',
                              textAlign: TextAlign.center,
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (actionButtons.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 10,
                        runSpacing: 10,
                        alignment: WrapAlignment.center,
                        children: actionButtons,
                      ),
                    ],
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
