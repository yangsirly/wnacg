import 'dart:async';

import 'package:flutter/foundation.dart'
    show ValueListenable, visibleForTesting;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/downloads.dart' as downloads;
import 'package:wnacg/backend/favorite_membership.dart' as fm;
import 'package:wnacg/basic/commons.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/feed_network.dart';
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/configs/login_state.dart';
import 'package:wnacg/configs/themes.dart' show appShouldReduceMotion;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/recommend/recommend_screen.dart';
import 'package:wnacg/lab/share/reading_list_codec.dart';
import 'package:wnacg/lab/share/reading_lists_screen.dart' show copyReadingList;
import 'package:wnacg/lab/share/shelf_lists.dart';
import 'package:wnacg/screens/comic_histories_screen.dart';
import 'package:wnacg/screens/downloads_screen.dart';
import 'components/batch_download_helper.dart';
import 'components/comic_list.dart';
import 'components/comic_pager.dart';
import 'components/favorite_folder_picker.dart';
import 'components/feed_prefetch_controller.dart' show FeedVisibilityScope;
import 'components/main_tab_header.dart';

const Key favouriteGuestLoginPromptKey = Key('FAVOURITE_GUEST_LOGIN_PROMPT');
const Key favouriteLoginButtonKey = Key('FAVOURITE_LOGIN_BUTTON');
const Key favouriteSwitchMirrorButtonKey = Key(
  'FAVOURITE_SWITCH_MIRROR_BUTTON',
);
// Kept for test symbol compatibility; no standalone widget is mounted.
const Key favouriteLaterEntryKey = Key('FAVOURITE_LATER_ENTRY');
// Kept for test symbol compatibility; no standalone widget is mounted.
const Key favouriteLocalShelfEntryKey = Key('FAVOURITE_LOCAL_SHELF_ENTRY');
const Key favouriteLocalReadingListsEntryKey = Key(
  'FAVOURITE_LOCAL_READING_LISTS_ENTRY',
);
const Key favouriteHistoryEntryKey = Key('FAVOURITE_HISTORY_ENTRY');
const Key favouriteDownloadsEntryKey = Key('FAVOURITE_DOWNLOADS_ENTRY');
const Key favouriteRecommendEntryKey = Key('FAVOURITE_RECOMMEND_ENTRY');
const Key favouritePartitionSelectorKey = Key('FAVOURITE_PARTITION_SELECTOR');
const Key favouriteShareMenuButtonKey = Key('FAVOURITE_SHARE_MENU_BUTTON');
const Key favouriteCopyShareMenuKey = Key('FAVOURITE_COPY_SHARE_MENU');
const Key favouriteDownloadLoadedMenuKey = Key(
  'FAVOURITE_DOWNLOAD_LOADED_MENU',
);
// Kept for test symbol compatibility; import entry moved to 我的清单.
const Key favouriteReadingListsMenuKey = Key('FAVOURITE_READING_LISTS_MENU');
// Kept for test symbol compatibility; unified into favouritePartitionSelectorKey.
const Key favouritePartitionManageButtonKey = Key(
  'FAVOURITE_PARTITION_MANAGE_BUTTON',
);
// Kept for test symbol compatibility; unified into favouriteManageRetryButtonKey.
const Key favouritePartitionRetryButtonKey = Key(
  'FAVOURITE_PARTITION_RETRY_BUTTON',
);
const Key favouriteManageRetryButtonKey = Key('FAVOURITE_MANAGE_RETRY_BUTTON');
const Key favouriteManageWriteProgressKey = Key(
  'FAVOURITE_MANAGE_WRITE_PROGRESS',
);
const Key favouriteFilterInputKey = Key('FAVOURITE_FILTER_INPUT');
const Key favouriteFilterClearButtonKey = Key('FAVOURITE_FILTER_CLEAR_BUTTON');
const Key favouriteFilterAllChipKey = Key('FAVOURITE_FILTER_ALL_CHIP');
const Key favouriteFilterDownloadedChipKey = Key(
  'FAVOURITE_FILTER_DOWNLOADED_CHIP',
);

enum _FavouriteShareAction { copyLoaded, downloadLoaded }

class _PagerLists {
  final List<ComicSimple> data;
  final List<ComicSimple>? selected;

  const _PagerLists(this.data, this.selected);
}

class _FavouriteShareCapture {
  final List<SharedWork> works;
  final bool selecting;
  final List<ComicSimple> data;
  final List<ComicSimple>? selected;
  final String originHost;
  final int sessionVersion;
  final account.AccountSessionToken? sessionToken;
  final int partitionScope;
  final int partitionId;
  final int pagerGeneration;

  const _FavouriteShareCapture({
    required this.works,
    required this.selecting,
    required this.data,
    required this.selected,
    required this.originHost,
    required this.sessionVersion,
    required this.sessionToken,
    required this.partitionScope,
    required this.partitionId,
    required this.pagerGeneration,
  });
}

class _FavouriteSessionSnapshot {
  final int scope;
  final int pagerGeneration;
  final String originHost;
  final int sessionVersion;
  final account.AccountSessionToken? sessionToken;
  final int partitionId;

  const _FavouriteSessionSnapshot({
    required this.scope,
    required this.pagerGeneration,
    required this.originHost,
    required this.sessionVersion,
    required this.sessionToken,
    required this.partitionId,
  });
}

class _FavouriteSessionPageReader {
  final _FavouriteSessionSnapshot session;
  final Future<FetchComicResult> Function(int page) readPage;
  bool hasLoadedPage = false;
  Future<void>? pendingBaseInit;

  _FavouriteSessionPageReader({required this.session, required this.readPage});
}

bool _isSessionTokenCurrent(account.AccountSessionToken? token) {
  return token != null && account.isCurrentSession(token);
}

String _partitionLoadErrorText(Object? error) {
  if (error is account.AccountException) {
    if (error is account.AccountStorageException) {
      return error.message;
    }
    if (error.kind == account.AccountErrorKind.noLogin) {
      return '登录态已失效，请重新登录';
    }
    if (error.stage == account.AccountFailureStage.challengeOrBlocked) {
      return '站点返回验证拦截，请稍后重试';
    }
    if (error.kind == account.AccountErrorKind.crossOriginBlocked) {
      return '检测到跨站跳转并已拦截，请检查分流后重试';
    }
  }
  return '加载收藏夹失败，可稍后重试';
}

String _partitionMutationErrorText(String action, Object error) {
  if (error is account.AccountException) {
    if (error is account.AccountStorageException) {
      return error.message;
    }
    if (error.kind == account.AccountErrorKind.noLogin) {
      return '登录态已失效，请重新登录';
    }
    if (error.stage == account.AccountFailureStage.challengeOrBlocked) {
      return '站点返回验证拦截，请稍后重试';
    }
    if (error.kind == account.AccountErrorKind.crossOriginBlocked) {
      return '检测到跨站跳转并已拦截，请检查分流后重试';
    }
  }
  return '$action失败，请稍后重试';
}

const Key favouriteBackToTopButtonKey = Key('FAVOURITE_BACK_TO_TOP_BUTTON');

class FavouriteScreen extends StatefulWidget {
  final bool inMainTab;
  final ValueListenable<int>? reselectListenable;
  final BatchDownloadStatusLookup? batchDownloadStatusLookupForTest;
  final BatchDownloadPusher? batchDownloadPusherForTest;
  final FeedNetworkPolicy? networkPolicyForTest;

  const FavouriteScreen({
    this.inMainTab = false,
    this.reselectListenable,
    @visibleForTesting this.batchDownloadStatusLookupForTest,
    @visibleForTesting this.batchDownloadPusherForTest,
    @visibleForTesting this.networkPolicyForTest,
    super.key,
  });

  @override
  State<StatefulWidget> createState() => _FavouriteScreenState();
}

