import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_search_bar/flutter_search_bar.dart' as sb;
import 'package:wnacg/backend/jm_bridge.dart' as jm;
import 'package:wnacg/backend/jm_title_query.dart' as jm_query;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/numeric_search_source.dart' as numeric_source;
import 'package:wnacg/configs/search_history.dart' as search_history;
import 'package:wnacg/lab/discover/creator_watch.dart';

import 'package:wnacg/basic/entities.dart';
import 'components/comic_pager.dart';
import 'components/jm_bridge_dialog.dart';
import 'components/jm_search_metadata.dart';

const Key searchJmBridgeActionKey = Key('SEARCH_JM_BRIDGE_ACTION');
const Key searchJmHintBannerKey = Key('SEARCH_JM_HINT_BANNER');
const Key searchJmLookupErrorKey = Key('SEARCH_JM_LOOKUP_ERROR');
const Key searchJmLookupRetryKey = Key('SEARCH_JM_LOOKUP_RETRY');
const Key searchJmResolvedBannerKey = Key('SEARCH_JM_RESOLVED_BANNER');
const Key searchJmEmptyWnacgKey = Key('SEARCH_JM_EMPTY_WNACG');
const Key searchJmTitleInputKey = Key('SEARCH_JM_TITLE_INPUT');
const Key searchJmTitleSubmitKey = Key('SEARCH_JM_TITLE_SUBMIT');
const Key searchJmAuthorSubmitKey = Key('SEARCH_JM_AUTHOR_SUBMIT');
const Key searchDigitSourceKey = Key('SEARCH_DIGIT_SOURCE');
const Key searchTitleSourceKey = Key('SEARCH_TITLE_SOURCE');
const Key searchJmRelatedKey = Key('SEARCH_JM_RELATED');
const Key searchLandingInputKey = Key('SEARCH_LANDING_INPUT');
const Key searchLandingJmActionKey = Key('SEARCH_LANDING_JM_ACTION');
const Key searchLandingNumericSourceKey = Key('SEARCH_LANDING_NUMERIC_SOURCE');
const Key searchHistoryClearAllKey = Key('SEARCH_HISTORY_CLEAR_ALL');
const Key searchJmBannerToggleKey = Key('SEARCH_JM_BANNER_TOGGLE');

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
    this.keyword = '',
    this.initialSort = site.searchSortCreateTimeDesc,
    this.jmMetadataFetcher,
    super.key,
  });

  @override
  State<StatefulWidget> createState() => _SearchScreenState();
}

enum _JmQueryMode { title, author, related }

class _SearchScreenState extends State<SearchScreen> {
  late String _sort = site.supportedSearchSorts.contains(widget.initialSort)
      ? widget.initialSort
      : site.searchSortCreateTimeDesc;
  late String _host;
  late numeric_source.NumericSearchSource _numericSearchSource;
  int _requestGeneration = 0;
  int _titleRevision = 0;
  bool _showTitle = false;
  bool _sourceChosen = false;
  bool _manualBridge = false;
  bool _jmResolving = false;
  bool _jmBannerExpanded = false;
  bool _jmBannerUserToggled = false;
  bool _leaving = false;
  List<String> _searchHistory = const <String>[];
  final FocusNode _landingFocusNode = FocusNode();
  _JmQueryMode _jmQueryMode = _JmQueryMode.title;
  bool _titlePageLoading = false;
  int _lookupGeneration = 0;
  int? _digitResultCount;
  int? _titleResultCount;
  String? _titleQuery;
  String? _prefilledRawTitle;
  String? _prefilledCleanTitle;
  jm.JmAlbumMetadata? _resolvedJmMetadata;
  String? _jmLookupError;
  bool _jmLookupRetryable = true;
  final _titleController = TextEditingController();
  final Map<String, Map<int, String>> _pageCursors = {};
  final Map<String, Future<FetchComicResult>> _pageFlights = {};

  bool get _isLanding => widget.keyword.trim().isEmpty && !_manualBridge;

