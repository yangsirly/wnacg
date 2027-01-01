import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:wnacg/backend/jm_bridge.dart' as jm;
import 'package:wnacg/backend/jm_title_query.dart' as jm_query;
import 'package:wnacg/backend/search_query.dart';
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart' as storage;
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/numeric_search_source.dart' as numeric_source;
import 'package:wnacg/configs/pager_controller_mode.dart'
    show PagerControllerMode, currentPagerControllerMode;
import 'package:wnacg/configs/search_exclusion_templates.dart';
import 'package:wnacg/configs/search_history.dart' as search_history;
import 'package:wnacg/lab/discover/creator_watch.dart';
import 'package:wnacg/lab/discover/discover_matcher.dart';
import 'package:wnacg/lab/discover/discover_models.dart';
import 'package:wnacg/lab/recommend/comic_tag_cache.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';

import 'package:wnacg/basic/entities.dart';
import 'comic_info_screen.dart';
import 'components/comic_pager.dart';
import 'components/feed_exclusion_controller.dart';
import 'components/feed_exclusion_widgets.dart';
import 'components/jm_bridge_dialog.dart';
import 'components/jm_search_metadata.dart';
import 'components/search_exclusion_template_sheet.dart';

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
const Key searchExclusionFilterActionKey = Key(
  'SEARCH_EXCLUSION_FILTER_ACTION',
);
const Key searchExclusionChipBarKey = Key('SEARCH_EXCLUSION_CHIP_BAR');
const Key searchExclusionAddChipKey = Key('SEARCH_EXCLUSION_ADD_CHIP');
const Key searchExclusionSaveTemplateChipKey = Key(
  'SEARCH_EXCLUSION_SAVE_TEMPLATE_CHIP',
);
const Key searchExclusionTemplateStripKey = Key(
  'SEARCH_EXCLUSION_TEMPLATE_STRIP',
);
const Key searchExclusionManageTemplatesKey = Key(
  'SEARCH_EXCLUSION_MANAGE_TEMPLATES',
);
const Key searchExclusionMenuButtonKey = Key('SEARCH_EXCLUSION_MENU_BUTTON');
const Key searchExclusionManageTemplatesMenuItemKey = Key(
  'SEARCH_EXCLUSION_MANAGE_TEMPLATES_MENU_ITEM',
);
const Key searchExclusionAdjustPreferencesMenuItemKey = Key(
  'SEARCH_EXCLUSION_ADJUST_PREFERENCES_MENU_ITEM',
);
const Key searchExclusionImportPreferencesChipKey = Key(
  'SEARCH_EXCLUSION_IMPORT_PREFERENCES_CHIP',
);
const Key searchExclusionSaveToPreferencesChipKey = Key(
  'SEARCH_EXCLUSION_SAVE_TO_PREFERENCES_CHIP',
);
const Key searchExclusionStatusStripKey = Key('SEARCH_EXCLUSION_STATUS_STRIP');
const Key searchExclusionShowAllKey = Key('SEARCH_EXCLUSION_SHOW_ALL');
const Key searchExclusionUndoKey = Key('SEARCH_EXCLUSION_UNDO');
const Key searchExclusionEmptyViewKey = Key('SEARCH_EXCLUSION_EMPTY_VIEW');
const Key searchExclusionEmptyLoadNextKey = Key(
  'SEARCH_EXCLUSION_EMPTY_LOAD_NEXT',
);
const Key searchExclusionEmptyErrorKey = Key('SEARCH_EXCLUSION_EMPTY_ERROR');
const Key searchExclusionEmptyShowAllKey = Key(
  'SEARCH_EXCLUSION_EMPTY_SHOW_ALL',
);
const Key searchExclusionEmptyClearKey = Key('SEARCH_EXCLUSION_EMPTY_CLEAR');
const Key searchLandingPasteActionKey = Key('SEARCH_LANDING_PASTE_ACTION');
const Key searchLandingDirectJumpCardKey = Key(
  'SEARCH_LANDING_DIRECT_JUMP_CARD',
);
const Key searchLandingDirectJumpButtonKey = Key(
  'SEARCH_LANDING_DIRECT_JUMP_BUTTON',
);
const Key searchNumericDirectJumpBannerKey = Key(
  'SEARCH_NUMERIC_DIRECT_JUMP_BANNER',
);
const Key searchBackToTopButtonKey = Key('SEARCH_BACK_TO_TOP_BUTTON');

enum _ExclusionMenuAction {
  saveTemplate,
  saveToPreferences,
  manageTemplates,
  adjustPreferences,
}

final RegExp _positiveDigitsPattern = RegExp(r'^\d+$');

int? _parsePositiveComicId(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty || !_positiveDigitsPattern.hasMatch(trimmed)) {
    return null;
  }
  final parsed = int.tryParse(trimmed);
  return (parsed != null && parsed > 0) ? parsed : null;
}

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
  final List<String> initialExcludedTags;
  final JmMetadataFetcher? jmMetadataFetcher;
  final ComicTagCache? tagCache;
  final DiscoverTextMatcher? textMatcher;
  final TagRecommendController? recommendController;

  const SearchScreen({
    this.keyword = '',
    this.initialSort = site.searchSortCreateTimeDesc,
    this.initialExcludedTags = const <String>[],
    this.jmMetadataFetcher,
    this.tagCache,
    this.textMatcher,
    this.recommendController,
    super.key,
  });

  @override
  State<StatefulWidget> createState() => _SearchScreenState();
}

enum _JmQueryMode { title, author, related }

class _SourceExclusionSnapshot {
  final int hiddenCount;
  final Set<int> excludedComicIds;
  final Set<ComicSimple> excludedFallbackComics;
  final Set<int> evaluatedComicIds;
  final Set<ComicSimple> evaluatedFallbackComics;

  const _SourceExclusionSnapshot({
    required this.hiddenCount,
    required this.excludedComicIds,
    required this.excludedFallbackComics,
    required this.evaluatedComicIds,
    required this.evaluatedFallbackComics,
  });

  static const _SourceExclusionSnapshot empty = _SourceExclusionSnapshot(
    hiddenCount: 0,
    excludedComicIds: <int>{},
    excludedFallbackComics: <ComicSimple>{},
    evaluatedComicIds: <int>{},
    evaluatedFallbackComics: <ComicSimple>{},
  );