class _FavouriteScreenState extends State<FavouriteScreen>
    with AutomaticKeepAliveClientMixin, RouteAware, WidgetsBindingObserver {
  @override
  bool get wantKeepAlive => true;

  final List<FavoritesPartitionDto> _partitions = [];
  final ComicPagerController _pagerController = ComicPagerController();
  final TextEditingController _filterController = TextEditingController();
  String _filterQuery = '';
  bool _filterDownloadedOnly = false;
  Set<int> _downloadedIds = <int>{};
  String? _cachedFilterQuery;
  bool? _cachedFilterDownloadedOnly;
  Set<int>? _cachedFilterDownloadedIds;
  ContentConvertMode? _cachedFilterConvertMode;
  bool Function(ComicSimple item)? _cachedLocalItemFilter;
  final Map<String, String> _convertedTitleCache = <String, String>{};
  ContentConvertMode? _convertedTitleCacheMode;
  final Set<int> _loadedComicIds = <int>{};
  int _localStatusLoadSeq = 0;
  int _partitionId = 0;
  int _pagerGeneration = 0;
  Key _pagerKey = UniqueKey();
  late _FavouriteSessionSnapshot _pagerSession;
  _FavouriteSessionPageReader? _pageReader;
  late LoginState _observedLoginState;
  late String _observedHost;
  late int _observedSessionVersion;
  account.AccountSessionToken? _observedSessionToken;
  int? _sessionSyncRequestedVersion;
  account.AccountSessionToken? _sessionSyncRequestedToken;
  int _partitionLoadSeq = 0;
  int _partitionScope = 0;
  Future<void>? _partitionRefresh;
  bool _partitionsLoaded = false;
  bool _partitionsLoadFailed = false;
  Object? _partitionsLoadError;
  ModalRoute<void>? _subscribedRoute;
  bool _tabActive = true;
  bool _routeCovered = false;
  int _observedFavoritesRevision = 0;
  bool _suppressOwnMembershipNotification = false;
  bool _pendingMembershipRefresh = false;
  bool _membershipRefreshScheduled = false;
  int _activeDeleteCount = 0;
  _FavouriteShareCapture? _shareCapture;

  bool get _isShelfVisible => _tabActive && !_routeCovered;

  _FavouriteSessionSnapshot _capturePagerSession() {
    return _FavouriteSessionSnapshot(
      scope: _partitionScope,
      pagerGeneration: _pagerGeneration,
      originHost: _observedHost,
      sessionVersion: _observedSessionVersion,
      sessionToken: _observedSessionToken,
      partitionId: _partitionId,
    );
  }

  void _resetPager() {
    _shareCapture = null;
    _pageReader = null;
    _pagerGeneration++;
    _pagerKey = UniqueKey();
    _pagerSession = _capturePagerSession();
    _loadedComicIds.clear();
    _downloadedIds = <int>{};
    _localStatusLoadSeq++;
    _pendingMembershipRefresh = false;
    _observedFavoritesRevision = fm.favorites.revision;
  }

  void _clearPageReaderIfMatches(_FavouriteSessionPageReader? entry) {
    if (entry != null && identical(_pageReader, entry)) {
      _pageReader = null;
    }
  }

  _FavouriteSessionPageReader _createPageReader(
    _FavouriteSessionSnapshot session,
  ) {
    return _FavouriteSessionPageReader(
      session: session,
      readPage: account.favoritePageReader(
        host: session.originHost,
        partitionId: session.partitionId,
        expectedSession: session.sessionToken,
        cancelled: () => !_isSessionSnapshotCurrent(session),
      ),
    );
  }

  bool _isSessionSnapshotCurrent(_FavouriteSessionSnapshot snapshot) {
    return mounted &&
        snapshot.scope == _partitionScope &&
        snapshot.pagerGeneration == _pagerGeneration &&
        host == snapshot.originHost &&
        loginState == LoginState.success &&
        loginSessionVersion == snapshot.sessionVersion &&
        loginSessionToken == snapshot.sessionToken &&
        _isSessionTokenCurrent(snapshot.sessionToken);
  }

  void _triggerSessionRefreshOnce({
    required String expectedHost,
    required int expectedVersion,
    required account.AccountSessionToken? expectedToken,
  }) {
    if (!mounted ||
        expectedToken == null ||
        host != expectedHost ||
        loginState != LoginState.success ||
        loginSessionVersion != expectedVersion ||
        loginSessionToken != expectedToken ||
        account.isCurrentSession(expectedToken)) {
      return;
    }
    if (_sessionSyncRequestedVersion == expectedVersion &&
        _sessionSyncRequestedToken == expectedToken) {
      return;
    }
    _sessionSyncRequestedVersion = expectedVersion;
    _sessionSyncRequestedToken = expectedToken;
    unawaited(reloadLogin());
  }

  @override
  void initState() {
    super.initState();
    _observedLoginState = loginState;
    _observedHost = host;
    _observedSessionVersion = loginSessionVersion;
    _observedSessionToken = loginSessionToken;
    _observedFavoritesRevision = fm.favorites.revision;
    _pagerSession = _capturePagerSession();
    loginEvent.addListener(_onAuthOrHostChanged);
    hostEvent.addListener(_onAuthOrHostChanged);
    widget.reselectListenable?.addListener(_onTabReselected);
    fm.favorites.addListener(_onFavoritesMembershipChanged);
    WidgetsBinding.instance.addObserver(this);
    downloads.downloadBusy.addListener(_onDownloadBusyChanged);
    unawaited(_refreshLocalStatuses());
    if (_observedLoginState == LoginState.success) {
      unawaited(_refreshPartitions());
    }
  }

  @override
  void didUpdateWidget(covariant FavouriteScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.reselectListenable != widget.reselectListenable) {
      oldWidget.reselectListenable?.removeListener(_onTabReselected);
      widget.reselectListenable?.addListener(_onTabReselected);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route != null && !identical(route, _subscribedRoute)) {
      if (_subscribedRoute != null) {
        routeObserver.unsubscribe(this);
      }
      routeObserver.subscribe(this, route);
      _subscribedRoute = route;
    }
    final nextTabActive = FeedVisibilityScope.isActiveOf(context);
    if (_tabActive != nextTabActive) {
      _tabActive = nextTabActive;
      if (_isShelfVisible) {
        unawaited(_refreshLocalStatuses());
      }
      if (_isShelfVisible && _pendingMembershipRefresh) {
        _scheduleMembershipRefreshIfReady();
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_refreshLocalStatuses());
    }
  }

  @override
  void didPushNext() {
    _routeCovered = true;
  }

  @override
  void didPopNext() {
    if (!_routeCovered) {
      return;
    }
    _routeCovered = false;
    unawaited(_refreshLocalStatuses());
    if (_isShelfVisible && _pendingMembershipRefresh) {
      _scheduleMembershipRefreshIfReady();
    }
  }

  @override
  void dispose() {
    _pageReader = null;
    _partitionLoadSeq++;
    _localStatusLoadSeq++;
    widget.reselectListenable?.removeListener(_onTabReselected);
    downloads.downloadBusy.removeListener(_onDownloadBusyChanged);
    WidgetsBinding.instance.removeObserver(this);
    fm.favorites.removeListener(_onFavoritesMembershipChanged);
    loginEvent.removeListener(_onAuthOrHostChanged);
    hostEvent.removeListener(_onAuthOrHostChanged);
    if (_subscribedRoute != null) {
      routeObserver.unsubscribe(this);
      _subscribedRoute = null;
    }
    _filterController.dispose();
    _pagerController.dispose();
    super.dispose();
  }

  void _onTabReselected() {
    if (!mounted || loginState != LoginState.success) {
      return;
    }
    unawaited(
      _pagerController.restorePosition(
        const ComicPagerRestoreTarget(page: 1),
        reduceMotion: appShouldReduceMotion(context),
      ),
    );
  }

  void _onDownloadBusyChanged() {
    unawaited(_refreshLocalStatuses());
  }

  Future<void> _refreshLocalStatuses() async {
    final seq = ++_localStatusLoadSeq;
    final trackedIds = Set<int>.of(_loadedComicIds);
    if (trackedIds.isEmpty) {
      if (mounted && _downloadedIds.isNotEmpty) {
        setState(() {
          _downloadedIds = <int>{};
        });
      }
      return;
    }
    try {
      final downloaded = await Zone.root.run(
        () => methods
            .completedDownloadIds(ids: trackedIds)
            .catchError((_) => <int>{}),
      );
      if (!mounted || seq != _localStatusLoadSeq) {
        return;
      }
      final nextDownloaded = <int>{
        for (final id in _downloadedIds)
          if (!trackedIds.contains(id) && _loadedComicIds.contains(id)) id,
        ...downloaded,
      };
      final downloadedChanged =
          nextDownloaded.length != _downloadedIds.length ||
          !_downloadedIds.containsAll(nextDownloaded);
      if (downloadedChanged) {
        setState(() {
          _downloadedIds = nextDownloaded;
        });
      }
    } catch (_) {}
  }

  Future<void> _mergeLoadedPageDownloadStatuses(
    Set<int> pageIds,
    _FavouriteSessionSnapshot session,
  ) async {
    if (pageIds.isEmpty) return;
    try {
      final matched = await Zone.root.run(
        () => methods
            .completedDownloadIds(ids: pageIds)
            .catchError((_) => <int>{}),
      );
      if (!mounted || !_isSessionSnapshotCurrent(session) || matched.isEmpty) {
        return;
      }
      if (!_downloadedIds.containsAll(matched)) {
        setState(() {
          _downloadedIds = <int>{..._downloadedIds, ...matched};
        });
      }
    } catch (_) {}
  }

  bool get _hasActiveStatusFilter => _filterDownloadedOnly;

  void _clearLocalFilterState() {
    if (_filterQuery.isNotEmpty || _filterController.text.isNotEmpty) {
      _filterController.clear();
      _filterQuery = '';
    }
    _filterDownloadedOnly = false;
  }

  void _clearFilterAndRebuild() {
    if (_filterQuery.isEmpty &&
        _filterController.text.isEmpty &&
        !_hasActiveStatusFilter) {
      return;
    }
    setState(() {
      _clearLocalFilterState();
    });
  }

  bool Function(ComicSimple item)? _buildLocalItemFilter() {
    final convertMode = currentContentConvertMode;
    if (_cachedFilterQuery == _filterQuery &&
        _cachedFilterDownloadedOnly == _filterDownloadedOnly &&
        identical(_cachedFilterDownloadedIds, _downloadedIds) &&
        _cachedFilterConvertMode == convertMode) {
      return _cachedLocalItemFilter;
    }
    _cachedFilterQuery = _filterQuery;
    _cachedFilterDownloadedOnly = _filterDownloadedOnly;
    _cachedFilterDownloadedIds = _downloadedIds;
    _cachedFilterConvertMode = convertMode;

    if (_convertedTitleCacheMode != convertMode) {
      _convertedTitleCache.clear();
      _convertedTitleCacheMode = convertMode;
    }

    final normalizedQuery = _filterQuery.trim().toLowerCase();
    final hasTextFilter = normalizedQuery.isNotEmpty;
    final filterDownloadedOnly = _filterDownloadedOnly;
    if (!hasTextFilter && !filterDownloadedOnly) {
      _cachedLocalItemFilter = null;
      return null;
    }
    final convertedQuery = hasTextFilter
        ? ccConvert(normalizedQuery).toLowerCase()
        : '';
    final downloadedIds = _downloadedIds;
    final titleCache = _convertedTitleCache;
    _cachedLocalItemFilter = (ComicSimple item) {
      if (filterDownloadedOnly && !downloadedIds.contains(item.id)) {
        return false;
      }
      if (!hasTextFilter) {
        return true;
      }
      final rawTitle = item.title.toLowerCase();
      if (rawTitle.contains(normalizedQuery) ||
          rawTitle.contains(convertedQuery)) {
        return true;
      }
      final convertedTitle = titleCache.putIfAbsent(
        item.title,
        () => ccConvert(item.title).toLowerCase(),
      );
      return convertedTitle.contains(normalizedQuery) ||
          convertedTitle.contains(convertedQuery);
    };
    return _cachedLocalItemFilter;
  }

  void _onFavoritesMembershipChanged() {
    final nextRevision = fm.favorites.revision;
    if (_suppressOwnMembershipNotification) {
      _observedFavoritesRevision = nextRevision;
      return;
    }
    if (nextRevision == _observedFavoritesRevision) {
      return;
    }
    _observedFavoritesRevision = nextRevision;
    if (!mounted ||
        loginState != LoginState.success ||
        !_isSessionTokenCurrent(_observedSessionToken)) {
      return;
    }
    _pendingMembershipRefresh = true;
    _scheduleMembershipRefreshIfReady();
  }

  void _scheduleMembershipRefreshIfReady() {
    if (!mounted ||
        !_pendingMembershipRefresh ||
        _membershipRefreshScheduled ||
        !_isShelfVisible ||
        _activeDeleteCount > 0 ||
        loginState != LoginState.success ||
        !_isSessionTokenCurrent(_observedSessionToken)) {
      return;
    }
    _membershipRefreshScheduled = true;
    scheduleMicrotask(() {
      _membershipRefreshScheduled = false;
      if (!mounted ||
          !_pendingMembershipRefresh ||
          !_isShelfVisible ||
          _activeDeleteCount > 0 ||
          loginState != LoginState.success ||
          !_isSessionTokenCurrent(_observedSessionToken)) {
        return;
      }
      _pendingMembershipRefresh = false;
      unawaited(_pagerController.refreshFirstPage(silent: true));
    });
  }

  void _recordOwnFavoriteRemoval(
    account.AccountSessionToken token,
    int comicId,
  ) {
    _suppressOwnMembershipNotification = true;
    try {
      fm.favorites.removed(token, comicId);
      _observedFavoritesRevision = fm.favorites.revision;
    } finally {
      _suppressOwnMembershipNotification = false;
    }
  }

  void _onAuthOrHostChanged() {
    if (!mounted) {
      return;
    }
    final nextState = loginState;
    final nextHost = host;
    final nextVersion = loginSessionVersion;
    final nextToken = loginSessionToken;
    final hostChanged = nextHost != _observedHost;
    final stateChanged = nextState != _observedLoginState;
    final sessionChanged =
        nextVersion != _observedSessionVersion ||
        nextToken != _observedSessionToken ||
        (_observedSessionToken != null &&
            !account.isCurrentSession(_observedSessionToken!));
    if (!hostChanged && !stateChanged && !sessionChanged) {
      return;
    }
    _observedHost = nextHost;
    _observedLoginState = nextState;
    _shareCapture = null;
    _observedSessionVersion = nextVersion;
    _observedSessionToken = nextToken;
    _sessionSyncRequestedVersion = null;
    _sessionSyncRequestedToken = null;
    _partitionScope++;
    _partitionLoadSeq++;
    _partitionRefresh = null;
    _partitionsLoaded = false;
    _partitionsLoadFailed = false;
    _partitionsLoadError = null;
    _pendingMembershipRefresh = false;
    _observedFavoritesRevision = fm.favorites.revision;
    _clearLocalFilterState();

    if (nextState == LoginState.success) {
      if (hostChanged || sessionChanged) {
        _partitions.clear();
        _partitionId = 0;
      }
      _resetPager();
      setState(() {});
      unawaited(_refreshPartitions());
      return;
    }

    _partitions.clear();
    _partitionId = 0;
    _resetPager();
    setState(() {});
  }

  String get _screenLabel => widget.inMainTab ? "我的书架" : "收藏";

  String get _currentPartitionName {
    if (_partitionId == 0) {
      return "全部";
    }
    for (final p in _partitions) {
      if (p.id == _partitionId) {
        return p.name;
      }
    }
    return "全部";
  }

  Future<void> _refreshPartitions({bool force = false}) {
    if (loginState != LoginState.success) return Future<void>.value();
    final current = _partitionRefresh;
    if (!force && current != null) return current;
    final request = _loadPartitions(++_partitionLoadSeq);
    _partitionRefresh = request;
    return request.whenComplete(() {
      if (identical(_partitionRefresh, request)) _partitionRefresh = null;
    });
  }

  void _applyLoadedPartitions(List<FavoritesPartitionDto> loaded) {
    _partitions
      ..clear()
      ..addAll(loaded);
    _partitionsLoaded = true;
    _partitionsLoadFailed = false;
    _partitionsLoadError = null;
    if (_partitionId != 0 && !_partitions.any((e) => e.id == _partitionId)) {
      _partitionId = 0;
      _clearLocalFilterState();
      _resetPager();
    }
    setState(() {});
  }

  Future<void> _loadPartitions(int seq) async {
    final requestHost = host;
    final requestVersion = loginSessionVersion;
    final requestToken = loginSessionToken;
    if (loginState != LoginState.success ||
        !_isSessionTokenCurrent(requestToken)) {
      _triggerSessionRefreshOnce(
        expectedHost: requestHost,
        expectedVersion: requestVersion,
        expectedToken: requestToken,
      );
      return;
    }
    try {
      final res = await account.favoriteFoldersForSelection(
        host: requestHost,
        expectedSession: requestToken,
      );
      if (!mounted ||
          seq != _partitionLoadSeq ||
          host != requestHost ||
          loginState != LoginState.success ||
          loginSessionVersion != requestVersion ||
          loginSessionToken != requestToken ||
          !_isSessionTokenCurrent(requestToken)) {
        _triggerSessionRefreshOnce(
          expectedHost: requestHost,
          expectedVersion: requestVersion,
          expectedToken: requestToken,
        );
        return;
      }
      _applyLoadedPartitions(res.partitionList);
    } on account.AccountSessionChangedException {
      _triggerSessionRefreshOnce(
        expectedHost: requestHost,
        expectedVersion: requestVersion,
        expectedToken: requestToken,
      );
      return;
    } catch (e) {
      if (!mounted ||
          seq != _partitionLoadSeq ||
          host != requestHost ||
          loginState != LoginState.success ||
          loginSessionVersion != requestVersion ||
          loginSessionToken != requestToken ||
          !_isSessionTokenCurrent(requestToken)) {
        _triggerSessionRefreshOnce(
          expectedHost: requestHost,
          expectedVersion: requestVersion,
          expectedToken: requestToken,
        );
        return;
      }
      _partitionsLoadFailed = true;
      _partitionsLoadError = e;
      // 不打断收藏列表展示（仍可用“全部”）
      debugPrint("Failed to load favorites partitions: ${e.runtimeType}");
      setState(() {});
    }
  }

  Future<void> _openPartitionPanel() async {
    if (loginState != LoginState.success) {
      await loginDialog(context);
      return;
    }
    final scope = _partitionScope;
    final expectedHost = host;
    final expectedVersion = loginSessionVersion;
    final expectedToken = loginSessionToken;
    if (!_isSessionTokenCurrent(expectedToken)) {
      _triggerSessionRefreshOnce(
        expectedHost: expectedHost,
        expectedVersion: expectedVersion,
        expectedToken: expectedToken,
      );
      return;
    }
    bool isManageScopeCurrent() =>
        mounted &&
        scope == _partitionScope &&
        host == expectedHost &&
        loginState == LoginState.success &&
        loginSessionVersion == expectedVersion &&
        loginSessionToken == expectedToken &&
        _isSessionTokenCurrent(expectedToken);
    final reduceMotion =
        MediaQuery.disableAnimationsOf(context) ||
        MediaQuery.accessibleNavigationOf(context);
    var sheetClosed = false;
    var needsRefresh = false;
    final selectedId = await showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      sheetAnimationStyle: reduceMotion ? AnimationStyle.noAnimation : null,
      builder: (context) => _FavoritesPartitionManageSheet(
        currentPartitionId: _partitionId,
        originHost: expectedHost,
        sessionVersion: expectedVersion,
        sessionToken: expectedToken!,
        initialPartitions: List<FavoritesPartitionDto>.unmodifiable(
          _partitions,
        ),
        initialLoaded: _partitionsLoaded,
        initialLoadFailed: _partitionsLoadFailed,
        initialLoadError: _partitionsLoadError,
        inFlightRefresh: _partitionRefresh,
        readParentPartitions: () =>
            List<FavoritesPartitionDto>.unmodifiable(_partitions),
        readParentLoaded: () => _partitionsLoaded,
        readParentLoadFailed: () => _partitionsLoadFailed,
        readParentLoadError: () => _partitionsLoadError,
        onSessionChanged: () => _triggerSessionRefreshOnce(
          expectedHost: expectedHost,
          expectedVersion: expectedVersion,
          expectedToken: expectedToken,
        ),
        onPartitionsSynced: (loaded) {
          if (!isManageScopeCurrent()) {
            return;
          }
          needsRefresh = false;
          _applyLoadedPartitions(loaded);
        },
        onMutationSucceeded: () {
          if (!isManageScopeCurrent()) {
            return;
          }
          if (sheetClosed) {
            unawaited(_refreshPartitions(force: true));
          } else {
            needsRefresh = true;
          }
        },
      ),
    );
    sheetClosed = true;
    if (!isManageScopeCurrent()) {
      _triggerSessionRefreshOnce(
        expectedHost: expectedHost,
        expectedVersion: expectedVersion,
        expectedToken: expectedToken,
      );
      return;
    }
    if (needsRefresh) {
      await _refreshPartitions(force: true);
      if (!isManageScopeCurrent()) {
        _triggerSessionRefreshOnce(
          expectedHost: expectedHost,
          expectedVersion: expectedVersion,
          expectedToken: expectedToken,
        );
        return;
      }
    }
    if (selectedId != null &&
        (selectedId == 0 || _partitions.any((item) => item.id == selectedId)) &&
        selectedId != _partitionId) {
      setState(() {
        _partitionId = selectedId;
        _clearLocalFilterState();
        _resetPager();
      });
    }
  }

  _PagerLists? _readPagerLists() {
    ComicList? found;
    void visit(Element element) {
      if (found != null) return;
      final widget = element.widget;
      if (widget is ComicList) {
        found = widget;
        return;
      }
      element.visitChildren(visit);
    }

    final root = context;
    if (root is Element) {
      root.visitChildren(visit);
    }
    final list = found;
    if (list == null) {
      return null;
    }
    return _PagerLists(list.data, list.selected);
  }

  List<SharedWork> _shareWorksFromPager(_PagerLists pager) {
    final selected = pager.selected;
    final works = <SharedWork>[];
    for (final item in pager.data) {
      if (selected != null && !selected.contains(item)) {
        continue;
      }
      if (item.id <= 0 || item.title.trim().isEmpty) {
        continue;
      }
      works.add(SharedWork(id: item.id, title: item.title));
    }
    return List<SharedWork>.unmodifiable(works);
  }

  void _captureShareSnapshot() {
    if (!mounted ||
        loginState != LoginState.success ||
        !_isSessionTokenCurrent(loginSessionToken)) {
      _shareCapture = null;
      return;
    }
    final pager = _readPagerLists();
    if (pager == null) {
      _shareCapture = null;
      return;
    }
    _shareCapture = _FavouriteShareCapture(
      works: _shareWorksFromPager(pager),
      selecting: pager.selected != null,
      data: pager.data,
      selected: pager.selected,
      originHost: host,
      sessionVersion: loginSessionVersion,
      sessionToken: loginSessionToken,
      partitionScope: _partitionScope,
      partitionId: _partitionId,
      pagerGeneration: _pagerGeneration,
    );
  }

  bool _isShareCaptureCurrent(_FavouriteShareCapture capture) {
    if (!mounted ||
        loginState != LoginState.success ||
        host != capture.originHost ||
        loginSessionVersion != capture.sessionVersion ||
        loginSessionToken != capture.sessionToken ||
        !_isSessionTokenCurrent(capture.sessionToken) ||
        _partitionScope != capture.partitionScope ||
        _partitionId != capture.partitionId ||
        _pagerGeneration != capture.pagerGeneration) {
      return false;
    }
    final pager = _readPagerLists();
    if (pager == null ||
        !identical(pager.data, capture.data) ||
        !identical(pager.selected, capture.selected)) {
      return false;
    }
    final current = _shareWorksFromPager(pager);
    if (current.length != capture.works.length) {
      return false;
    }
    for (var i = 0; i < current.length; i++) {
      if (current[i].id != capture.works[i].id ||
          current[i].title != capture.works[i].title) {
        return false;
      }
    }
    return true;
  }

  Future<void> _copyShareCapture(_FavouriteShareCapture? capture) async {
    if (capture == null || capture.works.isEmpty) {
      return;
    }
    if (!_isShareCaptureCurrent(capture)) {
      _showCopyStaleFeedback();
      return;
    }
    await copyReadingList(context, capture.works);
  }

  Future<void> _downloadShareCapture(_FavouriteShareCapture? capture) async {
    if (capture == null || capture.works.isEmpty) {
      return;
    }
    if (!_isShareCaptureCurrent(capture)) {
      _showCopyStaleFeedback();
      return;
    }
    final comics = capture.selecting
        ? (capture.selected ?? const <ComicSimple>[])
        : capture.data;
    if (comics.isEmpty) {
      return;
    }
    await confirmAndEnqueueBatchDownload(
      context,
      comics: comics,
      sourceLabel: _currentPartitionName,
      statusLookupForTest: widget.batchDownloadStatusLookupForTest,
      pushToDownloadsForTest: widget.batchDownloadPusherForTest,
      networkPolicyForTest: widget.networkPolicyForTest,
    );
  }

  void _showCopyStaleFeedback() {
    if (!mounted) {
      return;
    }
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null || !messenger.mounted) {
      return;
    }
    messenger
      ..clearSnackBars()
      ..removeCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(
          content: Text('列表或登录状态已变化，请重新打开菜单重试'),
          duration: Duration(seconds: 2),
          persist: false,
        ),
      );
  }

  bool _stackAppBarTitle(BuildContext context) =>
      MediaQuery.sizeOf(context).width < 360 ||
      MediaQuery.textScalerOf(context).scale(18) > 18 * 1.3;

  Widget _buildAppBarTitle(BuildContext context, bool isLoggedIn) {
    final title = Text(_screenLabel, maxLines: 1, softWrap: false);
    if (!isLoggedIn) return title;
    // Keep the full screen title and the only folder trigger in the top bar.
    // A taller, stacked toolbar leaves room for large text on narrow screens.
    if (_stackAppBarTitle(context)) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          title,
          const SizedBox(height: 4),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: _buildPartitionDropdown(context),
          ),
        ],
      );
    }
    return Row(
      children: [
        title,
        const SizedBox(width: 8),
        Flexible(child: _buildPartitionDropdown(context)),
      ],
    );
  }

  Widget _buildPartitionDropdown(BuildContext context) {
    final theme = Theme.of(context);
    final folderLabel = ccConvert(_currentPartitionName);
    final semanticsLabel = '切换或管理收藏夹：$folderLabel';
    return Semantics(
      container: true,
      button: true,
      label: semanticsLabel,
      onTap: _openPartitionPanel,
      child: Tooltip(
        message: semanticsLabel,
        excludeFromSemantics: true,
        child: Material(
          color: theme.colorScheme.surfaceContainerHighest.withValues(
            alpha: 0.65,
          ),
          shape: StadiumBorder(
            side: BorderSide(
              color: theme.colorScheme.outlineVariant.withValues(alpha: 0.7),
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: favouritePartitionSelectorKey,
            onTap: _openPartitionPanel,
            excludeFromSemantics: true,
            child: ExcludeSemantics(
              child: Container(
                constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: CcText(
                        _currentPartitionName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelLarge?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(width: 2),
                    const Icon(Icons.arrow_drop_down, size: 18),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final isLoggedIn = loginState == LoginState.success;
    final theme = Theme.of(context);
    final titleStyle = mainTabTitleTextStyle(context);
    final scaler = MediaQuery.textScalerOf(context);
    final titleHeight = scaler.scale(titleStyle.fontSize!) * 1.2;
    final folderHeight =
        scaler.scale(theme.textTheme.labelLarge?.fontSize ?? 14) * 1.5 + 8;
    final dropdownHeight = folderHeight < 48 ? 48.0 : folderHeight;
    final stacked = isLoggedIn && _stackAppBarTitle(context);
    final toolbarHeight = stacked
        ? titleHeight + 4 + dropdownHeight + 16
        : (titleHeight + 16).clamp(kToolbarHeight, double.infinity).toDouble();
    return Scaffold(
      // The shared header caps its height at one line; this screen also needs
      // room for its folder control without shrinking the user's text scale.
      appBar: AppBar(
        centerTitle: false,
        elevation: 0,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
        backgroundColor: theme.scaffoldBackgroundColor,
        foregroundColor: theme.colorScheme.onSurface,
        iconTheme: IconThemeData(color: theme.colorScheme.onSurface),
        actionsIconTheme: IconThemeData(color: theme.colorScheme.onSurface),
        systemOverlayStyle: theme.brightness == Brightness.dark
            ? SystemUiOverlayStyle.light
            : SystemUiOverlayStyle.dark,
        shape: Border(bottom: BorderSide(color: theme.dividerColor)),
        toolbarHeight: toolbarHeight,
        titleSpacing: 16,
        titleTextStyle: titleStyle,
        title: _buildAppBarTitle(context, isLoggedIn),
        automaticallyImplyLeading: !widget.inMainTab,
        actions: [
          IconButton(
            key: favouriteRecommendEntryKey,
            tooltip: '阅读偏好',
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const RecommendScreen(),
                ),
              );
            },
            icon: const Icon(Icons.auto_awesome_outlined),
          ),
          if (isLoggedIn)
            PopupMenuButton<_FavouriteShareAction>(
              key: favouriteShareMenuButtonKey,
              icon: const Icon(Icons.share_outlined),
              tooltip: '复制分享',
              onOpened: _captureShareSnapshot,
              onCanceled: () {
                _shareCapture = null;
              },
              onSelected: (action) {
                final capture = _shareCapture;
                _shareCapture = null;
                switch (action) {
                  case _FavouriteShareAction.copyLoaded:
                    unawaited(_copyShareCapture(capture));
                  case _FavouriteShareAction.downloadLoaded:
                    unawaited(_downloadShareCapture(capture));
                }
              },
              itemBuilder: (menuContext) {
                var capture = _shareCapture;
                if (capture == null || !_isShareCaptureCurrent(capture)) {
                  _captureShareSnapshot();
                  capture = _shareCapture;
                }
                final loggedIn = loginState == LoginState.success;
                final selecting = capture?.selecting ?? false;
                final count = capture?.works.length ?? 0;
                final canCopy = loggedIn && capture != null && count > 0;
                final copyTitle = !loggedIn
                    ? '复制分享（登录后可用）'
                    : selecting
                    ? (count > 0 ? '复制分享（已选 $count 项）' : '复制分享（请选择作品）')
                    : (count > 0 ? '复制分享（已加载 $count 项）' : '复制分享（暂无已加载作品）');
                final downloadTitle = !loggedIn
                    ? '下载当前已加载作品（登录后可用）'
                    : selecting
                    ? (count > 0
                          ? '下载当前已加载作品（已选 $count 项）'
                          : '下载当前已加载作品（请选择作品）')
                    : (count > 0
                          ? '下载当前已加载作品（已加载 $count 项）'
                          : '下载当前已加载作品（暂无已加载作品）');
                return <PopupMenuEntry<_FavouriteShareAction>>[
                  PopupMenuItem<_FavouriteShareAction>(
                    key: favouriteCopyShareMenuKey,
                    value: _FavouriteShareAction.copyLoaded,
                    enabled: canCopy,
                    height: 64,
                    child: _FavouriteShareMenuLabel(
                      title: copyTitle,
                      subtitle: selecting
                          ? '仅复制已选作品的编号和标题，不联网、不预取、不批量添加'
                          : '仅复制当前收藏夹已加载的编号和标题，不联网、不预取、不批量添加',
                    ),
                  ),
                  PopupMenuItem<_FavouriteShareAction>(
                    key: favouriteDownloadLoadedMenuKey,
                    value: _FavouriteShareAction.downloadLoaded,
                    enabled: canCopy,
                    height: 64,
                    child: _FavouriteShareMenuLabel(
                      title: downloadTitle,
                      subtitle: selecting
                          ? '仅将已选作品加入本地下载队列，不修改站点收藏'
                          : '仅将当前已加载作品加入本地下载队列，不预取未加载页、不修改站点收藏',
                    ),
                  ),
                ];
              },
            ),
          IconButton(
            key: mainTabSettingsActionKey,
            tooltip: '设置',
            onPressed: () => openSettingsScreen(context),
            icon: const Icon(Icons.settings),
          ),
        ],
      ),
      floatingActionButton: isLoggedIn
          ? ComicPagerBackToTopButton(
              controller: _pagerController,
              buttonKey: favouriteBackToTopButtonKey,
              tooltip: '回到书架顶部',
            )
          : null,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const _BookshelfLocalActions(),
          if (isLoggedIn) _buildLocalFilterBar(context),
          const Divider(height: 1),
          Expanded(child: _buildBody(context)),
        ],
      ),
    );
  }

  Widget _buildLocalFilterBar(BuildContext context) {
    final theme = Theme.of(context);
    final hasActiveFilter = _filterQuery.isNotEmpty || _hasActiveStatusFilter;
    final allSelected = !_hasActiveStatusFilter;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            key: favouriteFilterInputKey,
            controller: _filterController,
            textInputAction: TextInputAction.search,
            style: theme.textTheme.bodyMedium,
            onChanged: (value) {
              if (value == _filterQuery) {
                return;
              }
              setState(() {
                _filterQuery = value;
              });
            },
            decoration: InputDecoration(
              hintText: '筛选当前已加载标题',
              isDense: true,
              filled: true,
              fillColor: theme.colorScheme.surfaceContainerHighest.withValues(
                alpha: 0.45,
              ),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 10,
                vertical: 8,
              ),
              prefixIcon: const Icon(Icons.search, size: 18),
              prefixIconConstraints: const BoxConstraints(
                minWidth: 36,
                minHeight: 36,
              ),
              suffixIcon: hasActiveFilter
                  ? IconButton(
                      key: favouriteFilterClearButtonKey,
                      tooltip: '清除筛选',
                      onPressed: _clearFilterAndRebuild,
                      icon: const Icon(Icons.close, size: 18),
                      visualDensity: VisualDensity.compact,
                    )
                  : null,
              suffixIconConstraints: const BoxConstraints(
                minWidth: 36,
                minHeight: 36,
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
                borderSide: BorderSide(
                  color: theme.colorScheme.outlineVariant.withValues(
                    alpha: 0.7,
                  ),
                ),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
                borderSide: BorderSide(
                  color: theme.colorScheme.outlineVariant.withValues(
                    alpha: 0.7,
                  ),
                ),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
                borderSide: BorderSide(color: theme.colorScheme.primary),
              ),
            ),
          ),
          const SizedBox(height: 2),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                FilterChip(
                  key: favouriteFilterAllChipKey,
                  label: const Text('全部'),
                  selected: allSelected,
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.padded,
                  onSelected: (_) {
                    if (allSelected) {
                      return;
                    }
                    setState(() {
                      _filterDownloadedOnly = false;
                    });
                  },
                ),
                const SizedBox(width: 8),
                FilterChip(
                  key: favouriteFilterDownloadedChipKey,
                  label: const Text('已下载'),
                  selected: _filterDownloadedOnly,
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.padded,
                  onSelected: (selected) {
                    setState(() {
                      _filterDownloadedOnly = selected;
                    });
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    switch (loginState) {
      case LoginState.success:
        final session = _pagerSession;
        final localFilter = _buildLocalItemFilter();
        return ComicPager(
          key: _pagerKey,
          controller: _pagerController,
          onPage: (page) => _fetch(page, session),
          showViewedMark: false,
          showDownloadedMark: true,
          downloadedIds: _downloadedIds,
          emptyTitle: '暂无收藏',
          filterEmptyTitle: '没有符合筛选条件的已加载作品',
          onDeleteItems: (items) => _deleteFavourites(items, session),
          onMoveItems: (items) => _moveFavourites(items, session),
          itemFilter: localFilter,
          onClearFilter: localFilter != null ? _clearFilterAndRebuild : null,
          longPressToSelect: true,
          showShelfItemRemoveAction: true,
          deleteActionLabel: '移除收藏',
          deletingActionLabel: '移除中',
          moveActionLabel: '移动',
          movingActionLabel: '移动中',
          refreshOnHostChange: false,
        );
      case LoginState.logging:
        return const Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(),
              SizedBox(height: 12),
              Text('正在校验当前分流登录态...'),
            ],
          ),
        );
      case LoginState.noLogin:
        return _buildLoginRequiredState(
          context,
          icon: Icons.bookmarks_outlined,
          title: '登录后查看我的书架',
          subtitle: '登录当前分流账号后可同步在线书架与收藏夹；访客仍可直接使用历史和下载。',
          primaryLabel: '立即登录',
          onPrimary: () => unawaited(loginDialog(context)),
        );
      case LoginState.fail:
        final canSwitchMirror =
            lastLoginFailureStage ==
                account.AccountFailureStage.crossOriginBlocked ||
            lastLoginFailureStage == account.AccountFailureStage.networkError;
        return _buildLoginRequiredState(
          context,
          icon: Icons.cloud_off_rounded,
          title: '登录态校验失败',
          subtitle: _failureDescription(),
          primaryLabel: '重新登录',
          onPrimary: () => unawaited(loginDialog(context)),
          secondaryLabel: '重试校验',
          onSecondary: () => unawaited(reloadLogin()),
          tertiaryLabel: canSwitchMirror ? '切换分流' : null,
          onTertiary: canSwitchMirror
              ? () => unawaited(chooseHost(context))
              : null,
        );
    }
  }

  String _failureDescription() {
    switch (lastLoginFailureStage) {
      case account.AccountFailureStage.challengeOrBlocked:
        return '站点返回风控校验拦截，可稍后重试或重新登录；本地历史和下载不受影响。';
      case account.AccountFailureStage.siteSessionUnconfirmed:
        return '站点未能确认当前登录态，请重试校验或重新登录；本地历史和下载不受影响。';
      case account.AccountFailureStage.crossOriginBlocked:
        return '校验过程中检测到跨站跳转并已拦截，请切换分流或重试。';
      case account.AccountFailureStage.networkError:
        return '当前网络或站点不可达，请检查网络后重试；本地历史和下载仍可直接使用。';
      default:
        return '本机会话存储读写失败或登录态校验异常（已有登录信息已保留），请重试校验；本地历史和下载仍可直接使用。';
    }
  }

  Widget _buildLoginRequiredState(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String subtitle,
    required String primaryLabel,
    required VoidCallback onPrimary,
    String? secondaryLabel,
    VoidCallback? onSecondary,
    String? tertiaryLabel,
    VoidCallback? onTertiary,
  }) {
    final theme = Theme.of(context);
    final iconColor = theme.colorScheme.onSurface.withValues(alpha: 0.55);
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        return SingleChildScrollView(
          key: favouriteGuestLoginPromptKey,
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: (constraints.maxHeight - 48).clamp(
                0.0,
                double.infinity,
              ),
            ),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 360),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(icon, size: 52, color: iconColor),
                    const SizedBox(height: 14),
                    Text(
                      title,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      subtitle,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall,
                    ),
                    const SizedBox(height: 20),
                    Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 10,
                      runSpacing: 10,
                      children: [
                        ElevatedButton.icon(
                          key: favouriteLoginButtonKey,
                          onPressed: onPrimary,
                          icon: const Icon(Icons.login, size: 18),
                          label: Text(primaryLabel),
                        ),
                        if (secondaryLabel != null && onSecondary != null)
                          OutlinedButton.icon(
                            onPressed: onSecondary,
                            icon: const Icon(Icons.refresh, size: 18),
                            label: Text(secondaryLabel),
                          ),
                        if (tertiaryLabel != null && onTertiary != null)
                          OutlinedButton.icon(
                            key: favouriteSwitchMirrorButtonKey,
                            onPressed: onTertiary,
                            icon: const Icon(
                              Icons.swap_horiz_rounded,
                              size: 18,
                            ),
                            label: Text(tertiaryLabel),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  void _triggerSessionRefreshForSnapshot(_FavouriteSessionSnapshot session) {
    _triggerSessionRefreshOnce(
      expectedHost: session.originHost,
      expectedVersion: session.sessionVersion,
      expectedToken: session.sessionToken,
    );
  }

  bool _ensureSessionSnapshotCurrent(_FavouriteSessionSnapshot session) {
    if (_isSessionSnapshotCurrent(session)) {
      return true;
    }
    _triggerSessionRefreshForSnapshot(session);
    return false;
  }

  Future<T> _runWithActiveDeleteGuard<T>(Future<T> Function() action) async {
    _activeDeleteCount++;
    try {
      return await action();
    } finally {
      _activeDeleteCount--;
      if (_activeDeleteCount == 0 && _pendingMembershipRefresh) {
        _scheduleMembershipRefreshIfReady();
      }
    }
  }

  Future<({_FavouriteDeleteItemStatus status, Object? error})>
  _deleteSingleFavouriteItem(
    ComicSimple item,
    _FavouriteSessionSnapshot session,
  ) async {
    final useRecordId = item.favouriteRecordId > 0 && item.favouriteId == 0;
    final useLegacyFavouriteId =
        item.favouriteId > 0 && item.favouriteRecordId == 0;
    if (!useRecordId && !useLegacyFavouriteId) {
      return (status: _FavouriteDeleteItemStatus.missingTarget, error: null);
    }
    try {
      if (useRecordId) {
        await account.deleteFavouriteRecord(
          host: session.originHost,
          favouriteRecordId: item.favouriteRecordId,
          expectedSession: session.sessionToken,
        );
      } else {
        await account.deleteFavourite(
          host: session.originHost,
          favouriteId: item.favouriteId,
          expectedSession: session.sessionToken,
        );
      }
      if (!_ensureSessionSnapshotCurrent(session)) {
        return (
          status: _FavouriteDeleteItemStatus.sessionChanged,
          error: const account.AccountSessionChangedException(),
        );
      }
      return (status: _FavouriteDeleteItemStatus.deleted, error: null);
    } on account.AccountSessionChangedException catch (e) {
      _triggerSessionRefreshForSnapshot(session);
      return (status: _FavouriteDeleteItemStatus.sessionChanged, error: e);
    } catch (e) {
      if (!_ensureSessionSnapshotCurrent(session)) {
        return (
          status: _FavouriteDeleteItemStatus.sessionChanged,
          error: const account.AccountSessionChangedException(),
        );
      }
      return (status: _FavouriteDeleteItemStatus.failed, error: e);
    }
  }

  String? _classifyBatchMutationFailure(String action, Object? error) {
    if (error is! account.AccountException) {
      return null;
    }
    if (error is account.AccountStorageException ||
        error.kind == account.AccountErrorKind.noLogin ||
        error.stage == account.AccountFailureStage.challengeOrBlocked ||
        error.kind == account.AccountErrorKind.crossOriginBlocked) {
      return _partitionMutationErrorText(action, error);
    }
    return null;
  }

  Future<FetchComicResult> _fetch(
    int page,
    _FavouriteSessionSnapshot session,
  ) async {
    if (!_ensureSessionSnapshotCurrent(session)) {
      throw const account.AccountSessionChangedException();
    }
    final isFirstPage = page <= 1;
    _FavouriteSessionPageReader? entry;
    Completer<void>? baseInitCompleter;
    try {
      while (true) {
        var current = _pageReader;
        final matchesSession =
            current != null && identical(current.session, session);
        if (!matchesSession ||
            (isFirstPage &&
                (current.hasLoadedPage || current.pendingBaseInit != null))) {
          current = _createPageReader(session);
          _pageReader = current;
          if (isFirstPage) {
            _loadedComicIds.clear();
            _localStatusLoadSeq++;
            if (_downloadedIds.isNotEmpty) {
              if (mounted) {
                setState(() {
                  _downloadedIds = <int>{};
                });
              } else {
                _downloadedIds = <int>{};
              }
            }
          }
        }
        final pendingInit = current.pendingBaseInit;
        if (pendingInit != null) {
          await pendingInit;
          if (!_ensureSessionSnapshotCurrent(session)) {
            _clearPageReaderIfMatches(current);
            throw const account.AccountSessionChangedException();
          }
          continue;
        }
        entry = current;
        if (!entry.hasLoadedPage) {
          baseInitCompleter = Completer<void>();
          entry.pendingBaseInit = baseInitCompleter.future;
        }
        break;
      }

      final result = await entry.readPage(page);
      entry.hasLoadedPage = true;
      if (!_ensureSessionSnapshotCurrent(session)) {
        _clearPageReaderIfMatches(entry);
        throw const account.AccountSessionChangedException();
      }
      final token = session.sessionToken;
      if (token != null && result.comics.isNotEmpty) {
        fm.favorites.recordPage(token, result.comics.map((comic) => comic.id));
      }
      if (result.comics.isNotEmpty) {
        final pageIds = result.comics.map((comic) => comic.id).toSet();
        _loadedComicIds.addAll(pageIds);
        unawaited(_mergeLoadedPageDownloadStatuses(pageIds, session));
      }
      return result;
    } on account.AccountSessionChangedException {
      _clearPageReaderIfMatches(entry);
      _triggerSessionRefreshForSnapshot(session);
      rethrow;
    } on account.AccountRequestCancelledException {
      _clearPageReaderIfMatches(entry);
      _triggerSessionRefreshForSnapshot(session);
      throw const account.AccountSessionChangedException();
    } on account.AccountException catch (error) {
      if (error.kind == account.AccountErrorKind.noLogin ||
          error.kind == account.AccountErrorKind.unsupportedRoute) {
        _clearPageReaderIfMatches(entry);
        _triggerSessionRefreshForSnapshot(session);
      }
      rethrow;
    } finally {
      if (baseInitCompleter != null) {
        if (entry != null &&
            identical(entry.pendingBaseInit, baseInitCompleter.future)) {
          entry.pendingBaseInit = null;
        }
        if (!baseInitCompleter.isCompleted) {
          baseInitCompleter.complete();
        }
      }
    }
  }

  Future<ComicDeleteResult> _deleteFavourites(
    List<ComicSimple> items,
    _FavouriteSessionSnapshot session,
  ) async {
    final removed = <ComicSimple>[];
    final failed = <ComicSimple>[];
    final notifiedComicIds = <int>{};
    var missingTargetCount = 0;
    Object? lastError;
    var sessionChanged = false;
    Object? sessionChangedError;
    await _runWithActiveDeleteGuard(() async {
      final outcomes =
          await _runBoundedBatchMutations<
            ComicSimple,
            ({_FavouriteDeleteItemStatus status, Object? error})
          >(
            items,
            concurrency: _favouriteBatchMutationConcurrency,
            shouldContinue: () {
              if (sessionChanged) {
                return false;
              }
              if (!_ensureSessionSnapshotCurrent(session)) {
                sessionChanged = true;
                sessionChangedError ??=
                    const account.AccountSessionChangedException();
                return false;
              }
              return true;
            },
            task: (item) async {
              final outcome = await _deleteSingleFavouriteItem(item, session);
              if (outcome.status == _FavouriteDeleteItemStatus.sessionChanged) {
                sessionChanged = true;
                sessionChangedError ??=
                    outcome.error ??
                    const account.AccountSessionChangedException();
              }
              return outcome;
            },
          );
      if (sessionChanged) {
        lastError =
            sessionChangedError ??
            const account.AccountSessionChangedException();
        return;
      }
      for (var i = 0; i < items.length; i++) {
        final outcome = outcomes[i];
        if (outcome == null) {
          continue;
        }
        final item = items[i];
        switch (outcome.status) {
          case _FavouriteDeleteItemStatus.deleted:
            removed.add(item);
            final token = session.sessionToken;
            if (token != null && item.id > 0 && notifiedComicIds.add(item.id)) {
              _recordOwnFavoriteRemoval(token, item.id);
            }
          case _FavouriteDeleteItemStatus.missingTarget:
            failed.add(item);
            missingTargetCount++;
          case _FavouriteDeleteItemStatus.sessionChanged:
            sessionChanged = true;
            lastError =
                outcome.error ?? const account.AccountSessionChangedException();
          case _FavouriteDeleteItemStatus.failed:
            lastError = outcome.error;
            failed.add(item);
        }
        if (sessionChanged) {
          break;
        }
      }
    });
    if (sessionChanged) {
      return ComicDeleteResult(
        removed: const <ComicSimple>[],
        failed: const <ComicSimple>[],
        lastError: lastError ?? const account.AccountSessionChangedException(),
      );
    }
    final failureMessage =
        removed.isEmpty && failed.isNotEmpty && missingTargetCount == 0
        ? _classifyBatchMutationFailure('移除收藏', lastError)
        : null;
    return ComicDeleteResult(
      removed: removed,
      failed: failed,
      lastError: lastError,
      missingTargetCount: missingTargetCount,
      failureMessage: failureMessage,
    );
  }

  Future<ComicMoveResult> _moveFavourites(
    List<ComicSimple> items,
    _FavouriteSessionSnapshot session,
  ) async {
    if (items.isEmpty) {
      return const ComicMoveResult.cancelled();
    }
    if (!_ensureSessionSnapshotCurrent(session)) {
      return const ComicMoveResult(
        lastError: account.AccountSessionChangedException(),
      );
    }

    return _runWithActiveDeleteGuard(() async {
      final moved = <ComicSimple>[];
      final assigned = <ComicSimple>[];
      final failed = <ComicSimple>[];
      var missingTargetCount = 0;
      var savedButDeleteFailedCount = 0;
      Object? lastError;
      var sessionChanged = false;
      Object? sessionChangedError;

      if (_partitions.isEmpty) {
        try {
          final res = await account.favoriteFoldersForSelection(
            host: session.originHost,
            expectedSession: session.sessionToken,
          );
          if (!_ensureSessionSnapshotCurrent(session)) {
            return const ComicMoveResult(
              lastError: account.AccountSessionChangedException(),
            );
          }
          _applyLoadedPartitions(res.partitionList);
          if (!_ensureSessionSnapshotCurrent(session)) {
            return const ComicMoveResult(
              lastError: account.AccountSessionChangedException(),
            );
          }
        } on account.AccountSessionChangedException catch (e) {
          _triggerSessionRefreshForSnapshot(session);
          return ComicMoveResult(lastError: e);
        } catch (e) {
          if (!_ensureSessionSnapshotCurrent(session)) {
            return const ComicMoveResult(
              lastError: account.AccountSessionChangedException(),
            );
          }
          return ComicMoveResult.cancelled(message: _partitionLoadErrorText(e));
        }
      }

      final validFolders = _partitions
          .where(isValidFavoriteFolder)
          .toList(growable: false);
      if (validFolders.isEmpty) {
        return const ComicMoveResult.cancelled(message: '暂无可用的目标收藏夹');
      }

      if (!mounted) {
        return const ComicMoveResult.cancelled();
      }
      final isAllFavorites = session.partitionId == 0;
      final target = await showFavoriteFolderPicker(
        context,
        folders: validFolders,
        title: isAllFavorites ? '加入收藏夹' : '移动到收藏夹',
        prompt: isAllFavorites
            ? '选择目标收藏夹，将选中的 ${items.length} 项加入该收藏夹（不会删除原收藏）。'
            : '选择目标收藏夹，将选中的 ${items.length} 项移动到该收藏夹。',
        confirmPrefix: isAllFavorites ? '确认加入到' : '确认移动到',
        confirmEmptyLabel: isAllFavorites ? '确认加入' : '确认移动',
        currentFolderId: isAllFavorites ? null : session.partitionId,
      );

      if (!_ensureSessionSnapshotCurrent(session)) {
        return const ComicMoveResult(
          lastError: account.AccountSessionChangedException(),
        );
      }
      if (target == null) {
        return const ComicMoveResult.cancelled();
      }
      if (!isValidFavoriteFolder(target)) {
        return const ComicMoveResult.cancelled(message: '无法确认目标收藏夹');
      }
      if (!isAllFavorites && target.id == session.partitionId) {
        return const ComicMoveResult.cancelled(message: '作品已在当前收藏夹中');
      }

      final outcomes =
          await _runBoundedBatchMutations<
            ComicSimple,
            ({_FavouriteMoveItemStatus status, Object? error})
          >(
            items,
            concurrency: _favouriteBatchMutationConcurrency,
            shouldContinue: () {
              if (sessionChanged) {
                return false;
              }
              if (!_ensureSessionSnapshotCurrent(session)) {
                sessionChanged = true;
                sessionChangedError ??=
                    const account.AccountSessionChangedException();
                return false;
              }
              return true;
            },
            task: (item) async {
              try {
                await account.favoriteComic(
                  host: session.originHost,
                  comicId: item.id,
                  partitionId: target.id,
                  expectedSession: session.sessionToken,
                );
              } on account.AccountSessionChangedException catch (e) {
                _triggerSessionRefreshForSnapshot(session);
                sessionChanged = true;
                sessionChangedError ??= e;
                return (
                  status: _FavouriteMoveItemStatus.sessionChanged,
                  error: e,
                );
              } catch (e) {
                if (!_ensureSessionSnapshotCurrent(session)) {
                  sessionChanged = true;
                  sessionChangedError ??=
                      const account.AccountSessionChangedException();
                  return (
                    status: _FavouriteMoveItemStatus.sessionChanged,
                    error: const account.AccountSessionChangedException(),
                  );
                }
                return (status: _FavouriteMoveItemStatus.failedSave, error: e);
              }

              if (!_ensureSessionSnapshotCurrent(session)) {
                sessionChanged = true;
                sessionChangedError ??=
                    const account.AccountSessionChangedException();
                return (
                  status: _FavouriteMoveItemStatus.sessionChanged,
                  error: const account.AccountSessionChangedException(),
                );
              }

              if (isAllFavorites) {
                return (status: _FavouriteMoveItemStatus.assigned, error: null);
              }

              final deleteOutcome = await _deleteSingleFavouriteItem(
                item,
                session,
              );
              switch (deleteOutcome.status) {
                case _FavouriteDeleteItemStatus.deleted:
                  return (status: _FavouriteMoveItemStatus.moved, error: null);
                case _FavouriteDeleteItemStatus.missingTarget:
                  return (
                    status: _FavouriteMoveItemStatus.missingTarget,
                    error: null,
                  );
                case _FavouriteDeleteItemStatus.sessionChanged:
                  sessionChanged = true;
                  sessionChangedError ??=
                      deleteOutcome.error ??
                      const account.AccountSessionChangedException();
                  return (
                    status: _FavouriteMoveItemStatus.sessionChanged,
                    error: deleteOutcome.error,
                  );
                case _FavouriteDeleteItemStatus.failed:
                  return (
                    status: _FavouriteMoveItemStatus.failedDelete,
                    error: deleteOutcome.error,
                  );
              }
            },
          );

      if (sessionChanged) {
        return ComicMoveResult(
          moved: const <ComicSimple>[],
          assigned: const <ComicSimple>[],
          failed: const <ComicSimple>[],
          lastError:
              sessionChangedError ??
              const account.AccountSessionChangedException(),
        );
      }

      for (var i = 0; i < items.length; i++) {
        final outcome = outcomes[i];
        if (outcome == null) {
          continue;
        }
        final item = items[i];
        switch (outcome.status) {
          case _FavouriteMoveItemStatus.moved:
            moved.add(item);
          case _FavouriteMoveItemStatus.assigned:
            assigned.add(item);
          case _FavouriteMoveItemStatus.failedSave:
            lastError = outcome.error;
            failed.add(item);
          case _FavouriteMoveItemStatus.missingTarget:
            failed.add(item);
            missingTargetCount++;
            savedButDeleteFailedCount++;
          case _FavouriteMoveItemStatus.failedDelete:
            lastError = outcome.error;
            failed.add(item);
            savedButDeleteFailedCount++;
          case _FavouriteMoveItemStatus.sessionChanged:
            sessionChanged = true;
            lastError =
                outcome.error ?? const account.AccountSessionChangedException();
        }
        if (sessionChanged) {
          break;
        }
      }

      if (sessionChanged) {
        return ComicMoveResult(
          moved: const <ComicSimple>[],
          assigned: const <ComicSimple>[],
          failed: const <ComicSimple>[],
          lastError:
              lastError ?? const account.AccountSessionChangedException(),
        );
      }

      final targetName = ccConvert(target.name.trim());
      final failureMessage =
          moved.isEmpty &&
              assigned.isEmpty &&
              failed.isNotEmpty &&
              missingTargetCount == 0 &&
              savedButDeleteFailedCount == 0
          ? _classifyBatchMutationFailure('移动收藏', lastError)
          : null;

      String? message;
      if (session.partitionId == 0) {
        if (assigned.isNotEmpty && failed.isEmpty) {
          message = '已加入「$targetName」（${assigned.length} 项）';
        } else if (assigned.isNotEmpty && failed.isNotEmpty) {
          message =
              '已加入 ${assigned.length} 项到「$targetName」，${failed.length} 项失败已保留';
        } else if (failed.isNotEmpty) {
          message = failureMessage ?? '加入收藏夹失败，已保留所选项';
        }
      } else {
        if (moved.isNotEmpty && failed.isEmpty) {
          message = '已移动 ${moved.length} 项到「$targetName」';
        } else if (moved.isNotEmpty && failed.isNotEmpty) {
          message = savedButDeleteFailedCount > 0
              ? '已移动 ${moved.length} 项到「$targetName」，${failed.length} 项未完成原收藏夹移除已保留'
              : '已移动 ${moved.length} 项到「$targetName」，${failed.length} 项失败已保留';
        } else if (failed.isNotEmpty) {
          message = savedButDeleteFailedCount > 0
              ? '已加入「$targetName」，但原收藏夹移除失败，已保留所选项'
              : (failureMessage ?? '移动收藏失败，已保留所选项');
        }
      }

      return ComicMoveResult(
        moved: moved,
        assigned: assigned,
        failed: failed,
        message: message,
        lastError: lastError,
        missingTargetCount: missingTargetCount,
        failureMessage: failureMessage,
      );
    });
  }
}

const int _favouriteBatchMutationConcurrency = 4;

Future<List<R?>> _runBoundedBatchMutations<T, R>(
  List<T> items, {
  required int concurrency,
  required Future<R> Function(T item) task,
  bool Function()? shouldContinue,
}) async {
  final results = List<R?>.filled(items.length, null);
  if (items.isEmpty) {
    return results;
  }
  // Leave one mutation queued until a worker finishes and rechecks the
  // session. A two-item batch must not dispatch both requests up front.
  final workerCount = (items.length - 1).clamp(1, concurrency);
  var stopped = false;
  var nextIndex = 0;

  Future<void> worker() async {
    while (!stopped && nextIndex < items.length) {
      if (shouldContinue != null && !shouldContinue()) {
        stopped = true;
        return;
      }
      final index = nextIndex++;
      results[index] = await task(items[index]);
    }
  }

  await Future.wait<void>(
    List<Future<void>>.generate(workerCount, (_) => worker()),
  );
  return results;
}

enum _FavouriteDeleteItemStatus {
  deleted,
  missingTarget,
  sessionChanged,
  failed,
}

enum _FavouriteMoveItemStatus {
  moved,
  assigned,
  failedSave,
  failedDelete,
  missingTarget,
  sessionChanged,
}

class _FavouriteShareMenuLabel extends StatelessWidget {
  final String title;
  final String subtitle;

  const _FavouriteShareMenuLabel({required this.title, required this.subtitle});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurface.withValues(alpha: 0.72);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title),
        const SizedBox(height: 2),
        Text(
          subtitle,
          style: theme.textTheme.bodySmall?.copyWith(color: muted),
        ),
      ],
    );
  }
}

