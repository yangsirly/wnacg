import 'dart:async';

import 'package:flutter/material.dart';
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/discover/discover_access.dart';
import 'package:wnacg/lab/discover/discover_filter.dart';
import 'package:wnacg/lab/discover/discover_models.dart';
import 'package:wnacg/lab/discover/discover_matcher.dart';
import 'package:wnacg/lab/discover/discover_store.dart';
import 'package:wnacg/lab/discover/feed_exclusions.dart';
import 'package:wnacg/lab/discover/recommend_preference_bridge.dart';
import 'package:wnacg/lab/discover/creator_watch.dart';
import 'package:wnacg/screens/search_screen.dart';

import '../basic/cates.dart';
import '../configs/content_convert.dart';
import 'components/comic_pager.dart';
import 'components/feed_prefetch_controller.dart';
import 'components/main_tab_header.dart';

const Key browserCategoryActionKey = Key('BROWSER_CATEGORY_ACTION');

class BrowserScreen extends StatefulWidget {
  final String tag;
  final String cate;
  final Uploader? uploader;
  final String? uploaderOrigin;
  final bool inMainTab;
  final VoidCallback? onOpenUpdates;

  const BrowserScreen({
    this.tag = "",
    this.cate = "",
    this.uploader,
    this.uploaderOrigin,
    this.inMainTab = false,
    this.onOpenUpdates,
    super.key,
  });

  @override
  State<StatefulWidget> createState() => _BrowserScreenState();
}