  String? get _jmId {
    if (_manualBridge) return null;
    final explicit = jm.parseExplicitJmQuery(widget.keyword);
    if (explicit != null) return explicit;
    if (_numericSearchSource == numeric_source.NumericSearchSource.wnacgOnly) {
      return null;
    }
    return jm.parseJmId(widget.keyword);
  }

  bool get _both =>
      !_manualBridge &&
      jm.parseExplicitJmQuery(widget.keyword) == null &&
      _jmId != null &&
      _numericSearchSource == numeric_source.NumericSearchSource.both;

  @override
  void initState() {
    super.initState();
    _host = _readCurrentHost();
    _numericSearchSource = numeric_source.numericSearchSource;
    host_config.hostEvent.subscribe(_onHostChanged);
    numeric_source.numericSearchSourceEvent.subscribe(
      _onNumericSearchSourceChanged,
    );
    if (_isLanding) {
      unawaited(_loadSearchHistory());
    }
  }

  @override
  void didUpdateWidget(covariant SearchScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.keyword != widget.keyword ||
        oldWidget.jmMetadataFetcher != widget.jmMetadataFetcher) {
      _resetScope();
      _textEditController.text = widget.keyword;
      if (_isLanding) {
        unawaited(_loadSearchHistory());
      }
    }
  }

  Future<void> _loadSearchHistory() async {
    final loaded = await search_history.loadSearchHistory();
    if (!mounted) return;
    setState(() {
      _searchHistory = loaded;
    });
  }

  Future<void> _removeHistoryItem(String query) async {
    final updated = await search_history.removeSearchHistoryItem(
      query,
      current: _searchHistory,
    );
    if (!mounted) return;
    setState(() {
      _searchHistory = updated;
    });
  }

  Future<void> _clearHistory() async {
    await search_history.clearSearchHistory();
    if (!mounted) return;
    setState(() {
      _searchHistory = const <String>[];
    });
  }

  void _submitSearch(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return;
    unawaited(
      search_history
          .addSearchHistory(
            trimmed,
            current: _isLanding ? _searchHistory : null,
          )
          .catchError((Object _) => const <String>[]),
    );
    _leaving = true;
    _requestGeneration++;
    _lookupGeneration++;
    Navigator.pushReplacement(
      context,
      MaterialPageRoute(
        builder: (context) => SearchScreen(
          keyword: trimmed,
          initialSort: _sort,
          jmMetadataFetcher: widget.jmMetadataFetcher,
        ),
      ),
    );
  }

  void _invalidatePages() {
    _requestGeneration++;
    _titlePageLoading = false;
    _digitResultCount = null;
    _titleResultCount = null;
    _pageCursors.clear();
    _pageFlights.clear();
  }

  void _resetScope() {
    _invalidatePages();
    _lookupGeneration++;
    _titleRevision++;
    _showTitle = false;
    _sourceChosen = false;
    _manualBridge = false;
    _jmResolving = false;
    _jmBannerExpanded = false;
    _jmBannerUserToggled = false;
    _jmQueryMode = _JmQueryMode.title;
    _titleQuery = null;
    _prefilledRawTitle = null;
    _prefilledCleanTitle = null;
    _titleController.clear();
    _resolvedJmMetadata = null;
    _jmLookupError = null;
    _jmLookupRetryable = true;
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
    if (!mounted || nextHost == _host) return;
    setState(() {
      _resetScope();
      _host = nextHost;
    });
  }

  void _onNumericSearchSourceChanged(Object? _) {
    final nextSource = numeric_source.numericSearchSource;
    if (!mounted || nextSource == _numericSearchSource) return;
    setState(() {
      _resetScope();
      _numericSearchSource = nextSource;
    });
  }

  late final TextEditingController _textEditController = TextEditingController(
    text: widget.keyword,
  );
  late final sb.SearchBar _searchBar = sb.SearchBar(
    hintText: '搜索漫画、作者或禁漫号',
    controller: _textEditController,
    inBar: false,
    setState: setState,
    onSubmitted: _submitSearch,
    buildDefaultAppBar: (BuildContext context) {
      final sortLabel = _currentSortLabel();
      final displayTitle = widget.keyword.trim().isNotEmpty
          ? widget.keyword.trim()
          : (_titleQuery ?? '禁漫号查找');
      return AppBar(
        title: Text(
          _sort == site.searchSortCreateTimeDesc
              ? displayTitle
              : '$displayTitle · $sortLabel',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          _searchBar.getSearchAction(context),
          IconButton(
            key: searchJmBridgeActionKey,
            tooltip: '禁漫号查找',
            icon: const Icon(Icons.tag_rounded),
            onPressed: () => unawaited(_openJmBridge()),
          ),
          _buildSortMenu(),
        ],
      );
    },
  );

  String _currentSortLabel() {
    for (final option in searchSortOptions) {
      if (option.value == _sort) return option.label;
    }
    return '最新';
  }

  Widget _buildSortMenu() => PopupMenuButton<String>(
    key: const Key('SEARCH_SORT_BUTTON'),
    tooltip: '排序',
    icon: const Icon(Icons.sort),
    initialValue: _sort,
    onSelected: (value) {
      if (value == _sort) return;
      setState(() {
        _sort = value;
        if (_resolvedJmMetadata != null) {
          _invalidatePages();
        } else {
          _resetScope();
        }
      });
    },
    itemBuilder: (context) => searchSortOptions
        .map(
          (option) => CheckedPopupMenuItem<String>(
            value: option.value,
            checked: option.value == _sort,
            child: Text(option.label),
          ),
        )
        .toList(),
  );

  @override
  void dispose() {
    _requestGeneration++;
    _lookupGeneration++;
    host_config.hostEvent.unsubscribe(_onHostChanged);
    numeric_source.numericSearchSourceEvent.unsubscribe(
      _onNumericSearchSourceChanged,
    );
    _textEditController.dispose();
    _titleController.dispose();
    _landingFocusNode.dispose();
    super.dispose();
  }

  Future<void> _openJmBridge() async {
    final generation = _requestGeneration;
    final title = await showJmBridgeDialog(
      context: context,
      initialId: jm.parseJmId(widget.keyword) ?? '',
      fetchMetadata: widget.jmMetadataFetcher,
    );
    if (!mounted ||
        generation != _requestGeneration ||
        title == null ||
        title.trim().isEmpty) {
      return;
    }
    setState(() {
      _resetScope();
      _manualBridge = true;
      _titleQuery = title.trim();
      _titleController.text = title.trim();
    });
  }

  bool _scopeCurrent(int generation, String sort, String activeHost) =>
      mounted &&
      !_leaving &&
      generation == _requestGeneration &&
      sort == _sort &&
      activeHost == _host &&
      activeHost == _readCurrentHost();

  void _ensureJmResolved(String id) {
    if (_leaving ||
        _jmResolving ||
        _resolvedJmMetadata != null ||
        _jmLookupError != null)
      return;
    _jmResolving = true;
    final generation = _requestGeneration;
    final lookup = ++_lookupGeneration;
    final sort = _sort;
    final activeHost = _host;
    // A synchronous injected failure must not call setState during build.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      bool current() {
        final valid =
            _scopeCurrent(generation, sort, activeHost) &&
            lookup == _lookupGeneration;
        if (!valid &&
            generation == _requestGeneration &&
            lookup == _lookupGeneration) {
          _jmResolving = false;
        }
        return valid;
      }

      if (!current()) return;
      try {
        final fetcher = widget.jmMetadataFetcher ?? jm.fetchJmAlbumMetadata;
        final metadata = await fetcher(id);
        if (!current()) return;
        final title = jm_query
            .jmTitleQuery(metadata.title, author: metadata.author)
            .trim();
        if (title.isEmpty) throw const jm.JmBridgeException('Missing title');
        setState(() {
          _jmResolving = false;
          _resolvedJmMetadata = metadata;
          if (!_jmBannerUserToggled && _titleResultCount != 0) {
            _jmBannerExpanded = false;
          }
          // Preserve a title the user submitted while the lookup was pending.
          if (_titleQuery == null) {
            _titleQuery = title;
            if (_both && title == widget.keyword.trim()) {
              _titleResultCount = _digitResultCount;
              if (_titleResultCount == 0) {
                _jmBannerExpanded = true;
              }
            }
            if (_titleController.text.trim().isEmpty) {
              _prefilledRawTitle = metadata.title.trim();
              _prefilledCleanTitle = title;
              _titleController.text = _prefilledRawTitle!;
            }
          }
        });
      } catch (error) {
        if (!current()) return;
        final failure = jm.jmBridgeFailure(error);
        setState(() {
          _jmResolving = false;
          _jmLookupError = failure.label;
          _jmLookupRetryable = failure.canRetry;
          _jmBannerExpanded = true;
        });
      }
    });
  }

  void _applyJmQuery(String query, _JmQueryMode mode) {
    FocusScope.of(context).unfocus();
    setState(() {
      final changed = _titleQuery != query;
      if (changed || (_titleResultCount == 0 && !_titlePageLoading)) {
        _titleRevision++;
        if (changed) _titlePageLoading = false;
        _titleResultCount = _both && query == widget.keyword.trim()
            ? _digitResultCount
            : null;
        _titleQuery = query;
        _pageCursors.remove('title');
      }
      _jmQueryMode = mode;
      _showTitle = true;
      _sourceChosen = true;
    });
  }

  void _submitTitle({bool related = false}) {
    final enteredTitle = _titleController.text.trim();
    if (enteredTitle.isEmpty) return;
    final title = !related && enteredTitle == _prefilledRawTitle
        ? _prefilledCleanTitle ?? enteredTitle
        : enteredTitle;
    _applyJmQuery(title, related ? _JmQueryMode.related : _JmQueryMode.title);
  }

  void _submitAuthor() {
    final author = _resolvedJmMetadata?.author?.trim() ?? '';
    if (author.isEmpty) return;
    _applyJmQuery(author, _JmQueryMode.author);
  }

  String get _activeSourceLabel => switch (_jmQueryMode) {
    _JmQueryMode.author => '作者匹配',
    _JmQueryMode.related => '相关系列',
    _JmQueryMode.title => '标题匹配',
  };

  String get _jmEmptyLabel => switch (_jmQueryMode) {
    _JmQueryMode.author => 'WNACG 暂无作者匹配结果',
    _JmQueryMode.related => 'WNACG 暂无相关系列结果，可修改标题再搜。',
    _JmQueryMode.title => 'WNACG 暂无标题匹配结果，可修改标题再搜。',
  };

  Widget _buildJmBanner() {
    final theme = Theme.of(context);
    final onSurface = theme.colorScheme.onSurface;
    final metadata = _resolvedJmMetadata;
    final summaryText = _jmLookupError != null
        ? 'JM 解析失败'
        : _jmResolving
        ? '正在解析 JM 标题…'
        : metadata != null
        ? (_jmBannerExpanded
              ? (_titleResultCount == 0 && !_titlePageLoading
                    ? 'JM ${metadata.jmId} · 暂无标题匹配'
                    : 'JM ${metadata.jmId} 匹配信息')
              : 'JM ${metadata.jmId} · ${metadata.title.trim()}')
        : (_jmBannerExpanded ? 'JM 标题搜索' : 'JM 标题 · ${_titleQuery ?? ''}');
    final bannerKey = metadata == null
        ? null
        : (_titleResultCount == 0
              ? searchJmEmptyWnacgKey
              : searchJmResolvedBannerKey);
    return Material(
      key: bannerKey,
      color: theme.scaffoldBackgroundColor,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          InkWell(
            key: searchJmBannerToggleKey,
            onTap: () => setState(() {
              _jmBannerExpanded = !_jmBannerExpanded;
              _jmBannerUserToggled = true;
            }),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                children: [
                  Icon(
                    _jmLookupError != null
                        ? Icons.error_outline
                        : Icons.tag_rounded,
                    size: 18,
                    color: _jmLookupError != null
                        ? theme.colorScheme.error
                        : onSurface.withValues(alpha: 0.72),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      summaryText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    _jmBannerExpanded ? '收起' : '编辑',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: onSurface.withValues(alpha: 0.72),
                    ),
                  ),
                  Icon(
                    _jmBannerExpanded ? Icons.expand_less : Icons.expand_more,
                    size: 20,
                    color: onSurface.withValues(alpha: 0.72),
                  ),
                ],
              ),
            ),
          ),
          if (_jmBannerExpanded)
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * 0.4,
              ),
              child: SingleChildScrollView(child: _buildJmHeader()),
            ),
          Divider(height: 1, color: theme.dividerColor.withValues(alpha: 0.5)),
        ],
      ),
    );
  }

  Widget _buildJmHeader() {
    final metadata = _resolvedJmMetadata;
    final author = metadata?.author?.trim() ?? '';
    final related =
        metadata == null ||
            _jmQueryMode != _JmQueryMode.title ||
            _titlePageLoading ||
            _titleResultCount != 0
        ? null
        : jm_query.jmRelatedQuery(metadata.title, metadata.author);
    return Material(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 2, 12, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_jmResolving) const Text('正在解析 JM 标题…'),
            if (_jmLookupError != null)
              Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                children: [
                  Text(_jmLookupError!, key: searchJmLookupErrorKey),
                  if (_jmLookupRetryable)
                    TextButton(
                      key: searchJmLookupRetryKey,
                      onPressed: () => setState(() => _jmLookupError = null),
                      child: const Text('重试解析'),
                    ),
                ],
              ),
            if (metadata != null)
              JmSearchMetadata(
                title: metadata.title,
                author: metadata.author,
                titleController: _titleController,
              ),
            if (_titleResultCount == 0 && !_titlePageLoading)
              Text(_jmEmptyLabel),
            if (_jmQueryMode == _JmQueryMode.related)
              const Text('正在按相关系列搜索，结果可能包含其他卷。'),
            if (related != null && related != _titleQuery)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  key: searchJmRelatedKey,
                  onPressed: () {
                    _titleController.text = related;
                    _submitTitle(related: true);
                  },
                  child: const Text('查找相关系列（可能含其他卷）'),
                ),
              ),
            const SizedBox(height: 4),
            TextField(
              key: searchJmTitleInputKey,
              controller: _titleController,
              decoration: const InputDecoration(
                labelText: 'WNACG 搜索标题',
                isDense: true,
                border: OutlineInputBorder(),
              ),
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => _submitTitle(),
            ),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              children: [
                if (author.isNotEmpty)
                  TextButton.icon(
                    key: searchJmAuthorSubmitKey,
                    onPressed: _submitAuthor,
                    label: const Text('按作者搜索'),
                    icon: _jmQueryMode == _JmQueryMode.author && !_both
                        ? const Icon(Icons.check, size: 16)
                        : null,
                  ),
                TextButton(
                  key: searchJmTitleSubmitKey,
                  onPressed: _submitTitle,
                  child: const Text('按标题搜索'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _sourceChip({required bool title}) {
    final count = title ? _titleResultCount : _digitResultCount;
    final theme = Theme.of(context);
    final background = theme.scaffoldBackgroundColor;
    final onSurface = theme.colorScheme.onSurface;
    final selected = title == _showTitle;
    final selectedFill = Color.alphaBlend(
      onSurface.withValues(alpha: 0.12),
      background,
    );
    return ChoiceChip(
      key: title ? searchTitleSourceKey : searchDigitSourceKey,
      label: Text(
        '${title ? _activeSourceLabel : '编号匹配'}'
        '${count == null ? '' : ' ($count)'}',
      ),
      selected: selected,
      showCheckmark: true,
      checkmarkColor: onSurface,
      labelStyle: TextStyle(color: onSurface),
      backgroundColor: background,
      selectedColor: selectedFill,
      surfaceTintColor: Colors.transparent,
      color: WidgetStateProperty.resolveWith(
        (states) =>
            states.contains(WidgetState.selected) ? selectedFill : background,
      ),
      side: BorderSide(
        color: onSurface.withValues(alpha: selected ? 0.32 : 0.16),
      ),
      onSelected: (_) => setState(() {
        _showTitle = title;
        _sourceChosen = true;
      }),
    );
  }

  Widget _pager({required bool title}) {
    final query = title ? _titleQuery : widget.keyword.trim();
    if (query == null) {
      return Center(child: Text(_jmResolving ? '正在查找漫画标题…' : '输入标题即可搜索 WNACG'));
    }
    final generation = _requestGeneration;
    final revision = _titleRevision;
    final sort = _sort;
    final activeHost = _host;
    return ComicPager(
      key: ValueKey<String>(
        'search:$title:$query:$sort:$activeHost:$generation:${title ? revision : 0}',
      ),
      emptyTitle: !title
          ? 'WNACG 暂无匹配结果'
          : _jmQueryMode == _JmQueryMode.author
          ? 'WNACG 暂无作者匹配结果「$query」'
          : 'WNACG 暂无匹配「$query」的结果',
      onPage: (page) => _fetch(
        page,
        query: query,
        title: title,
        generation: generation,
        revision: revision,
        sort: sort,
        activeHost: activeHost,
      ),
      showViewedMark: true,
      refreshOnHostChange: false,
    );
  }

  PreferredSizeWidget _buildLandingAppBar(BuildContext context) {
    final theme = Theme.of(context);
    return AppBar(
      titleSpacing: 0,
      title: TextField(
        key: searchLandingInputKey,
        controller: _textEditController,
        focusNode: _landingFocusNode,
        autofocus: true,
        textInputAction: TextInputAction.search,
        decoration: InputDecoration(
          hintText: '搜索漫画、作者或禁漫号',
          border: InputBorder.none,
          isDense: true,
          hintStyle: theme.textTheme.bodyLarge?.copyWith(
            color: theme.colorScheme.onSurface.withValues(alpha: 0.55),
          ),
        ),
        onSubmitted: _submitSearch,
      ),
      actions: [
        ValueListenableBuilder<TextEditingValue>(
          valueListenable: _textEditController,
          builder: (context, value, _) {
            if (value.text.isEmpty) return const SizedBox.shrink();
            return IconButton(
              tooltip: '清空输入',
              icon: const Icon(Icons.close),
              onPressed: () {
                _textEditController.clear();
                _landingFocusNode.requestFocus();
              },
            );
          },
        ),
        IconButton(
          key: searchJmBridgeActionKey,
          tooltip: '禁漫号查找',
          icon: const Icon(Icons.tag_rounded),
          onPressed: () => unawaited(_openJmBridge()),
        ),
      ],
    );
  }

  Widget _buildLandingBody(BuildContext context) {
    final theme = Theme.of(context);
    final mutedColor = theme.colorScheme.onSurface.withValues(alpha: 0.65);
    return ListView(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      children: [
        ListTile(
          key: searchLandingJmActionKey,
          contentPadding: const EdgeInsets.symmetric(horizontal: 8),
          leading: const Icon(Icons.tag_rounded),
          title: const Text('禁漫号查找'),
          subtitle: const Text('输入 JM 号解析标题并转搜 WNACG'),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => unawaited(_openJmBridge()),
        ),
        ListTile(
          key: searchLandingNumericSourceKey,
          contentPadding: const EdgeInsets.symmetric(horizontal: 8),
          leading: const Icon(Icons.tune_rounded),
          title: const Text('纯数字搜索来源'),
          subtitle: Text(
            numeric_source.numericSearchSourceName,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: () =>
              unawaited(numeric_source.chooseNumericSearchSource(context)),
        ),
        const Divider(height: 16),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '最近搜索',
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: mutedColor,
                  ),
                ),
              ),
              if (_searchHistory.isNotEmpty)
                TextButton(
                  key: searchHistoryClearAllKey,
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: const Size(0, 36),
                  ),
                  onPressed: () => unawaited(_clearHistory()),
                  child: const Text('清空'),
                ),
            ],
          ),
        ),
        if (_searchHistory.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 16),
            child: Text(
              '暂无最近搜索',
              style: theme.textTheme.bodyMedium?.copyWith(color: mutedColor),
            ),
          )
        else
          for (final item in _searchHistory)
            ListTile(
              dense: true,
              contentPadding: const EdgeInsets.only(left: 8, right: 0),
              leading: Icon(Icons.history, size: 20, color: mutedColor),
              title: Text(item, maxLines: 1, overflow: TextOverflow.ellipsis),
              trailing: IconButton(
                key: ValueKey<String>('SEARCH_HISTORY_REMOVE_$item'),
                tooltip: '删除',
                icon: Icon(Icons.close, size: 18, color: mutedColor),
                onPressed: () => unawaited(_removeHistoryItem(item)),
              ),
              onTap: () => _submitSearch(item),
            ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_isLanding) {
      return Scaffold(
        appBar: _buildLandingAppBar(context),
        body: _buildLandingBody(context),
      );
    }
    final id = _jmId;
    if (id != null) _ensureJmResolved(id);
    final bridge = id != null || _manualBridge;
    return Scaffold(
      appBar: _searchBar.build(context),
      body: Column(
        children: [
          if (bridge) _buildJmBanner(),
          if (_both)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: Wrap(
                spacing: 8,
                children: [_sourceChip(title: false), _sourceChip(title: true)],
              ),
            ),
          Expanded(
            child: _both
                // Keep both pagers mounted: switching sources retains results,
                // scroll position and independent pagination without refetching.
                ? IndexedStack(
                    index: _showTitle && _titleQuery != widget.keyword.trim()
                        ? 1
                        : 0,
                    children: [
                      _pager(title: false),
                      _titleQuery == widget.keyword.trim()
                          ? const SizedBox.shrink()
                          : _pager(title: true),
                    ],
                  )
                : _pager(title: bridge),
          ),
        ],
      ),
    );
  }

  Future<FetchComicResult> _fetch(
    int page, {
    required String query,
    required bool title,
    required int generation,
    required int revision,
    required String sort,
    required String activeHost,
  }) async {
    bool current() =>
        _scopeCurrent(generation, sort, activeHost) &&
        (!title || (revision == _titleRevision && query == _titleQuery));
    if (!current()) throw const site.SiteException('搜索已更新，请重试。');
    final source = title ? 'title' : 'digits';
    if (title && page == 1) _titlePageLoading = true;
    final cursors = _pageCursors.putIfAbsent(source, () => <int, String>{});
    // Share only current in-flight page loads; explicit refreshes stay fresh.
    final flightKey =
        '$generation:$source:${title ? revision : 0}:$query:$page:${page > 1 ? cursors[page] : ''}';
    final existing = _pageFlights[flightKey];
    final future =
        existing ??
        () async {
          try {
            final result = await methods.searchComicPage(
              query,
              page,
              sort: sort,
              cursor: page > 1 ? cursors[page] : null,
            );
            if (!current()) throw const site.SiteException('搜索已更新，请重试。');
            cursors.addAll(result.pageCursors);
            unawaited(
              observeLoadedCreatorPage(
                result.page.comics,
              ).catchError((Object _) {}),
            );
            return result.page;
          } on site.SiteException {
            rethrow;
          } catch (_) {
            throw const site.SiteException('搜索暂时不可用，请稍后重试。');
          }
        }();
    _pageFlights[flightKey] = future;
    try {
      final result = await future;
      if (!current()) throw const site.SiteException('搜索已更新，请重试。');
      if (page == 1) {
        setState(() {
          if (title) {
            _titlePageLoading = false;
            _titleResultCount = result.comics.length;
            if (result.comics.isEmpty) {
              _jmBannerExpanded = true;
            }
          } else {
            _digitResultCount = result.comics.length;
            if (_both && _titleQuery == widget.keyword.trim()) {
              _titleResultCount = result.comics.length;
              if (result.comics.isEmpty) {
                _jmBannerExpanded = true;
              }
            }
            if (_both && result.comics.isEmpty && !_sourceChosen)
              _showTitle = true;
          }
        });
      }
      return result;
    } finally {
      if (title && page == 1 && _titlePageLoading && current()) {
        setState(() => _titlePageLoading = false);
      }
      if (identical(_pageFlights[flightKey], future))
        _pageFlights.remove(flightKey);
    }
  }
}