/// Local library actions remain available regardless of the online login state.
class _BookshelfLocalActions extends StatelessWidget {
  const _BookshelfLocalActions();

  @override
  Widget build(BuildContext context) {
    void open(Widget page) {
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));
    }

    Widget action(
      Key key,
      IconData icon,
      String label,
      VoidCallback onTap, {
      required bool showIcon,
      required int flex,
    }) {
      return Expanded(
        flex: flex,
        child: OutlinedButton(
          key: key,
          onPressed: onTap,
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(48, 32),
            tapTargetSize: MaterialTapTargetSize.padded,
            visualDensity: VisualDensity.standard,
            padding: EdgeInsets.all(showIcon ? 4 : 0),
          ),
          child: showIcon
              ? Wrap(
                  alignment: WrapAlignment.center,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 4,
                  runSpacing: 2,
                  children: [
                    Icon(icon, size: 18),
                    Text(label, textAlign: TextAlign.center),
                  ],
                )
              : Text(label, textAlign: TextAlign.center),
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        const horizontalPadding = 12.0;
        const actionGap = 4.0;
        final textWidth = MediaQuery.textScalerOf(context).scale(14) * 4;
        final iconRowWidth =
            (constraints.maxWidth - horizontalPadding * 2 - actionGap * 2) / 3;
        final showIcons = iconRowWidth >= textWidth + 30;
        return Padding(
          padding: EdgeInsets.fromLTRB(
            showIcons ? horizontalPadding : 8,
            2,
            showIcons ? horizontalPadding : 8,
            2,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              action(
                favouriteHistoryEntryKey,
                Icons.history,
                '阅读历史',
                () => open(const ComicHistoriesScreen()),
                showIcon: showIcons,
                flex: showIcons ? 1 : 4,
              ),
              const SizedBox(width: 4),
              action(
                favouriteLocalReadingListsEntryKey,
                Icons.playlist_add_check,
                '我的清单',
                () => openShelfLists(context),
                showIcon: showIcons,
                flex: showIcons ? 1 : 4,
              ),
              const SizedBox(width: 4),
              action(
                favouriteDownloadsEntryKey,
                Icons.download_outlined,
                '下载',
                () => open(const DownloadsScreen()),
                showIcon: showIcons,
                flex: showIcons ? 1 : 2,
              ),
            ],
          ),
        );
      },
    );
  }
}