class _BrowserScreenState extends State<BrowserScreen>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  late String _uploaderOrigin;
  int _feedGeneration = 0;
  int _uploaderGeneration = 0;
  int _loadedUploaderPage = 0;
  final _uploaderPagePaths = <int, String>{};

  bool get _hasUploader => widget.uploader != null;

  @override
  void initState() {
    _uploaderOrigin = widget.uploaderOrigin ?? host;
    hostEvent.subscribe(_onHostChanged);
    super.initState();
  }

  @override
  void didUpdateWidget(covariant BrowserScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    final uploaderChanged =
        oldWidget.uploader != widget.uploader ||
        oldWidget.uploaderOrigin != widget.uploaderOrigin;
    if (oldWidget.tag != widget.tag || uploaderChanged) {
      _feedGeneration++;
    }
    if (uploaderChanged) {
      _uploaderOrigin = widget.uploaderOrigin ?? host;
      _resetUploaderPagination();
    }
  }

  @override
  void dispose() {
    hostEvent.unsubscribe(_onHostChanged);
    super.dispose();
  }

  void _resetUploaderPagination() {
    _uploaderGeneration++;
    _loadedUploaderPage = 0;
    _uploaderPagePaths.clear();
  }

  void _onHostChanged(_) {
    _feedGeneration++;
    _resetUploaderPagination();
    if (!mounted) {
      return;
    }
    setState(() {});
  }

  void _openSearch() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) => const SearchScreen(keyword: ''),
      ),
    );
  }

  String get _tag => widget.tag;
  late var _cate = sanitizeCateValue(widget.cate);

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final reqHost = host;
    final reqTag = _tag;
    final reqCate = _cate;
    final reqGeneration = _feedGeneration;
    final uploader = widget.uploader;
    final updatesScope =
        uploader == null &&
            widget.inMainTab &&
            reqTag.isEmpty &&
            reqCate.isEmpty
        ? '$reqHost:updates:$reqTag:$reqCate'
        : null;
    final applyFeedExclusions =
        uploader == null && widget.inMainTab && reqTag.isEmpty;
    return Scaffold(
      appBar: buildMainTabAppBar(
        context: context,
        automaticallyImplyLeading: !widget.inMainTab,
        title: CcText(_title(), maxLines: 1, overflow: TextOverflow.ellipsis),
        extraPrimaryActions: [
          if (_tag.isEmpty && !_hasUploader) chooseCateAction(context),
        ],
        onDiscovery: widget.inMainTab && _tag.isEmpty && !_hasUploader
            ? () => openRecommendDiscoveryScreen(context)
            : null,
        onSearch: _openSearch,
      ),
      body: uploader != null && reqHost != _uploaderOrigin
          ? const Center(child: Text('作品列表属于原分流，请返回详情或切回原分流。'))
          : ComicPager(
              key: Key(
                updatesScope ??
                    (uploader == null
                        ? '$reqHost:$reqTag:$reqCate'
                        : '$reqHost:uploader:${uploader.listPath}'),
              ),
              updatePositionScope: updatesScope,
              onPage: uploader == null
                  ? (page) => _fetchFor(
                      tag: reqTag,
                      cate: reqCate,
                      requestOrigin: reqHost,
                      generation: reqGeneration,
                      page: page,
                      updatesFeed: applyFeedExclusions,
                    )
                  : (page) => _fetchUploaderPage(uploader, page),
              showViewedMark: true,
              emptyTitle: uploader != null
                  ? '该上传者暂无漫画'
                  : (reqTag.isNotEmpty ? '该标签暂无漫画' : '暂无漫画'),
              sequentialOnly: uploader != null,
              prefetchConfig: FeedPrefetchConfig(enabled: uploader == null),
              refreshOnHostChange: false,
            ),
    );
  }

  String _title() {
    final uploader = widget.uploader;
    if (uploader != null) {
      final name = uploader.name.trim();
      return name.isEmpty ? '上传者作品' : '上传者：$name';
    }
    if (_tag != "") {
      return _tag;
    }
    if (_cate != "") {
      return catesVnMap[_cate] ?? "";
    }
    return widget.inMainTab ? "更新" : "全部漫画";
  }

  Future<FetchComicResult> _fetchFor({
    required String tag,
    required String cate,
    required String requestOrigin,
    required int generation,
    required int page,
    required bool updatesFeed,
  }) async {
    final shouldCapture = discoverEnabled.value;
    final captureEpoch = shouldCapture ? discoverCaptureEpoch : -1;
    final activeOrigin = shouldCapture ? currentDiscoverOrigin() : '';
    final FetchComicResult result;
    if (tag != "") {
      result = await methods.fetchComic("tag", tag, page);
    } else if (cate != "") {
      result = await methods.fetchComic("cate", cate, page);
    } else {
      result = await methods.fetchComic("", "", page);
    }
    final fresh =
        mounted &&
        generation == _feedGeneration &&
        tag == _tag &&
        cate == _cate &&
        normalizeDiscoverOrigin(requestOrigin) == normalizeDiscoverOrigin(host);
    if (shouldCapture &&
        discoverEnabled.value &&
        discoverCaptureEpoch == captureEpoch &&
        fresh &&
        activeOrigin == normalizeDiscoverOrigin(requestOrigin) &&
        activeOrigin == currentDiscoverOrigin()) {
      discoverStore.recordLoadedPage(
        origin: activeOrigin,
        source: DiscoverSource.updates,
        channelKey: tag.isNotEmpty
            ? 'tag:$tag'
            : (cate.isNotEmpty ? 'cate:$cate' : 'all'),
        channelLabel: tag.isNotEmpty
            ? '标签:$tag'
            : (cate.isNotEmpty ? (catesVnMap[cate] ?? '分类:$cate') : '全部更新'),
        page: page,
        result: result,
      );
    }
    if (fresh) {
      unawaited(
        observeLoadedCreatorPage(result.comics).catchError((Object _) {}),
      );
    }
    if (!updatesFeed) return result;
    final rules = discoverFeedExclusionsEnabled
        ? await discoverFeedRuleCache.load(
            DiscoverSource.updates,
            () => discoverRuleRepository.load(DiscoverSource.updates),
          )
        : DiscoverRuleSet.empty;
    if (!mounted ||
        generation != _feedGeneration ||
        tag != _tag ||
        cate != _cate) {
      return result;
    }
    final bridged = await recommendPreferenceBridge.loadForFiltering();
    if (!mounted ||
        generation != _feedGeneration ||
        tag != _tag ||
        cate != _cate ||
        normalizeDiscoverOrigin(requestOrigin) !=
            normalizeDiscoverOrigin(host)) {
      return result;
    }
    final effectiveRules = discoverFeedExclusionsEnabled
        ? rules
        : DiscoverRuleSet.empty;
    discoverFilterMetadata.setRules(DiscoverSource.updates, effectiveRules);
    discoverFilterMetadata.setBridgedNeedsMetadata(bridged.needsTagMetadata);
    if (!feedExclusionsActiveFor(
      discoverRules: effectiveRules,
      bridgedPreferences: bridged,
    )) {
      return result;
    }
    final matcher = await discoverMatcherProvider.ensureLoaded();
    if (!mounted ||
        generation != _feedGeneration ||
        tag != _tag ||
        cate != _cate ||
        normalizeDiscoverOrigin(requestOrigin) !=
            normalizeDiscoverOrigin(host)) {
      return result;
    }
    final visible = await filterLoadedFeed(
      enabled: true,
      origin: requestOrigin,
      source: DiscoverSource.updates,
      comics: result.comics,
      rules: effectiveRules,
      matcher: matcher,
      bridgedPreferences: bridged,
      channelKey: tag.isNotEmpty
          ? 'tag:$tag'
          : (cate.isNotEmpty ? 'cate:$cate' : 'all'),
      channelLabel: tag.isNotEmpty
          ? '标签:$tag'
          : (cate.isNotEmpty ? (catesVnMap[cate] ?? '分类:$cate') : '全部更新'),
      page: page,
    );
    return FetchComicResult(
      comics: visible,
      currentPage: result.currentPage,
      maxPage: result.maxPage,
    );
  }

  Future<FetchComicResult> _fetchUploaderPage(
    Uploader uploader,
    int page,
  ) async {
    final origin = _uploaderOrigin;
    if (uploader != widget.uploader ||
        host != origin ||
        !uploader.hasValidListRoute) {
      throw const site.SiteParseException('无效或已失效的上传者作品列表链接。');
    }
    final initial = uploader.listPath!.trim();
    final path = switch (page) {
      1 => initial,
      _
          when page > 1 &&
              (page == _loadedUploaderPage ||
                  page == _loadedUploaderPage + 1 ||
                  page == _loadedUploaderPage - 1) =>
        _uploaderPagePaths[page],
      _ => null,
    };
    if (path == null) {
      throw site.SiteParseException(
        page < _loadedUploaderPage ? '没有已验证的上一页链接。' : '没有已验证的下一页链接。',
      );
    }
    final request = ++_uploaderGeneration;
    final result = await site.fetchUploaderComicPage(
      host: origin,
      initialListPath: initial,
      pageNumber: page,
      pagePath: page == 1 ? null : path,
    );
    if (!mounted ||
        request != _uploaderGeneration ||
        host != origin ||
        uploader != widget.uploader) {
      throw const site.SiteParseException('上传者作品列表已切换。');
    }
    if (page == 1) {
      _uploaderPagePaths.clear();
    } else {
      _uploaderPagePaths.removeWhere((p, _) => p > page);
    }
    _uploaderPagePaths[1] = initial;
    _uploaderPagePaths[page] = path;
    final prev = result.prevPagePath;
    if (page > 2 &&
        !_uploaderPagePaths.containsKey(page - 1) &&
        prev != null &&
        prev != initial &&
        prev != path &&
        !_uploaderPagePaths.values.contains(prev)) {
      _uploaderPagePaths[page - 1] = prev;
    }
    while (_uploaderPagePaths.length > 128) {
      int? oldest;
      for (final p in _uploaderPagePaths.keys) {
        if (p > 1 && p < page - 1 && (oldest == null || p < oldest)) {
          oldest = p;
        }
      }
      if (oldest == null) break;
      _uploaderPagePaths.remove(oldest);
    }
    final next = result.nextPagePath;
    final canAdvance =
        result.page.comics.isNotEmpty &&
        next != null &&
        next != initial &&
        !_uploaderPagePaths.values.contains(next);
    _loadedUploaderPage = page;
    if (canAdvance) {
      _uploaderPagePaths[page + 1] = next;
    }
    return FetchComicResult(
      comics: result.page.comics,
      currentPage: page,
      maxPage: canAdvance ? page + 1 : page,
    );
  }

  Future<void> _chooseCategory() async {
    final c = await chooseCate(context, currentCate: _cate);
    if (!mounted || c == null) {
      return;
    }
    final nextCate = sanitizeCateValue(c);
    if (widget.inMainTab) {
      if (nextCate.isEmpty) {
        return;
      }
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (BuildContext context) => BrowserScreen(
            cate: nextCate,
            onOpenUpdates: widget.onOpenUpdates,
          ),
        ),
      );
      return;
    }
    if (nextCate.isEmpty) {
      if (widget.onOpenUpdates != null) {
        widget.onOpenUpdates!.call();
        if (Navigator.of(context).canPop()) {
          Navigator.of(context).pop();
        }
        return;
      }
      if (Navigator.of(context).canPop()) {
        Navigator.of(context).pop();
        return;
      }
      Navigator.of(context).pushReplacement(
        MaterialPageRoute<void>(
          builder: (BuildContext context) =>
              const BrowserScreen(inMainTab: true),
        ),
      );
      return;
    }
    if (nextCate == _cate) {
      return;
    }
    _feedGeneration++;
    setState(() {
      _cate = nextCate;
    });
  }

  Widget chooseCateAction(BuildContext context) {
    return IconButton(
      key: browserCategoryActionKey,
      tooltip: '分类浏览',
      onPressed: _chooseCategory,
      icon: const Icon(Icons.category_outlined),
    );
  }
}
