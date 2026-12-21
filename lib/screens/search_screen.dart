import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_search_bar/flutter_search_bar.dart' as sb;
import 'package:wnacg/backend/jm_bridge.dart' as jm;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/numeric_search_source.dart' as numeric_source;
import 'package:wnacg/lab/discover/creator_watch.dart';

import 'package:wnacg/basic/entities.dart';
import 'components/comic_pager.dart';
import 'components/jm_bridge_dialog.dart';

const Key searchJmBridgeActionKey = Key('SEARCH_JM_BRIDGE_ACTION');
const Key searchJmHintBannerKey = Key('SEARCH_JM_HINT_BANNER');
const Key searchJmHintButtonKey = Key('SEARCH_JM_HINT_BUTTON');
const Key searchJmLookupErrorKey = Key('SEARCH_JM_LOOKUP_ERROR');
const Key searchJmLookupRetryKey = Key('SEARCH_JM_LOOKUP_RETRY');
const Key searchJmResolvedBannerKey = Key('SEARCH_JM_RESOLVED_BANNER');

const List<({String value, String label})> searchSortOptions = [
  (value: site.searchSortCreateTimeDesc, label: '最新'),
  (value: site.searchSortHeatDayDesc, label: '今日热度'),
  (value: site.searchSortHeatWeekDesc, label: '本周热度'),
  (value: site.searchSortHeatMonthDesc, label: '本月热度'),
  (value: site.searchSortHeatYearDesc, label: '今年热度'),
];

class SearchScreen extends StatefulWidget {
  final String keyword;
  final String initialSort;
  final JmMetadataFetcher? jmMetadataFetcher;

  const SearchScreen({
    required this.keyword,
    this.initialSort = site.searchSortCreateTimeDesc,
    this.jmMetadataFetcher,
    super.key,
  });

  @override
  State<StatefulWidget> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  late String _sort = site.supportedSearchSorts.contains(widget.initialSort)
      ? widget.initialSort
      : site.searchSortCreateTimeDesc;
  late String _host;
  late numeric_source.NumericSearchSource _numericSearchSource;
  int _requestGeneration = 0;
  bool _firstPageEmpty = false;
  jm.JmAlbumMetadata? _resolvedJmMetadata;
  String? _jmLookupError;
  Future<void>? _jmResolveFuture;
  final Map<int, String> _pageCursors = <int, String>{};

  @override
  void initState() {
    super.initState();
    _host = _readCurrentHost();
    _numericSearchSource = numeric_source.numericSearchSource;
    host_config.hostEvent.subscribe(_onHostChanged);
    numeric_source.numericSearchSourceEvent.subscribe(
      _onNumericSearchSourceChanged,
    );
  }