class _FavoritesPartitionManageSheet extends StatefulWidget {
  final int currentPartitionId;
  final String originHost;
  final int sessionVersion;
  final account.AccountSessionToken sessionToken;
  final List<FavoritesPartitionDto> initialPartitions;
  final bool initialLoaded;
  final bool initialLoadFailed;
  final Object? initialLoadError;
  final Future<void>? inFlightRefresh;
  final List<FavoritesPartitionDto> Function() readParentPartitions;
  final bool Function() readParentLoaded;
  final bool Function() readParentLoadFailed;
  final Object? Function() readParentLoadError;
  final VoidCallback? onSessionChanged;
  final ValueChanged<List<FavoritesPartitionDto>>? onPartitionsSynced;
  final VoidCallback? onMutationSucceeded;

  const _FavoritesPartitionManageSheet({
    required this.currentPartitionId,
    required this.originHost,
    required this.sessionVersion,
    required this.sessionToken,
    required this.initialPartitions,
    required this.initialLoaded,
    required this.initialLoadFailed,
    required this.initialLoadError,
    required this.inFlightRefresh,
    required this.readParentPartitions,
    required this.readParentLoaded,
    required this.readParentLoadFailed,
    required this.readParentLoadError,
    this.onSessionChanged,
    this.onPartitionsSynced,
    this.onMutationSucceeded,
  });