  bool? lookup(ComicSimple comic) {
    if (comic.id > 0) {
      if (!evaluatedComicIds.contains(comic.id)) return null;
      return excludedComicIds.contains(comic.id);
    }
    if (!evaluatedFallbackComics.contains(comic)) return null;
    return excludedFallbackComics.contains(comic);
  }
}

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
  final ComicPagerController _digitsPagerController = ComicPagerController();
  final ComicPagerController _titlePagerController = ComicPagerController();
  final Map<String, Map<int, String>> _pageCursors = {};
  final Map<String, Future<FetchComicResult>> _pageFlights = {};
  final Map<String, List<ComicSimple>> _loadedComicsBySource = {};
  final Map<int, List<String>> _cachedTagsByComicId = {};
  late final ComicTagCache _tagCache = widget.tagCache ?? sharedComicTagCache;
  late TagRecommendController _recommendController;
  late final FeedExclusionController _feedExclusionController;
  bool _feedExclusionInitialized = false;
  late String _positiveKeyword;
  late List<String> _excludedTags;
  List<String>? _previousExcludedTags;
  bool _showExclusionBar = false;
  DiscoverTextMatcher? _loadedTextMatcher;
  DiscoverTextMatcher? _cachedNormalizedMatcher;
  List<String>? _cachedNormalizedExcludedTags;
  final Map<String, _SourceExclusionSnapshot> _sourceExclusionCache = {};
  final Map<String, bool Function(ComicSimple)> _itemFilterBySource = {};

  bool get _showAllExcluded =>
      _feedExclusionInitialized && _feedExclusionController.showAllExcluded;

  List<String> _currentExemptTagQueries() {
    final queries = <String>[];
    void addTerms(String? raw) {
      final trimmed = raw?.trim() ?? '';
      if (trimmed.isEmpty) {
        return;
      }
      queries.add(trimmed);
      for (final token in trimmed.split(RegExp(r'\s+'))) {
        if (token.isNotEmpty && token != trimmed) {
          queries.add(token);
        }
      }
    }

    addTerms(_positiveKeyword);
    if (_titleQuery != null && _titleQuery != _positiveKeyword) {
      addTerms(_titleQuery);
    }
    return queries;
  }

  void _syncExemptTagQueries() {
    if (_feedExclusionInitialized) {
      _feedExclusionController.setExemptTagQueries(_currentExemptTagQueries());
    }
  }

  void _invalidateAllExclusionCaches() {
    _cachedNormalizedMatcher = null;
    _cachedNormalizedExcludedTags = null;
    _sourceExclusionCache.clear();
    _itemFilterBySource.clear();
  }

  void _invalidateSourceExclusionCache(String sourceKey) {
    _sourceExclusionCache.remove(sourceKey);
    _itemFilterBySource.remove(sourceKey);
  }

  List<String> _ensureNormalizedExcludedTags() {
    final matcher = _effectiveTextMatcher;
    if (!identical(_cachedNormalizedMatcher, matcher)) {
      _cachedNormalizedMatcher = matcher;
      _cachedNormalizedExcludedTags = null;
      _sourceExclusionCache.clear();
      _itemFilterBySource.clear();
    }
    return _cachedNormalizedExcludedTags ??= prepareExcludedTagsForMatching(
      _excludedTags,
      matcher: matcher,
    );
  }

  DiscoverTextMatcher get _effectiveTextMatcher =>
      widget.textMatcher ??
      _loadedTextMatcher ??
      discoverMatcherProvider.current;

  bool get _isLanding => _positiveKeyword.isEmpty && !_manualBridge;

  String? get _jmId {
    if (_manualBridge) return null;
    final explicit = jm.parseExplicitJmQuery(_positiveKeyword);
    if (explicit != null) return explicit;
    if (_numericSearchSource == numeric_source.NumericSearchSource.wnacgOnly) {
      return null;
    }
    return jm.parseJmId(_positiveKeyword);
  }

  bool get _both =>
      !_manualBridge &&
      jm.parseExplicitJmQuery(_positiveKeyword) == null &&
      _jmId != null &&
      _numericSearchSource == numeric_source.NumericSearchSource.both;

  void _syncQueryFromWidget() {
    final parsed = parseSearchQuery(widget.keyword);
    _positiveKeyword = parsed.positiveQuery;
    _excludedTags = List<String>.of(
      normalizeExcludedTags(<String>[
        ...parsed.excludedTags,
        ...widget.initialExcludedTags,
      ]),
    );
    _previousExcludedTags = null;
    if (_feedExclusionInitialized) {
      _feedExclusionController.resetShowAllExcluded();
      _feedExclusionController.setExemptTagQueries(_currentExemptTagQueries());
    }
    _showExclusionBar = _excludedTags.isNotEmpty;
    _invalidateAllExclusionCaches();
  }

  Future<void> _ensureTextMatcherLoaded() async {
    if (widget.textMatcher != null ||
        discoverMatcherProvider.current.supportsZhScriptFolding) {
      return;
    }
    try {
      final matcher = await discoverMatcherProvider.ensureLoaded();
      if (!mounted) return;
      if (matcher.supportsZhScriptFolding &&
          !identical(_loadedTextMatcher, matcher)) {
        setState(() {
          _loadedTextMatcher = matcher;
          _invalidateAllExclusionCaches();
        });
      }
    } catch (_) {
      // Fall back to ASCII/case normalization if OpenCC assets are unavailable.
    }
  }

  @override
  void initState() {
    super.initState();
    _recommendController =
        widget.recommendController ?? labTagRecommendController;
    _recommendController.addListener(_onRecommendChanged);
    _syncQueryFromWidget();
    _feedExclusionController = FeedExclusionController(
      source: DiscoverSource.updates,
      sources: DiscoverSource.values,
      recommendController: _recommendController,
      tagCache: _tagCache,
      ensureMatcherLoaded: widget.textMatcher != null
          ? () async => widget.textMatcher!
          : null,
      exemptTagQueries: _currentExemptTagQueries(),
    );
    _feedExclusionInitialized = true;
    _feedExclusionController.addListener(_onFeedExclusionsChanged);
    _host = _readCurrentHost();
    _numericSearchSource = numeric_source.numericSearchSource;
    host_config.hostEvent.addListener(_onHostChanged);
    numeric_source.numericSearchSourceEvent.addListener(
      _onNumericSearchSourceChanged,
    );
    searchExclusionTemplatesEvent.addListener(_onExclusionTemplatesChanged);
    if (!searchExclusionTemplatesLoaded && storage.isStorageReady) {
      unawaited(initSearchExclusionTemplates());
    }
    if (_excludedTags.isNotEmpty) {
      unawaited(_ensureTextMatcherLoaded());
      _ensureRecommendOptInLoaded();
    }
    if (_isLanding) {
      unawaited(_loadSearchHistory());
    }
  }

  void _onFeedExclusionsChanged() {
    if (!mounted) {
      return;
    }
    setState(() {
      _invalidateAllExclusionCaches();
    });
  }

  void _onRecommendChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  void _onExclusionTemplatesChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  void _ensureRecommendOptInLoaded() {
    unawaited(_loadRecommendOptInBestEffort());
  }

  Future<void> _loadRecommendOptInBestEffort() async {
    try {
      if (!_recommendController.isOptInLoaded) {
        await _recommendController.ensureOptInLoaded();
      }
      if (_recommendController.isEnabled) {
        final before = _recommendController.tagCanonicalizer;
        final after = await _recommendController.ensureTagCanonicalizer();
        if (mounted && !identical(before, after)) {
          setState(() {});
        }
      }
    } catch (_) {
      // Best-effort opt-in hydration; never fail search UI.
    }
  }

  List<String> get _activePreferenceExcludedTags {
    if (!_recommendController.isEnabled ||
        _recommendController.storageIssue != null) {
      return const <String>[];
    }
    final snap = _recommendController.snapshot;
    return normalizeExcludedTags(<String>[
      ...snap.stored.importedTags.excludedTags,
      if (snap.ranking?.profile != null) ...snap.ranking!.profile.excludedTags,
    ]);
  }

  List<String> get _unsavedPreferenceExcludedTags {
    if (!_recommendController.isEnabled ||
        _recommendController.storageIssue != null ||
        _excludedTags.isEmpty) {
      return const <String>[];
    }
    final tagKey = _recommendController.tagCanonicalizer;
    final existing = <String>{
      for (final tag in _activePreferenceExcludedTags) tagKey(tag),
    };
    return _excludedTags
        .where((tag) => !existing.contains(tagKey(tag)))
        .toList(growable: false);
  }

  @override
  void didUpdateWidget(covariant SearchScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextRecommend =
        widget.recommendController ?? labTagRecommendController;
    if (!identical(nextRecommend, _recommendController)) {
      _recommendController.removeListener(_onRecommendChanged);
      _recommendController = nextRecommend;
      _recommendController.addListener(_onRecommendChanged);
    }
    if (oldWidget.keyword != widget.keyword ||
        oldWidget.jmMetadataFetcher != widget.jmMetadataFetcher ||
        oldWidget.initialExcludedTags != widget.initialExcludedTags) {
      _resetScope();
      _syncQueryFromWidget();
      _textEditController.text = _isLanding
          ? ''
          : formatSearchQueryWithExclusions(_positiveKeyword, _excludedTags);
      if (_excludedTags.isNotEmpty) {
        unawaited(_ensureTextMatcherLoaded());
      }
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

  void _openDirectComic(int aid) {
    if (aid <= 0 || !mounted) return;
    FocusScope.of(context).unfocus();
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (context) => ComicInfoScreen(
          ComicSimple(id: aid, cover: '', title: '作品 #$aid', favouriteId: 0),
        ),
      ),
    );
  }

  Future<void> _pasteFromClipboard() async {
    String pasted = '';
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      pasted = data?.text?.trim() ?? '';
    } on PlatformException {
      pasted = '';
    } on MissingPluginException {
      pasted = '';
    }
    if (!mounted) return;
    if (pasted.isEmpty) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(duration: Duration(seconds: 2), content: Text('剪贴板为空')),
      );
      return;
    }
    _textEditController.value = TextEditingValue(
      text: pasted,
      selection: TextSelection.collapsed(offset: pasted.length),
    );
    _landingFocusNode.requestFocus();
  }

  void _submitSearch(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return;
    final directAid = site.parseWnacgComicId(trimmed);
    if (directAid != null) {
      _openDirectComic(directAid);
      return;
    }
    final parsed = parseSearchQuery(trimmed);
    final mergedExclusions = normalizeExcludedTags(<String>[
      if (_isLanding) ..._excludedTags,
      ...parsed.excludedTags,
    ]);
    if (parsed.positiveQuery.isEmpty) {
      if (mergedExclusions.isNotEmpty) {
        setState(() {
          _previousExcludedTags = List<String>.of(_excludedTags);
          _excludedTags = List<String>.of(mergedExclusions);
          _showExclusionBar = true;
          _feedExclusionController.resetShowAllExcluded();
          _invalidateAllExclusionCaches();
        });
        unawaited(_ensureTextMatcherLoaded());
        _textEditController.clear();
        _landingFocusNode.requestFocus();
      }
      return;
    }
    final formattedQuery = formatSearchQueryWithExclusions(
      parsed.positiveQuery,
      mergedExclusions,
    );
    unawaited(
      search_history
          .addSearchHistory(
            formattedQuery,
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
          keyword: formattedQuery,
          initialSort: _sort,
          jmMetadataFetcher: widget.jmMetadataFetcher,
          tagCache: widget.tagCache,
          textMatcher: widget.textMatcher,
          recommendController: widget.recommendController,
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
    _loadedComicsBySource.clear();
    if (_feedExclusionInitialized) {
      _feedExclusionController.clearAllScopes(resetShowAll: true);
    }
    _invalidateAllExclusionCaches();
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

  void _onHostChanged() {
    final nextHost = _readCurrentHost();
    if (!mounted || nextHost == _host) return;
    setState(() {
      _resetScope();
      _host = nextHost;
    });
  }

  void _onNumericSearchSourceChanged() {
    final nextSource = numeric_source.numericSearchSource;
    if (!mounted || nextSource == _numericSearchSource) return;
    setState(() {
      _resetScope();
      _numericSearchSource = nextSource;
    });
  }

  late final TextEditingController _textEditController = TextEditingController(
    text: _isLanding
        ? ''
        : formatSearchQueryWithExclusions(_positiveKeyword, _excludedTags),
  );
  bool _isSearchingResults = false;

  String _activeResultsSearchQuery() {
    final baseKeyword = _positiveKeyword.isNotEmpty
        ? _positiveKeyword
        : (_manualBridge ? (_titleQuery ?? '') : '');
    return formatSearchQueryWithExclusions(baseKeyword, _excludedTags);
  }

  void _syncResultsSearchController() {
    final query = _activeResultsSearchQuery();
    _textEditController.value = TextEditingValue(
      text: query,
      selection: TextSelection.collapsed(offset: query.length),
    );
  }

  void _beginResultsSearch(BuildContext context) {
    if (_isSearchingResults) return;
    _syncResultsSearchController();
    ModalRoute.of(context)?.addLocalHistoryEntry(
      LocalHistoryEntry(
        onRemove: () {
          if (!mounted) return;
          _syncResultsSearchController();
          setState(() {
            _isSearchingResults = false;
          });
        },
      ),
    );
    setState(() {
      _isSearchingResults = true;
    });
  }

  AppBar _buildResultsDefaultAppBar(BuildContext context) {
    final sortLabel = _currentSortLabel();
    final displayTitle = _positiveKeyword.isNotEmpty
        ? _positiveKeyword
        : (_titleQuery ?? '禁漫号查找');
    return AppBar(
      title: CcText(
        _sort == site.searchSortCreateTimeDesc
            ? displayTitle
            : '$displayTitle · $sortLabel',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      actions: [
        IconButton(
          tooltip: '搜索',
          icon: const Icon(Icons.search),
          onPressed: () => _beginResultsSearch(context),
        ),
        _buildExclusionFilterAction(),
        IconButton(
          key: searchJmBridgeActionKey,
          tooltip: '禁漫号查找',
          icon: const Icon(Icons.tag_rounded),
          onPressed: () => unawaited(_openJmBridge()),
        ),
        _buildSortMenu(),
      ],
    );
  }

  AppBar _buildResultsSearchAppBar(BuildContext context) {
    final theme = Theme.of(context);
    final buttonColor = theme.iconTheme.color;
    return AppBar(
      leading: IconButton(
        icon: const BackButtonIcon(),
        color: buttonColor,
        tooltip: MaterialLocalizations.of(context).backButtonTooltip,
        onPressed: () async {
          final popped = await Navigator.maybePop(context);
          if (!popped && mounted && _isSearchingResults) {
            _syncResultsSearchController();
            setState(() {
              _isSearchingResults = false;
            });
          }
        },
      ),
      backgroundColor: theme.canvasColor,
      title: Directionality(
        textDirection: Directionality.of(context),
        child: TextField(
          key: const Key('SearchBarTextField'),
          keyboardType: TextInputType.text,
          textInputAction: TextInputAction.search,
          decoration: InputDecoration(
            hintText: '搜索漫画、作者或禁漫号',
            hintStyle: TextStyle(color: theme.colorScheme.onSurfaceVariant),
            enabledBorder: InputBorder.none,
            focusedBorder: InputBorder.none,
            border: InputBorder.none,
          ),
          onSubmitted: (String value) async {
            await Navigator.maybePop(context);
            if (!mounted) return;
            _submitSearch(value);
          },
          autofocus: true,
          controller: _textEditController,
        ),
      ),
      actions: <Widget>[
        ValueListenableBuilder<TextEditingValue>(
          valueListenable: _textEditController,
          builder: (context, value, _) {
            return IconButton(
              tooltip: '清空输入',
              icon: const Icon(Icons.clear),
              color: buttonColor,
              disabledColor: theme.disabledColor,
              onPressed: value.text.isEmpty
                  ? null
                  : () {
                      _textEditController.clear();
                    },
            );
          },
        ),
      ],
    );
  }

  Widget _buildExclusionFilterAction() => IconButton(
    key: searchExclusionFilterActionKey,
    tooltip: '排除标签',
    icon: Icon(
      _excludedTags.isNotEmpty
          ? Icons.filter_alt_rounded
          : Icons.filter_alt_outlined,
    ),
    onPressed: () {
      setState(() {
        _showExclusionBar = !_showExclusionBar;
      });
      if (_showExclusionBar) {
        _ensureRecommendOptInLoaded();
      }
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
    _recommendController.removeListener(_onRecommendChanged);
    _feedExclusionController.removeListener(_onFeedExclusionsChanged);
    _feedExclusionController.dispose();
    host_config.hostEvent.removeListener(_onHostChanged);
    numeric_source.numericSearchSourceEvent.removeListener(
      _onNumericSearchSourceChanged,
    );
    searchExclusionTemplatesEvent.removeListener(_onExclusionTemplatesChanged);
    _textEditController.dispose();
    _titleController.dispose();
    _landingFocusNode.dispose();
    _digitsPagerController.dispose();
    _titlePagerController.dispose();
    super.dispose();
  }

  Future<void> _openJmBridge() async {
    final generation = _requestGeneration;
    final title = await showJmBridgeDialog(
      context: context,
      initialId: jm.parseJmId(_positiveKeyword) ?? '',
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
      _syncExemptTagQueries();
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
            _syncExemptTagQueries();
            if (_both && title == _positiveKeyword) {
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
        _titleResultCount = _both && query == _positiveKeyword
            ? _digitResultCount
            : null;
        _titleQuery = query;
        _pageCursors.remove('title');
        _syncExemptTagQueries();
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

  void _applyExclusionUpdate(List<String> next) {
    final normalized = List<String>.of(normalizeExcludedTags(next));
    if (normalized.length == _excludedTags.length &&
        List<int>.generate(
          normalized.length,
          (i) => i,
        ).every((i) => normalized[i] == _excludedTags[i])) {
      return;
    }
    setState(() {
      _previousExcludedTags = List<String>.of(_excludedTags);
      _excludedTags = normalized;
      _feedExclusionController.resetShowAllExcluded();
      _invalidateAllExclusionCaches();
      if (_excludedTags.isNotEmpty) {
        _showExclusionBar = true;
      }
      if (!_isLanding) {
        _textEditController.text = formatSearchQueryWithExclusions(
          _positiveKeyword,
          _excludedTags,
        );
      }
    });
    if (_excludedTags.isNotEmpty) {
      unawaited(_ensureTextMatcherLoaded());
    }
  }

  void _removeExcludedTag(String tag) {
    _applyExclusionUpdate(
      _excludedTags.where((item) => item != tag).toList(growable: false),
    );
  }

  void _clearExcludedTags() {
    if (_excludedTags.isEmpty) return;
    _applyExclusionUpdate(const <String>[]);
  }

  void _undoExclusionChange() {
    final previous = _previousExcludedTags;
    if (previous == null) return;
    setState(() {
      _excludedTags = List<String>.of(previous);
      _previousExcludedTags = null;
      _feedExclusionController.resetShowAllExcluded();
      _invalidateAllExclusionCaches();
      if (_excludedTags.isNotEmpty) {
        _showExclusionBar = true;
      }
      if (!_isLanding) {
        _textEditController.text = formatSearchQueryWithExclusions(
          _positiveKeyword,
          _excludedTags,
        );
      }
    });
    if (_excludedTags.isNotEmpty) {
      unawaited(_ensureTextMatcherLoaded());
    }
  }

  Future<void> _promptAddExcludedTag() async {
    final controller = TextEditingController();
    final submitted = await showDialog<String>(
      context: context,
      builder: (BuildContext dialogContext) {
        return AlertDialog(
          title: const Text('排除标签'),
          content: TextField(
            key: const Key('SEARCH_EXCLUSION_DIALOG_INPUT'),
            controller: controller,
            autofocus: true,
            textInputAction: TextInputAction.done,
            decoration: const InputDecoration(
              hintText: '输入要排除的标签（如 NTR、生肉）',
              border: OutlineInputBorder(),
              isDense: true,
            ),
            onSubmitted: (value) => Navigator.of(dialogContext).pop(value),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('取消'),
            ),
            FilledButton(
              key: const Key('SEARCH_EXCLUSION_DIALOG_CONFIRM'),
              onPressed: () => Navigator.of(dialogContext).pop(controller.text),
              child: const Text('添加'),
            ),
          ],
        );
      },
    );
    controller.dispose();
    if (!mounted || submitted == null || submitted.trim().isEmpty) return;
    final parts = submitted
        .split(RegExp(r'[,，\n]+'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty);
    _applyExclusionUpdate(<String>[..._excludedTags, ...parts]);
  }

  _SourceExclusionSnapshot _exclusionSnapshotForSource(String sourceKey) {
    if (_excludedTags.isEmpty) {
      return _SourceExclusionSnapshot.empty;
    }
    final normalizedExcludes = _ensureNormalizedExcludedTags();
    if (normalizedExcludes.isEmpty) {
      return _SourceExclusionSnapshot.empty;
    }
    final cached = _sourceExclusionCache[sourceKey];
    if (cached != null) {
      return cached;
    }
    final loaded = _loadedComicsBySource[sourceKey];
    if (loaded == null || loaded.isEmpty) {
      return _SourceExclusionSnapshot.empty;
    }
    final matcher = _effectiveTextMatcher;
    final excludedIds = <int>{};
    final excludedFallback = <ComicSimple>{};
    final evaluatedIds = <int>{};
    final evaluatedFallback = <ComicSimple>{};
    var hidden = 0;
    for (final comic in loaded) {
      final matched = comicMatchesPreNormalizedExcludedTags(
        comic: comic,
        normalizedExcludedTags: normalizedExcludes,
        cachedTags: comic.id > 0 ? _cachedTagsByComicId[comic.id] : null,
        matcher: matcher,
      );
      if (comic.id > 0) {
        evaluatedIds.add(comic.id);
        if (matched) {
          excludedIds.add(comic.id);
          hidden++;
        }
      } else {
        evaluatedFallback.add(comic);
        if (matched) {
          excludedFallback.add(comic);
          hidden++;
        }
      }
    }
    final snapshot = _SourceExclusionSnapshot(
      hiddenCount: hidden,
      excludedComicIds: excludedIds,
      excludedFallbackComics: excludedFallback,
      evaluatedComicIds: evaluatedIds,
      evaluatedFallbackComics: evaluatedFallback,
    );
    _sourceExclusionCache[sourceKey] = snapshot;
    return snapshot;
  }

  bool Function(ComicSimple)? _itemFilterForSource(String sourceKey) {
    if (_showAllExcluded) {
      return null;
    }
    final hasManual = _excludedTags.isNotEmpty;
    final savedFilter = _feedExclusionController.itemFilterFor(sourceKey);
    if (!hasManual) {
      return savedFilter;
    }
    final normalizedExcludes = _ensureNormalizedExcludedTags();
    final matcher = _effectiveTextMatcher;
    if (normalizedExcludes.isEmpty) {
      return savedFilter;
    }
    return _itemFilterBySource.putIfAbsent(sourceKey, () {
      bool manualAllowed(ComicSimple comic) {
        final cached = _exclusionSnapshotForSource(sourceKey).lookup(comic);
        if (cached != null) {
          return !cached;
        }
        return !comicMatchesPreNormalizedExcludedTags(
          comic: comic,
          normalizedExcludedTags: normalizedExcludes,
          cachedTags: comic.id > 0 ? _cachedTagsByComicId[comic.id] : null,
          matcher: matcher,
        );
      }

      if (savedFilter == null) {
        return manualAllowed;
      }
      return (ComicSimple comic) => manualAllowed(comic) && savedFilter(comic);
    });
  }

  String _activeSourceKey(bool bridge) {
    if (_both) {
      return (_showTitle && _titleQuery != _positiveKeyword)
          ? 'title'
          : 'digits';
    }
    return bridge ? 'title' : 'digits';
  }

  int _hiddenCountForSource(String sourceKey) {
    final hasManual = _excludedTags.isNotEmpty;
    final hasSaved = _feedExclusionController.hasActiveExclusions;
    if (!hasManual && !hasSaved) {
      return 0;
    }
    if (!hasManual) {
      return _feedExclusionController.hiddenCountFor(sourceKey);
    }
    if (!hasSaved) {
      return _exclusionSnapshotForSource(sourceKey).hiddenCount;
    }
    final loaded = _loadedComicsBySource[sourceKey];
    if (loaded == null || loaded.isEmpty) {
      return _feedExclusionController.hiddenCountFor(sourceKey);
    }
    final manualSnapshot = _exclusionSnapshotForSource(sourceKey);
    var hidden = 0;
    for (final comic in loaded) {
      final manualHidden = manualSnapshot.lookup(comic) ?? false;
      final savedHidden = _feedExclusionController.isComicExcluded(
        sourceKey,
        comic,
      );
      if (manualHidden || savedHidden) {
        hidden++;
      }
    }
    return hidden;
  }

  Future<void> _hydrateTagCacheForComics(
    List<ComicSimple> comics, {
    required int generation,
    required String activeHost,
  }) async {
    if (widget.tagCache == null && !storage.isStorageReady) {
      return;
    }
    final missingIds = <int>[
      for (final comic in comics)
        if (comic.id > 0 && !_cachedTagsByComicId.containsKey(comic.id))
          comic.id,
    ];
    if (missingIds.isEmpty) return;
    try {
      final hits = await _tagCache.lookupEntryBatchAsync(
        activeHost,
        missingIds,
      );
      if (!mounted ||
          generation != _requestGeneration ||
          activeHost != _host ||
          hits.isEmpty) {
        return;
      }
      var changed = false;
      for (final entry in hits.entries) {
        if (entry.value.tags.isNotEmpty) {
          _cachedTagsByComicId[entry.key] = entry.value.tags;
          changed = true;
        }
      }
      if (changed && mounted) {
        setState(() {
          _invalidateAllExclusionCaches();
        });
      }
    } catch (_) {
      // Tag cache lookup is best-effort and must never fail search rendering.
    }
  }

  void _applyExclusionTemplate(SearchExclusionTemplate template) {
    if (template.tags.isEmpty) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text('模板「${template.name}」暂无标签'),
          duration: const Duration(seconds: 2),
        ),
      );
      return;
    }
    final merged = normalizeExcludedTags(<String>[
      ..._excludedTags,
      ...template.tags,
    ]);
    if (merged.length == _excludedTags.length &&
        List<int>.generate(
          merged.length,
          (i) => i,
        ).every((i) => merged[i] == _excludedTags[i])) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text('已包含模板「${template.name}」的全部标签'),
          duration: const Duration(seconds: 2),
        ),
      );
      return;
    }
    _applyExclusionUpdate(merged);
  }

  Widget _buildExclusionChipBar(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final recommendEnabled =
        _recommendController.isEnabled &&
        _recommendController.storageIssue == null;
    final prefExcludedTags = _activePreferenceExcludedTags;
    final unsavedToPreferences = _unsavedPreferenceExcludedTags;
    final templates = searchExclusionTemplates;
    return Material(
      key: searchExclusionChipBarKey,
      color: colors.surfaceContainerLow,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: EdgeInsets.fromLTRB(12, 8, 12, templates.isEmpty ? 8 : 4),
            child: Row(
              children: [
                for (final tag in _excludedTags) ...[
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: Material(
                      key: ValueKey<String>('SEARCH_EXCLUSION_CHIP_$tag'),
                      color: colors.secondaryContainer,
                      shape: const StadiumBorder(),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        onTap: () => _removeExcludedTag(tag),
                        onLongPress: recommendEnabled
                            ? () {
                                unawaited(
                                  addExcludedTagToRecommendWithUndo(
                                    context,
                                    tag: tag,
                                    controller: _recommendController,
                                  ),
                                );
                              }
                            : null,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(minHeight: 40),
                          child: Padding(
                            padding: const EdgeInsets.only(
                              left: 12,
                              right: 10,
                              top: 6,
                              bottom: 6,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  '-$tag',
                                  style: theme.textTheme.labelMedium?.copyWith(
                                    color: colors.onSecondaryContainer,
                                  ),
                                ),
                                const SizedBox(width: 4),
                                Icon(
                                  Icons.close,
                                  size: 16,
                                  color: colors.onSecondaryContainer,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
                Material(
                  key: searchExclusionAddChipKey,
                  color: colors.surface,
                  shape: StadiumBorder(
                    side: BorderSide(color: colors.outlineVariant),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () => unawaited(_promptAddExcludedTag()),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 40),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        child: Center(
                          child: Text(
                            '+ 排除标签',
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: colors.onSurface,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Material(
                  key: searchExclusionMenuButtonKey,
                  color: colors.surface,
                  shape: StadiumBorder(side: BorderSide(color: colors.primary)),
                  clipBehavior: Clip.antiAlias,
                  child: PopupMenuButton<_ExclusionMenuAction>(
                    tooltip: '模板与偏好',
                    position: PopupMenuPosition.under,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                      side: BorderSide(
                        color: colors.outlineVariant.withValues(alpha: 0.6),
                      ),
                    ),
                    onSelected: (_ExclusionMenuAction action) {
                      switch (action) {
                        case _ExclusionMenuAction.saveTemplate:
                          unawaited(
                            showSaveExclusionTemplateDialog(
                              context,
                              tags: _excludedTags,
                            ),
                          );
                        case _ExclusionMenuAction.saveToPreferences:
                          unawaited(
                            addExcludedTagsToRecommendWithUndo(
                              context,
                              tags: unsavedToPreferences,
                              controller: _recommendController,
                            ),
                          );
                        case _ExclusionMenuAction.manageTemplates:
                          unawaited(showManageExclusionTemplatesSheet(context));
                        case _ExclusionMenuAction.adjustPreferences:
                          openReadingPreferencesScreen(context);
                      }
                    },
                    itemBuilder: (BuildContext menuContext) {
                      final menuTheme = Theme.of(menuContext);
                      final menuColors = menuTheme.colorScheme;
                      final prefStatusText = !recommendEnabled
                          ? '阅读偏好未开启'
                          : prefExcludedTags.isNotEmpty
                          ? '已自动套用 ${prefExcludedTags.length} 条阅读偏好'
                          : '已开启阅读偏好（暂无排除标签）';
                      return <PopupMenuEntry<_ExclusionMenuAction>>[
                        if (_excludedTags.isNotEmpty)
                          PopupMenuItem<_ExclusionMenuAction>(
                            key: searchExclusionSaveTemplateChipKey,
                            value: _ExclusionMenuAction.saveTemplate,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 4),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '存为模板',
                                    style: menuTheme.textTheme.bodyMedium
                                        ?.copyWith(
                                          fontWeight: FontWeight.w500,
                                          color: menuColors.onSurface,
                                        ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    '保存为本地快捷模板',
                                    style: menuTheme.textTheme.labelSmall
                                        ?.copyWith(
                                          color: menuColors.onSurfaceVariant,
                                        ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        if (unsavedToPreferences.isNotEmpty)
                          PopupMenuItem<_ExclusionMenuAction>(
                            key: searchExclusionSaveToPreferencesChipKey,
                            value: _ExclusionMenuAction.saveToPreferences,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 4),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '存到阅读偏好',
                                    style: menuTheme.textTheme.bodyMedium
                                        ?.copyWith(
                                          fontWeight: FontWeight.w500,
                                          color: menuColors.onSurface,
                                        ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    '全局隐藏，自动生效',
                                    style: menuTheme.textTheme.labelSmall
                                        ?.copyWith(
                                          color: menuColors.onSurfaceVariant,
                                        ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        PopupMenuItem<_ExclusionMenuAction>(
                          key: searchExclusionManageTemplatesMenuItemKey,
                          value: _ExclusionMenuAction.manageTemplates,
                          child: Text(
                            '管理模板',
                            style: menuTheme.textTheme.bodyMedium?.copyWith(
                              fontWeight: FontWeight.w500,
                              color: menuColors.onSurface,
                            ),
                          ),
                        ),
                        const PopupMenuDivider(height: 1),
                        PopupMenuItem<_ExclusionMenuAction>(
                          key: searchExclusionAdjustPreferencesMenuItemKey,
                          value: _ExclusionMenuAction.adjustPreferences,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Expanded(
                                child: Text(
                                  prefStatusText,
                                  style: menuTheme.textTheme.labelSmall
                                      ?.copyWith(
                                        color: menuColors.onSurfaceVariant,
                                      ),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Text(
                                '调整偏好',
                                style: menuTheme.textTheme.labelMedium
                                    ?.copyWith(
                                      color: menuColors.primary,
                                      fontWeight: FontWeight.w500,
                                    ),
                              ),
                            ],
                          ),
                        ),
                      ];
                    },
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 40),
                      child: Padding(
                        padding: const EdgeInsets.only(
                          left: 12,
                          right: 8,
                          top: 6,
                          bottom: 6,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '模板与偏好',
                              style: theme.textTheme.labelMedium?.copyWith(
                                color: colors.primary,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            const SizedBox(width: 2),
                            Icon(
                              Icons.arrow_drop_down,
                              size: 18,
                              color: colors.primary,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (templates.isNotEmpty)
            Padding(
              key: searchExclusionTemplateStripKey,
              padding: const EdgeInsets.fromLTRB(12, 2, 8, 6),
              child: Row(
                children: [
                  Text(
                    '排除模板',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          for (final template in templates) ...[
                            Padding(
                              padding: const EdgeInsets.only(right: 6),
                              child: Material(
                                key: ValueKey<String>(
                                  'SEARCH_EXCLUSION_TEMPLATE_CHIP_${template.id}',
                                ),
                                color: colors.surface,
                                shape: StadiumBorder(
                                  side: BorderSide(
                                    color: colors.outlineVariant,
                                  ),
                                ),
                                clipBehavior: Clip.antiAlias,
                                child: InkWell(
                                  onTap: () =>
                                      _applyExclusionTemplate(template),
                                  child: ConstrainedBox(
                                    constraints: const BoxConstraints(
                                      minHeight: 34,
                                    ),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                        vertical: 4,
                                      ),
                                      child: Center(
                                        child: Text(
                                          '${template.name} (${template.tags.length})',
                                          style: theme.textTheme.labelSmall
                                              ?.copyWith(
                                                color: colors.onSurfaceVariant,
                                              ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  TextButton(
                    key: searchExclusionManageTemplatesKey,
                    style: TextButton.styleFrom(
                      minimumSize: const Size(44, 36),
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      visualDensity: VisualDensity.compact,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: () =>
                        unawaited(showManageExclusionTemplatesSheet(context)),
                    child: const Text('管理'),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildFilteredStatusStrip(
    BuildContext context, {
    required int hiddenCount,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final label = _showAllExcluded
        ? '已临时显示全部（原隐藏 $hiddenCount 项）'
        : hiddenCount > 0
        ? '已隐藏 $hiddenCount 项'
        : '已更新排除标签';
    return Material(
      key: searchExclusionStatusStripKey,
      color: theme.scaffoldBackgroundColor,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ),
                if (hiddenCount > 0 || _showAllExcluded)
                  TextButton(
                    key: searchExclusionShowAllKey,
                    style: TextButton.styleFrom(
                      minimumSize: const Size(44, 44),
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: _feedExclusionController.toggleShowAllExcluded,
                    child: Text(_showAllExcluded ? '恢复过滤' : '查看全部'),
                  ),
                if (_previousExcludedTags != null)
                  TextButton(
                    key: searchExclusionUndoKey,
                    style: TextButton.styleFrom(
                      minimumSize: const Size(44, 44),
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: _undoExclusionChange,
                    child: const Text('撤销'),
                  ),
                if (hiddenCount > 0 || _showAllExcluded)
                  TextButton(
                    key: feedExclusionPreferencesButtonKey,
                    style: TextButton.styleFrom(
                      minimumSize: const Size(44, 44),
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: () => openReadingPreferencesScreen(context),
                    child: const Text('调整偏好'),
                  ),
              ],
            ),
          ),
          Divider(height: 1, color: theme.dividerColor.withValues(alpha: 0.4)),
        ],
      ),
    );
  }

  Widget _buildDirectJumpBanner(BuildContext context, int aid) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Material(
      key: searchNumericDirectJumpBannerKey,
      color: colors.surfaceContainerLow,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          InkWell(
            onTap: () => _openDirectComic(aid),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                children: [
                  Icon(
                    Icons.open_in_new_rounded,
                    size: 18,
                    color: colors.primary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '直达 WNACG 作品 #$aid',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '直接打开',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: colors.primary,
                    ),
                  ),
                ],
              ),
            ),
          ),
          Divider(height: 1, color: theme.dividerColor.withValues(alpha: 0.4)),
        ],
      ),
    );
  }

  Widget _pager({required bool title}) {
    final query = title ? _titleQuery : _positiveKeyword;
    if (query == null || query.isEmpty) {
      return Center(child: Text(_jmResolving ? '正在查找漫画标题…' : '输入标题即可搜索 WNACG'));
    }
    final generation = _requestGeneration;
    final revision = _titleRevision;
    final sort = _sort;
    final activeHost = _host;
    final sourceKey = title ? 'title' : 'digits';
    final itemFilter = _itemFilterForSource(sourceKey);
    final hasManualFilter = _excludedTags.isNotEmpty && !_showAllExcluded;
    return ComicPager(
      key: ValueKey<String>(
        'search:$title:$query:$sort:$activeHost:$generation:${title ? revision : 0}',
      ),
      controller: title ? _titlePagerController : _digitsPagerController,
      emptyTitle: !title
          ? 'WNACG 暂无匹配结果'
          : _jmQueryMode == _JmQueryMode.author
          ? 'WNACG 暂无作者匹配结果「$query」'
          : 'WNACG 暂无匹配「$query」的结果',
      itemFilter: itemFilter,
      onClearFilter: hasManualFilter ? _clearExcludedTags : null,
      filterEmptyBuilder: itemFilter != null
          ? (BuildContext context, ComicPagerFilterEmptyContext filterContext) {
              if (!hasManualFilter) {
                return FeedExclusionEmptyView(
                  filterContext: filterContext,
                  onShowAll: () =>
                      _feedExclusionController.setShowAllExcluded(true),
                  onOpenPreferences: () =>
                      openReadingPreferencesScreen(context),
                );
              }
              final totalLoadedCount = filterContext.totalLoadedCount;
              final loadedPages = filterContext.loadedPages;
              final maxPage = filterContext.maxPage;
              final hasMorePages = filterContext.hasMorePages;
              return ComicFilterEmptyView(
                filterContext: filterContext,
                titleText: maxPage > 1
                    ? '已加载 $loadedPages / $maxPage 页，共隐藏 $totalLoadedCount 项结果'
                    : '当前页已隐藏 $totalLoadedCount 项结果',
                subtitleText: hasMorePages
                    ? '当前页内容均被排除标签或阅读偏好隐藏，可继续加载下一页或调整过滤条件。'
                    : '已加载全部 $loadedPages / $maxPage 页，所有结果均被排除标签或阅读偏好隐藏，可临时查看全部或清除当前排除标签。',
                onShowAll: () =>
                    _feedExclusionController.setShowAllExcluded(true),
                secondaryActionLabel: '清除排除',
                onSecondaryAction: _clearExcludedTags,
                scrollViewKey: searchExclusionEmptyViewKey,
                errorKey: searchExclusionEmptyErrorKey,
                loadNextButtonKey: searchExclusionEmptyLoadNextKey,
                showAllButtonKey: searchExclusionEmptyShowAllKey,
                secondaryActionButtonKey: searchExclusionEmptyClearKey,
              );
            }
          : null,
      onLoadedItemsChanged: (items) => _feedExclusionController.syncLoadedItems(
        sourceKey,
        items,
        origin: activeHost,
        channelKey: 'search:$sourceKey:$query',
        channelLabel: '搜索:$query',
      ),
      onManualRefresh: _feedExclusionController.resetShowAllExcluded,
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
      enableDiscoveryQuickActions: true,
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
        _buildExclusionFilterAction(),
        IconButton(
          key: searchJmBridgeActionKey,
          tooltip: '禁漫号查找',
          icon: const Icon(Icons.tag_rounded),
          onPressed: () => unawaited(_openJmBridge()),
        ),
      ],
    );
  }

  Widget _buildLandingDirectJumpCard(BuildContext context, int aid) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        key: searchLandingDirectJumpCardKey,
        color: colors.secondaryContainer.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              Icon(
                Icons.menu_book_rounded,
                size: 20,
                color: colors.onSecondaryContainer,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '直达 WNACG 作品',
                      style: theme.textTheme.titleSmall?.copyWith(
                        color: colors.onSecondaryContainer,
                      ),
                    ),
                    Text(
                      '#$aid · 使用当前分流打开详情',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.onSecondaryContainer.withValues(
                          alpha: 0.8,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              FilledButton.tonal(
                key: searchLandingDirectJumpButtonKey,
                style: FilledButton.styleFrom(
                  minimumSize: const Size(0, 40),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                ),
                onPressed: () => _openDirectComic(aid),
                child: const Text('直接打开'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLandingBody(BuildContext context) {
    final theme = Theme.of(context);
    final mutedColor = theme.colorScheme.onSurface.withValues(alpha: 0.65);
    return Column(
      children: [
        if (_excludedTags.isNotEmpty || _showExclusionBar)
          _buildExclusionChipBar(context),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            children: [
              ValueListenableBuilder<TextEditingValue>(
                valueListenable: _textEditController,
                builder: (context, value, _) {
                  final directAid =
                      site.parseWnacgComicId(value.text) ??
                      _parsePositiveComicId(value.text);
                  if (directAid == null) {
                    return const SizedBox.shrink();
                  }
                  return _buildLandingDirectJumpCard(context, directAid);
                },
              ),
              ListTile(
                key: searchLandingPasteActionKey,
                contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                leading: const Icon(Icons.content_paste_rounded),
                title: const Text('粘贴链接或编号'),
                subtitle: const Text('从剪贴板读取 WNACG 链接或作品编号'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => unawaited(_pasteFromClipboard()),
              ),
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
                onTap: () => unawaited(
                  numeric_source.chooseNumericSearchSource(context),
                ),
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
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 16,
                  ),
                  child: Text(
                    '暂无最近搜索',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: mutedColor,
                    ),
                  ),
                )
              else
                for (final item in _searchHistory)
                  ListTile(
                    dense: true,
                    contentPadding: const EdgeInsets.only(left: 8, right: 0),
                    leading: Icon(Icons.history, size: 20, color: mutedColor),
                    title: Text(
                      item,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: IconButton(
                      key: ValueKey<String>('SEARCH_HISTORY_REMOVE_$item'),
                      tooltip: '删除',
                      icon: Icon(Icons.close, size: 18, color: mutedColor),
                      onPressed: () => unawaited(_removeHistoryItem(item)),
                    ),
                    onTap: () => _submitSearch(item),
                  ),
            ],
          ),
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
    final numericDirectId = !_manualBridge
        ? _parsePositiveComicId(_positiveKeyword)
        : null;
    final activeSource = _activeSourceKey(bridge);
    final hiddenCount = _hiddenCountForSource(activeSource);
    final showStatusStrip =
        hiddenCount > 0 || _showAllExcluded || _previousExcludedTags != null;
    final activeController = activeSource == 'title'
        ? _titlePagerController
        : _digitsPagerController;
    return Scaffold(
      appBar: _isSearchingResults
          ? _buildResultsSearchAppBar(context)
          : _buildResultsDefaultAppBar(context),
      floatingActionButton: ComicPagerBackToTopButton(
        controller: activeController,
        buttonKey: searchBackToTopButtonKey,
        tooltip: '回到顶部',
      ),
      body: Column(
        children: [
          if (_excludedTags.isNotEmpty || _showExclusionBar)
            _buildExclusionChipBar(context),
          if (showStatusStrip)
            _buildFilteredStatusStrip(context, hiddenCount: hiddenCount),
          if (numericDirectId != null)
            _buildDirectJumpBanner(context, numericDirectId),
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
                    index: _showTitle && _titleQuery != _positiveKeyword
                        ? 1
                        : 0,
                    children: [
                      _pager(title: false),
                      _titleQuery == _positiveKeyword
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
      await _feedExclusionController.preparePage(
        origin: activeHost,
        scopeKey: source,
        comics: result.comics,
        channelKey: 'search:$source:$query',
        channelLabel: '搜索:$query',
        page: page,
        isStillCurrent: current,
      );
      if (!current()) throw const site.SiteException('搜索已更新，请重试。');
      unawaited(
        _hydrateTagCacheForComics(
          result.comics,
          generation: generation,
          activeHost: activeHost,
        ),
      );
      setState(() {
        if (page == 1 ||
            currentPagerControllerMode == PagerControllerMode.pager) {
          _loadedComicsBySource[source] = List<ComicSimple>.of(result.comics);
        } else {
          final existing = _loadedComicsBySource.putIfAbsent(
            source,
            () => <ComicSimple>[],
          );
          final seenIds = <int>{
            for (final item in existing)
              if (item.id > 0) item.id,
          };
          for (final item in result.comics) {
            if (item.id <= 0 || seenIds.add(item.id)) {
              existing.add(item);
            }
          }
        }
        _invalidateSourceExclusionCache(source);
        if (page == 1) {
          if (title) {
            _titlePageLoading = false;
            _titleResultCount = result.comics.length;
            if (result.comics.isEmpty) {
              _jmBannerExpanded = true;
            }
          } else {
            _digitResultCount = result.comics.length;
            if (_both && _titleQuery == _positiveKeyword) {
              _titleResultCount = result.comics.length;
              if (result.comics.isEmpty) {
                _jmBannerExpanded = true;
              }
            }
            if (_both && result.comics.isEmpty && !_sourceChosen)
              _showTitle = true;
          }
        }
      });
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