  @override
  void didUpdateWidget(covariant SearchScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.keyword != widget.keyword ||
        oldWidget.jmMetadataFetcher != widget.jmMetadataFetcher) {
      _resetScope();
      _textEditController.text = widget.keyword;
    }
  }

  void _resetScope() {
    _requestGeneration++;
    _firstPageEmpty = false;
    _resolvedJmMetadata = null;
    _jmLookupError = null;
    _jmResolveFuture = null;
    _pageCursors.clear();
  }

  String _readCurrentHost() {
    try {
      return host_config.host;
    } catch (_) {
      return host_config.defaultSiteHost;
    }
  }

  void _onHostChanged(Object? _) {
    final nextHost = _readCurrentHost();
    if (nextHost == _host) {
      return;
    }
    _resetScope();
    if (!mounted) {
      _host = nextHost;
      return;
    }
    setState(() {
      _host = nextHost;
    });
  }

  void _onNumericSearchSourceChanged(Object? _) {
    final nextSource = numeric_source.numericSearchSource;
    if (nextSource == _numericSearchSource) {
      return;
    }
    _resetScope();
    if (!mounted) {
      _numericSearchSource = nextSource;
      return;
    }
    setState(() {
      _numericSearchSource = nextSource;
    });
  }

  late final TextEditingController _textEditController =
      TextEditingController(text: widget.keyword);
  late final sb.SearchBar _searchBar = sb.SearchBar(
    hintText: '搜索',
    controller: _textEditController,
    inBar: false,
    setState: setState,
    onSubmitted: (value) {
      if (value.isNotEmpty) {
        Navigator.pushReplacement(
          context,
          MaterialPageRoute(
            builder: (context) => SearchScreen(
              keyword: value,
              initialSort: _sort,
              jmMetadataFetcher: widget.jmMetadataFetcher,
            ),
          ),
        );
      }
    },
    buildDefaultAppBar: (BuildContext context) {
      final sortLabel = _currentSortLabel();
      return AppBar(
        title: Text(
          _sort == site.searchSortCreateTimeDesc
              ? widget.keyword
              : '${widget.keyword} · $sortLabel',
        ),
        actions: [
          _searchBar.getSearchAction(context),
          IconButton(
            key: searchJmBridgeActionKey,
            tooltip: '禁漫号查找',
            icon: const Icon(Icons.tag_rounded),
            onPressed: () => unawaited(
              _openJmBridge(
                initialId: jm.parseJmId(widget.keyword) ?? '',
              ),
            ),
          ),
          _buildSortMenu(),
        ],
      );
    },
  );

  String _currentSortLabel() {
    for (final option in searchSortOptions) {
      if (option.value == _sort) {
        return option.label;
      }
    }
    return '最新';
  }

  Widget _buildSortMenu() {
    return PopupMenuButton<String>(
      key: const Key('SEARCH_SORT_BUTTON'),
      tooltip: '排序',
      icon: const Icon(Icons.sort),
      initialValue: _sort,
      onSelected: (value) {
        if (value == _sort) {
          return;
        }
        setState(() {
          _sort = value;
          _resetScope();
        });
      },
      itemBuilder: (context) {
        return searchSortOptions
            .map(
              (option) => CheckedPopupMenuItem<String>(
                value: option.value,
                checked: option.value == _sort,
                child: Text(option.label),
              ),
            )
            .toList();
      },
    );
  }

  @override
  void dispose() {
    _requestGeneration++;
    host_config.hostEvent.unsubscribe(_onHostChanged);
    numeric_source.numericSearchSourceEvent.unsubscribe(
      _onNumericSearchSourceChanged,
    );
    _textEditController.dispose();
    super.dispose();
  }

  Future<void> _openJmBridge({String initialId = ''}) async {
    final parsedTitle = await showJmBridgeDialog(
      context: context,
      initialId: initialId,
      fetchMetadata: widget.jmMetadataFetcher,
    );
    if (!mounted || parsedTitle == null || parsedTitle.trim().isEmpty) {
      return;
    }
    Navigator.pushReplacement(
      context,
      MaterialPageRoute(
        builder: (context) => SearchScreen(
          keyword: parsedTitle.trim(),
          initialSort: _sort,
          jmMetadataFetcher: widget.jmMetadataFetcher,
        ),
      ),
    );
  }

  Widget _buildJmHintBanner(
    BuildContext context,
    String jmId, {
    required bool isExplicit,
  }) {
    final theme = Theme.of(context);
    final hintText = isExplicit
        ? 'WNACG 暂无结果；检测到禁漫号 JM $jmId（与 WNACG 漫画 ID 无关）'
        : 'WNACG 暂无 $jmId 的结果；若这是禁漫号，可解析标题后重试';
    final buttonLabel = isExplicit ? '解析标题并搜索' : '解析标题并重试';
    return Material(
      key: searchJmHintBannerKey,
      color: theme.colorScheme.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 4,
          children: [
            Text(
              hintText,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSecondaryContainer,
              ),
            ),
            TextButton(
              key: searchJmHintButtonKey,
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                minimumSize: const Size(0, 32),
              ),
              onPressed: () => unawaited(_openJmBridge(initialId: jmId)),
              child: Text(buttonLabel),
            ),
          ],
        ),
      ),
    );
  }

  void _ensureJmOnlyResolved(
    String jmId, {
    required int generation,
    required String sort,
    required String activeHost,
  }) {
    if (_jmResolveFuture != null ||
        _resolvedJmMetadata != null ||
        _jmLookupError != null) {
      return;
    }
    _jmResolveFuture = _resolveJmOnly(
      jmId,
      generation: generation,
      sort: sort,
      activeHost: activeHost,
    );
  }

  Future<void> _resolveJmOnly(
    String jmId, {
    required int generation,
    required String sort,
    required String activeHost,
  }) async {
    final fetcher = widget.jmMetadataFetcher ?? jm.fetchJmAlbumMetadata;
    bool isStale() =>
        !mounted ||
        generation != _requestGeneration ||
        sort != _sort ||
        activeHost != _host ||
        activeHost != _readCurrentHost() ||
        _numericSearchSource != numeric_source.NumericSearchSource.jmOnly;
    try {
      final metadata = await fetcher(jmId);
      if (isStale()) return;
      final title = metadata.title.trim();
      if (title.isEmpty) {
        setState(() {
          _jmResolveFuture = null;
          _jmLookupError = '禁漫号 JM $jmId 返回的标题为空，无法搜索 WNACG。';
        });
        return;
      }
      setState(() {
        _jmResolveFuture = null;
        _resolvedJmMetadata = jm.JmAlbumMetadata(
          jmId: metadata.jmId,
          title: title,
          author: metadata.author,
          sourceUri: metadata.sourceUri,
        );
        _jmLookupError = null;
      });
    } on jm.JmBridgeChallengeException {
      if (isStale()) return;
      setState(() {
        _jmResolveFuture = null;
        _jmLookupError = 'JM 页面返回了人机验证，已停止请求。请稍后再试或直接使用漫画标题搜索。';
      });
    } on jm.JmBridgeException catch (error) {
      if (isStale()) return;
      setState(() {
        _jmResolveFuture = null;
        _jmLookupError = '禁漫号 JM $jmId 解析失败：${error.message}';
      });
    } catch (_) {
      if (isStale()) return;
      setState(() {
        _jmResolveFuture = null;
        _jmLookupError = '禁漫号 JM $jmId 解析失败，请检查网络或直接使用漫画标题搜索。';
      });
    }
  }

  Widget _buildJmResolvedBanner(
    BuildContext context,
    jm.JmAlbumMetadata metadata,
  ) {
    final theme = Theme.of(context);
    return Material(
      key: searchJmResolvedBannerKey,
      color: theme.colorScheme.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Row(
          children: [
            Expanded(
              child: Text(
                '已按禁漫号 JM ${metadata.jmId} 解析标题「${metadata.title}」并搜索 WNACG',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSecondaryContainer,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildJmOnlyBody(
    BuildContext context, {
    required String jmId,
    required int generation,
    required String sort,
    required String activeHost,
  }) {
    final error = _jmLookupError;
    if (error != null) {
      final theme = Theme.of(context);
      return Center(
        key: searchJmLookupErrorKey,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.error_outline,
                size: 48,
                color: theme.colorScheme.error,
              ),
              const SizedBox(height: 12),
              Text(
                error,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium,
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  FilledButton(
                    key: searchJmLookupRetryKey,
                    onPressed: () {
                      setState(() {
                        _jmLookupError = null;
                        _jmResolveFuture = null;
                      });
                    },
                    child: const Text('重试解析 JM'),
                  ),
                  OutlinedButton(
                    onPressed: () => unawaited(_openJmBridge(initialId: jmId)),
                    child: const Text('手动查找'),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    final resolved = _resolvedJmMetadata;
    if (resolved == null) {
      _ensureJmOnlyResolved(
        jmId,
        generation: generation,
        sort: sort,
        activeHost: activeHost,
      );
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(),
            const SizedBox(height: 12),
            Text('正在解析禁漫号 JM $jmId 标题…'),
          ],
        ),
      );
    }

    return Column(
      children: [
        _buildJmResolvedBanner(context, resolved),
        Expanded(
          child: ComicPager(
            key: ValueKey<String>(
              'search:jm:${resolved.jmId}:${resolved.title}:$sort:$activeHost:$generation',
            ),
            onPage: (page) => _fetch(
              page,
              query: resolved.title,
              generation: generation,
              sort: sort,
              activeHost: activeHost,
              trackEmptyForJmHint: false,
            ),
            showViewedMark: true,
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final generation = _requestGeneration;
    final sort = _sort;
    final activeHost = _host;
    final explicitJmId = jm.parseExplicitJmQuery(widget.keyword);
    final bareNumericJmId =
        explicitJmId == null ? jm.parseJmId(widget.keyword) : null;
    final isBareNumericJmOnly =
        bareNumericJmId != null &&
        _numericSearchSource == numeric_source.NumericSearchSource.jmOnly;
    final showFallbackHint =
        _firstPageEmpty &&
        (explicitJmId != null ||
            (bareNumericJmId != null &&
                _numericSearchSource ==
                    numeric_source.NumericSearchSource.both));
    final fallbackJmId = explicitJmId ?? bareNumericJmId;
    final trackEmptyForJmHint =
        explicitJmId != null ||
        (bareNumericJmId != null &&
            _numericSearchSource == numeric_source.NumericSearchSource.both);

    return Scaffold(
      appBar: _searchBar.build(context),
      body: isBareNumericJmOnly
          ? _buildJmOnlyBody(
              context,
              jmId: bareNumericJmId,
              generation: generation,
              sort: sort,
              activeHost: activeHost,
            )
          : Column(
              children: [
                if (showFallbackHint && fallbackJmId != null)
                  _buildJmHintBanner(
                    context,
                    fallbackJmId,
                    isExplicit: explicitJmId != null,
                  ),
                Expanded(
                  child: ComicPager(
                    key: ValueKey<String>(
                      'search:${widget.keyword}:$sort:$activeHost:$_numericSearchSource:$generation',
                    ),
                    onPage: (page) => _fetch(
                      page,
                      query: widget.keyword,
                      generation: generation,
                      sort: sort,
                      activeHost: activeHost,
                      trackEmptyForJmHint: trackEmptyForJmHint,
                    ),
                    showViewedMark: true,
                  ),
                ),
              ],
            ),
    );
  }

  Future<FetchComicResult> _fetch(
    int page, {
    required String query,
    required int generation,
    required String sort,
    required String activeHost,
    required bool trackEmptyForJmHint,
  }) async {
    if (!mounted ||
        generation != _requestGeneration ||
        sort != _sort ||
        activeHost != _host ||
        activeHost != _readCurrentHost()) {
      throw const site.SiteException('Search scope changed.');
    }
    final cursor = page > 1 ? _pageCursors[page] : null;
    final result = await methods.searchComicPage(
      query,
      page,
      sort: sort,
      cursor: cursor,
    );
    if (!mounted ||
        generation != _requestGeneration ||
        sort != _sort ||
        activeHost != _host ||
        activeHost != _readCurrentHost()) {
      throw const site.SiteException('Search scope changed.');
    }
    if (result.pageCursors.isNotEmpty) {
      _pageCursors.addAll(result.pageCursors);
    }
    if (page == 1) {
      final isEmpty = trackEmptyForJmHint && result.page.comics.isEmpty;
      if (isEmpty != _firstPageEmpty) {
        setState(() {
          _firstPageEmpty = isEmpty;
        });
      }
    }
    unawaited(observeLoadedCreatorPage(result.page.comics).catchError((Object _) {}));
    return result.page;
  }
}