  @override
  State<_FavoritesPartitionManageSheet> createState() =>
      _FavoritesPartitionManageSheetState();
}

class _FavoritesPartitionManageSheetState
    extends State<_FavoritesPartitionManageSheet> {
  bool _loading = false;
  bool _hasLoaded = false;
  bool _loadFailed = false;
  Object? _loadError;
  bool _mutating = false;
  bool _sessionInvalidated = false;
  int _loadSeq = 0;
  List<FavoritesPartitionDto> _partitions = [];

  bool get _isOriginalSessionActive =>
      !_sessionInvalidated &&
      host == widget.originHost &&
      loginState == LoginState.success &&
      loginSessionVersion == widget.sessionVersion &&
      loginSessionToken == widget.sessionToken &&
      account.isCurrentSession(widget.sessionToken);

  bool get _isSessionCurrent => mounted && _isOriginalSessionActive;

  void _setMutating(bool value) {
    if (_mutating == value) {
      return;
    }
    _mutating = value;
    if (mounted) {
      setState(() {});
    }
  }

  void _invalidateSession({bool notifyParent = false}) {
    if (!_sessionInvalidated) {
      _sessionInvalidated = true;
      _loadSeq++;
      if (mounted) {
        setState(() {
          _loading = false;
          _loadFailed = false;
          _loadError = null;
          _partitions = const [];
        });
      }
    }
    if (notifyParent) {
      widget.onSessionChanged?.call();
    }
  }

  @override
  void initState() {
    super.initState();
    _partitions = List<FavoritesPartitionDto>.of(widget.initialPartitions);
    _hasLoaded = widget.initialLoaded;
    _loadFailed = widget.initialLoadFailed;
    _loadError = widget.initialLoadError;
    loginEvent.addListener(_onSessionChanged);
    hostEvent.addListener(_onSessionChanged);
    if (!_hasLoaded && !_loadFailed) {
      final inFlight = widget.inFlightRefresh;
      if (inFlight != null) {
        _loading = true;
        final seq = ++_loadSeq;
        unawaited(
          inFlight.whenComplete(() {
            if (!mounted || seq != _loadSeq) {
              return;
            }
            if (!_isSessionCurrent) {
              _invalidateSession(notifyParent: true);
              return;
            }
            final loaded = widget.readParentLoaded();
            final failed = widget.readParentLoadFailed();
            setState(() {
              _partitions = List<FavoritesPartitionDto>.of(
                widget.readParentPartitions(),
              );
              _hasLoaded = loaded;
              _loadFailed = failed;
              _loadError = widget.readParentLoadError();
              _loading = false;
            });
            if (!loaded && !failed) {
              unawaited(_load());
            }
          }),
        );
      } else {
        _loading = true;
        unawaited(_load());
      }
    }
  }

  @override
  void dispose() {
    _loadSeq++;
    loginEvent.removeListener(_onSessionChanged);
    hostEvent.removeListener(_onSessionChanged);
    super.dispose();
  }

  void _onSessionChanged() {
    if (!mounted || _sessionInvalidated) {
      return;
    }
    if (_isOriginalSessionActive) {
      return;
    }
    _invalidateSession();
  }

  Future<bool> _load() async {
    if (!_isSessionCurrent) {
      _invalidateSession(notifyParent: true);
      return false;
    }
    final seq = ++_loadSeq;
    final requestHost = widget.originHost;
    final requestToken = widget.sessionToken;
    try {
      if (mounted && (!_loading || _loadFailed || _loadError != null)) {
        setState(() {
          _loading = true;
          _loadFailed = false;
          _loadError = null;
        });
      }
      final res = await account.favoriteFoldersForSelection(
        host: requestHost,
        expectedSession: requestToken,
      );
      if (!_isSessionCurrent || seq != _loadSeq) {
        if (!_isOriginalSessionActive) {
          _invalidateSession(notifyParent: true);
        }
        return false;
      }
      setState(() {
        _partitions = res.partitionList;
        _loading = false;
        _hasLoaded = true;
        _loadFailed = false;
        _loadError = null;
      });
      widget.onPartitionsSynced?.call(
        List<FavoritesPartitionDto>.unmodifiable(res.partitionList),
      );
      return true;
    } on account.AccountSessionChangedException {
      _invalidateSession(notifyParent: true);
      return false;
    } catch (e) {
      debugPrint(
        "Failed to load manage favorites partitions: ${e.runtimeType}",
      );
      if (!_isSessionCurrent || seq != _loadSeq) {
        if (!_isOriginalSessionActive) {
          _invalidateSession(notifyParent: true);
        }
        return false;
      }
      setState(() {
        _loading = false;
        _loadFailed = true;
        _loadError = e;
      });
      return false;
    }
  }

  Future<void> _runPartitionMutation<T>({
    required Future<T?> Function() promptInput,
    required Future<void> Function(
      T input,
      String requestHost,
      account.AccountSessionToken requestToken,
    )
    mutate,
    required String actionLabel,
    required String debugAction,
    bool popCurrentPartitionOnSuccess = false,
  }) async {
    if (_mutating || !_isSessionCurrent) {
      if (!_isOriginalSessionActive) {
        _invalidateSession(notifyParent: true);
      }
      return;
    }
    final requestHost = widget.originHost;
    final requestToken = widget.sessionToken;
    final input = await promptInput();
    if (!_isSessionCurrent) {
      _invalidateSession(notifyParent: true);
      return;
    }
    if (input == null) {
      return;
    }
    _setMutating(true);
    try {
      await mutate(input, requestHost, requestToken);
      if (_isOriginalSessionActive) {
        widget.onMutationSucceeded?.call();
      } else {
        _invalidateSession(notifyParent: true);
      }
      if (!mounted || !_isSessionCurrent) return;
      if (popCurrentPartitionOnSuccess) {
        defaultToast(context, "$actionLabel成功");
        Navigator.of(context).pop(0);
        return;
      }
      final reloaded = await _load();
      if (!mounted || !_isSessionCurrent) return;
      defaultToast(
        context,
        reloaded ? "$actionLabel成功" : "$actionLabel成功，但刷新收藏夹失败，请重试",
      );
    } on account.AccountSessionChangedException {
      _invalidateSession(notifyParent: true);
    } catch (e) {
      debugPrint(
        "Failed to $debugAction favorites partition: ${e.runtimeType}",
      );
      if (!mounted || !_isSessionCurrent) {
        _invalidateSession(notifyParent: true);
        return;
      }
      defaultToast(context, _partitionMutationErrorText(actionLabel, e));
    } finally {
      _setMutating(false);
    }
  }

  Future<void> _create() => _runPartitionMutation<String>(
    promptInput: () async {
      final name = await showDialog<String>(
        context: context,
        builder: (dialogContext) => _SessionGuardedTextInputDialog(
          title: "新建收藏夹",
          hint: "输入收藏夹名称",
          isSessionCurrent: () => _isSessionCurrent,
          onSessionInvalidated: () => _invalidateSession(notifyParent: true),
        ),
      );
      final trimmed = name?.trim() ?? '';
      return trimmed.isEmpty ? null : trimmed;
    },
    mutate: (name, requestHost, requestToken) =>
        account.createFavoritesPartition(
          host: requestHost,
          name: name,
          expectedSession: requestToken,
        ),
    actionLabel: "创建",
    debugAction: "create",
  );

  Future<void> _rename(FavoritesPartitionDto dto) =>
      _runPartitionMutation<String>(
        promptInput: () async {
          final name = await showDialog<String>(
            context: context,
            builder: (dialogContext) => _SessionGuardedTextInputDialog(
              title: "重命名收藏夹",
              initialValue: dto.name,
              hint: "输入新名称",
              isSessionCurrent: () => _isSessionCurrent,
              onSessionInvalidated: () =>
                  _invalidateSession(notifyParent: true),
            ),
          );
          final trimmed = name?.trim() ?? '';
          return trimmed.isEmpty || trimmed == dto.name ? null : trimmed;
        },
        mutate: (name, requestHost, requestToken) =>
            account.renameFavoritesPartition(
              host: requestHost,
              id: dto.id,
              name: name,
              expectedSession: requestToken,
            ),
        actionLabel: "修改",
        debugAction: "rename",
      );

  Future<void> _delete(FavoritesPartitionDto dto) =>
      _runPartitionMutation<bool>(
        promptInput: () async {
          final confirmed = await showDialog<bool>(
            context: context,
            builder: (dialogContext) => _SessionGuardedConfirmDialog(
              title: "删除收藏夹 ${ccConvert(dto.name)} ?",
              confirmLabel: "删除",
              isSessionCurrent: () => _isSessionCurrent,
              onSessionInvalidated: () =>
                  _invalidateSession(notifyParent: true),
            ),
          );
          return confirmed == true ? true : null;
        },
        mutate: (_, requestHost, requestToken) =>
            account.deleteFavoritesPartition(
              host: requestHost,
              id: dto.id,
              expectedSession: requestToken,
            ),
        actionLabel: "删除",
        debugAction: "delete",
        popCurrentPartitionOnSuccess: widget.currentPartitionId == dto.id,
      );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final maxHeight = MediaQuery.sizeOf(context).height * 0.75;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      "收藏夹",
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (!_sessionInvalidated)
                    IconButton(
                      icon: const Icon(Icons.refresh, size: 20),
                      tooltip: "刷新收藏夹",
                      onPressed: (_loading || _mutating) ? null : _load,
                    ),
                  IconButton(
                    icon: const Icon(Icons.close),
                    tooltip: "关闭",
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            if (_mutating && !_sessionInvalidated)
              const LinearProgressIndicator(
                key: favouriteManageWriteProgressKey,
                minHeight: 2,
              ),
            if (_sessionInvalidated)
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 24, 24, 20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text(
                      "当前分流或账号已切换，请关闭后重试",
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 12),
                    TextButton(
                      onPressed: () => Navigator.of(context).pop(),
                      child: const Text("关闭"),
                    ),
                  ],
                ),
              )
            else
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  padding: const EdgeInsets.only(bottom: 8),
                  children: [
                    ListTile(
                      enabled: !_mutating,
                      leading: const Icon(Icons.all_inbox),
                      title: const Text("全部"),
                      subtitle: const Text("所有收藏的漫画"),
                      selected: widget.currentPartitionId == 0,
                      trailing: widget.currentPartitionId == 0
                          ? Icon(
                              Icons.check,
                              size: 18,
                              color: theme.colorScheme.primary,
                            )
                          : null,
                      onTap: _mutating
                          ? null
                          : () {
                              if (!_isSessionCurrent) {
                                _invalidateSession(notifyParent: true);
                                return;
                              }
                              Navigator.of(context).pop(0);
                            },
                    ),
                    if (_loading)
                      const Padding(
                        padding: EdgeInsets.fromLTRB(16, 12, 16, 12),
                        child: Row(
                          children: [
                            SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                            SizedBox(width: 12),
                            Expanded(child: Text("正在载入收藏夹…")),
                          ],
                        ),
                      )
                    else if (_loadFailed)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              _partitionLoadErrorText(_loadError),
                              style: TextStyle(color: theme.colorScheme.error),
                            ),
                            const SizedBox(height: 8),
                            OutlinedButton.icon(
                              key: favouriteManageRetryButtonKey,
                              onPressed: _mutating ? null : _load,
                              icon: const Icon(Icons.refresh, size: 18),
                              label: const Text("重试"),
                            ),
                          ],
                        ),
                      )
                    else ...[
                      if (_hasLoaded && _partitions.isEmpty)
                        const Padding(
                          padding: EdgeInsets.fromLTRB(16, 12, 16, 8),
                          child: Text("暂无自定义收藏夹"),
                        ),
                      ..._partitions.map((p) {
                        final isActive = widget.currentPartitionId == p.id;
                        return ListTile(
                          enabled: !_mutating,
                          leading: Icon(
                            isActive
                                ? Icons.folder_rounded
                                : Icons.folder_outlined,
                          ),
                          title: CcText(
                            p.name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          selected: isActive,
                          onTap: _mutating
                              ? null
                              : () {
                                  if (!_isSessionCurrent) {
                                    _invalidateSession(notifyParent: true);
                                    return;
                                  }
                                  Navigator.of(context).pop(p.id);
                                },
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (isActive)
                                Padding(
                                  padding: const EdgeInsetsDirectional.only(
                                    end: 4,
                                  ),
                                  child: Icon(
                                    Icons.check,
                                    size: 18,
                                    color: theme.colorScheme.primary,
                                  ),
                                ),
                              PopupMenuButton<String>(
                                enabled: !_mutating,
                                tooltip: "管理收藏夹",
                                icon: const Icon(Icons.more_vert),
                                onSelected: (value) async {
                                  if (value == "rename") {
                                    await _rename(p);
                                    return;
                                  }
                                  if (value == "delete") {
                                    await _delete(p);
                                  }
                                },
                                itemBuilder: (context) => const [
                                  PopupMenuItem(
                                    value: "rename",
                                    child: Text("编辑名称"),
                                  ),
                                  PopupMenuItem(
                                    value: "delete",
                                    child: Text("删除收藏夹"),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        );
                      }),
                      if (_hasLoaded) ...[
                        const Divider(height: 1),
                        ListTile(
                          enabled: !_mutating,
                          leading: const Icon(Icons.add),
                          title: const Text("新建收藏夹"),
                          onTap: _mutating ? null : _create,
                        ),
                      ],
                    ],
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

mixin _SessionGuardedDialogMixin<T extends StatefulWidget> on State<T> {
  bool _sessionInvalidated = false;

  bool Function() get _isSessionCurrentCallback;
  VoidCallback? get _onSessionInvalidatedCallback;

  bool get _isCurrent => !_sessionInvalidated && _isSessionCurrentCallback();

  @override
  void initState() {
    super.initState();
    loginEvent.addListener(_onSessionChanged);
    hostEvent.addListener(_onSessionChanged);
  }

  @override
  void dispose() {
    loginEvent.removeListener(_onSessionChanged);
    hostEvent.removeListener(_onSessionChanged);
    super.dispose();
  }

  void _onSessionChanged() {
    if (!mounted) return;
    if (!_isSessionCurrentCallback()) {
      _sessionInvalidated = true;
      setState(() {});
    }
  }

  bool _ensureCurrentOrInvalidate() {
    if (_isCurrent) {
      return true;
    }
    setState(() {
      _sessionInvalidated = true;
    });
    _onSessionInvalidatedCallback?.call();
    return false;
  }
}

class _SessionGuardedTextInputDialog extends StatefulWidget {
  final String title;
  final String initialValue;
  final String hint;
  final bool Function() isSessionCurrent;
  final VoidCallback? onSessionInvalidated;

  const _SessionGuardedTextInputDialog({
    required this.title,
    this.initialValue = '',
    required this.hint,
    required this.isSessionCurrent,
    this.onSessionInvalidated,
  });

  @override
  State<_SessionGuardedTextInputDialog> createState() =>
      _SessionGuardedTextInputDialogState();
}

class _SessionGuardedTextInputDialogState
    extends State<_SessionGuardedTextInputDialog>
    with _SessionGuardedDialogMixin {
  late final TextEditingController _controller;

  @override
  bool Function() get _isSessionCurrentCallback => widget.isSessionCurrent;

  @override
  VoidCallback? get _onSessionInvalidatedCallback =>
      widget.onSessionInvalidated;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialValue);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isCurrent = _isCurrent;
    return AlertDialog(
      title: Text(widget.title),
      content: isCurrent
          ? SingleChildScrollView(
              child: ListBody(
                children: [
                  TextField(
                    controller: _controller,
                    decoration: InputDecoration(hintText: widget.hint),
                  ),
                ],
              ),
            )
          : const Text('当前分流或账号已切换，请关闭后重试'),
      actions: isCurrent
          ? <Widget>[
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('取消'),
              ),
              TextButton(
                onPressed: () {
                  if (!_ensureCurrentOrInvalidate()) {
                    return;
                  }
                  Navigator.of(context).pop(_controller.text);
                },
                child: const Text('确认'),
              ),
            ]
          : <Widget>[
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('关闭'),
              ),
            ],
    );
  }
}

