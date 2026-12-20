import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_search_bar/flutter_search_bar.dart' as sb;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/lab/discover/creator_watch.dart';

import 'package:wnacg/basic/entities.dart';
import 'components/comic_pager.dart';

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

  const SearchScreen({
    required this.keyword,
    this.initialSort = site.searchSortCreateTimeDesc,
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
  int _requestGeneration = 0;
  final Map<int, String> _pageCursors = <int, String>{};

  @override
  void initState() {
    super.initState();
    _host = _readCurrentHost();
    host_config.hostEvent.subscribe(_onHostChanged);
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
    _requestGeneration++;
    _pageCursors.clear();
    if (!mounted) {
      _host = nextHost;
      return;
    }
    setState(() {
      _host = nextHost;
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
          _requestGeneration++;
          _pageCursors.clear();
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
    _textEditController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final generation = _requestGeneration;
    final sort = _sort;
    final activeHost = _host;
    return Scaffold(
      appBar: _searchBar.build(context),
      body: ComicPager(
        key: ValueKey<String>(
          'search:${widget.keyword}:$sort:$activeHost:$generation',
        ),
        onPage: (page) => _fetch(
          page,
          generation: generation,
          sort: sort,
          activeHost: activeHost,
        ),
        showViewedMark: true,
      ),
    );
  }

  Future<FetchComicResult> _fetch(
    int page, {
    required int generation,
    required String sort,
    required String activeHost,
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
      widget.keyword,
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
    unawaited(observeLoadedCreatorPage(result.page.comics).catchError((Object _) {}));
    return result.page;
  }
}