class _SessionGuardedConfirmDialog extends StatefulWidget {
  final String title;
  final String confirmLabel;
  final bool Function() isSessionCurrent;
  final VoidCallback? onSessionInvalidated;

  const _SessionGuardedConfirmDialog({
    required this.title,
    required this.confirmLabel,
    required this.isSessionCurrent,
    this.onSessionInvalidated,
  });

  @override
  State<_SessionGuardedConfirmDialog> createState() =>
      _SessionGuardedConfirmDialogState();
}

class _SessionGuardedConfirmDialogState
    extends State<_SessionGuardedConfirmDialog>
    with _SessionGuardedDialogMixin {
  @override
  bool Function() get _isSessionCurrentCallback => widget.isSessionCurrent;

  @override
  VoidCallback? get _onSessionInvalidatedCallback =>
      widget.onSessionInvalidated;

  @override
  Widget build(BuildContext context) {
    final isCurrent = _isCurrent;
    return SimpleDialog(
      title: Text(widget.title),
      children: isCurrent
          ? [
              SimpleDialogOption(
                onPressed: () {
                  if (!_ensureCurrentOrInvalidate()) {
                    return;
                  }
                  Navigator.of(context).pop(true);
                },
                child: Text(widget.confirmLabel),
              ),
              SimpleDialogOption(
                onPressed: () => Navigator.of(context).pop(false),
                child: const Text('取消'),
              ),
            ]
          : [
              const Padding(
                padding: EdgeInsets.fromLTRB(24, 12, 24, 8),
                child: Text('当前分流或账号已切换，请关闭后重试'),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
                child: Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: TextButton(
                    onPressed: () => Navigator.of(context).pop(false),
                    child: const Text('关闭'),
                  ),
                ),
              ),
            ],
    );
  }
}
