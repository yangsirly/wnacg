import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/login_state.dart' as login_config;
import 'package:wnacg/lab/discover/discover_access.dart';
import 'package:wnacg/lab/discover/discover_filter.dart';
import 'package:wnacg/lab/discover/discover_matcher.dart';
import 'package:wnacg/lab/discover/discover_models.dart';
import 'package:wnacg/lab/discover/discover_screen.dart';
import 'package:wnacg/lab/discover/discover_store.dart';
import 'package:wnacg/lab/discover/feed_exclusions.dart';
import 'package:wnacg/lab/discover/recommend_preference_bridge.dart';
import 'package:wnacg/lab/recommend/comic_tag_cache.dart';
import 'package:wnacg/lab/recommend/discover_exclusion_bridge.dart';
import 'package:wnacg/lab/recommend/discovery_screen.dart';
import 'package:wnacg/lab/recommend/discovery_state_store.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_repository.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';
import 'package:wnacg/lab/share/reading_list_store.dart';
import 'package:wnacg/screens/browser_screen.dart';
import 'package:wnacg/screens/components/feed_exclusion_controller.dart';
import 'package:wnacg/screens/components/feed_exclusion_widgets.dart';
import 'package:wnacg/screens/search_screen.dart';

class _RejectNetwork extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      throw const SocketException('Direct network disabled in test');
}

class _MemoryRecommendKv implements RecommendKvStore {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String> read(String key) async => values[key] ?? '';

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }
}

class _StubLocalDataSource implements RecommendLocalDataSource {
  final RecommendLocalDataset dataset;

  _StubLocalDataSource(this.dataset);

  @override
  Future<RecommendLocalDataset> loadTaggedLocalData({
    int historyLimit = defaultRecommendHistoryLimit,
  }) async => dataset;
}

class _DummyFolderSource implements OfficialFolderSource {
  @override
  bool get isLoggedIn => false;

  @override
  String get sessionScopeKey => 'offline|none|';

  @override
  Future<List<FavoritesPartitionDto>> listFolders() async =>
      const <FavoritesPartitionDto>[];

  @override
  Future<FetchComicResult> fetchFolderPage(int folderId, int page) async =>
      FetchComicResult(
        comics: const <ComicSimple>[],
        currentPage: page,
        maxPage: page,
      );
}

http.Response _htmlResponse(String html) => http.Response.bytes(
  utf8.encode(html),
  200,
  headers: const <String, String>{'content-type': 'text/html; charset=utf-8'},
);

String _feedPageHtml(
  List<({int id, String title})> items, {
  int page = 1,
  int maxPage = 1,
  String? nextHref,
}) {
  final cards = StringBuffer();
  for (final item in items) {
    cards.write('''
<li class="gallary_item">
  <div class="pic_box"><a href="/photos-index-aid-${item.id}.html" title="${item.title}">
    <img src="/cover/${item.id}.webp" /></a></div>
  <div class="info"><div class="title"><a href="/photos-index-aid-${item.id}.html">${item.title}</a></div></div>
</li>''');
  }
  final paginator = StringBuffer('<span class="thispage">$page</span>');
  if (maxPage > page) {
    paginator.write('<a href="?page=$maxPage">$maxPage</a>');
  }
  if (nextHref != null) {
    paginator.write('<span class="next"><a href="$nextHref">後頁&gt;</a></span>');
  }
  return '''
<html><body>
<div class="gallary_wrap"><ul class="cc">$cards</ul></div>
<div class="paginator">$paginator</div>
</body></html>''';
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() predicate, {
  int maxTicks = 40,
}) async {
  for (var i = 0; i < maxTicks; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
    if (predicate()) {
      return;
    }
  }
}

void main() {
  HttpOverrides? originalOverrides;

  setUp(() {
    originalOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectNetwork();
    host_config.host = host_config.defaultSiteHost;
    cache.configureImageCacheForTest(
      httpClientFactory: () =>
          throw const SocketException('Offline cover fixture'),
    );
    discoverStore.clear();
    discoverFilterMetadata.clear();
    discoverFeedRuleCache.clear();
    discoverMatcherProvider.resetForTest(assetLoader: (_) async => '');
    resetDiscoverAccessForTest();
    resetDiscoverFeedExclusionsForTest();
    resetDiscoverForTest();
    resetRecommendPreferenceBridgeForTest();
    resetDiscoverExclusionBridgeForTest();
  });

  tearDown(() {
    site.setSiteHttpClient(null);
    site.closeSiteHttpClient();
    cache.resetImageCacheForTest();
    HttpOverrides.global = originalOverrides;
    discoverStore.clear();
    discoverFilterMetadata.clear();
    discoverFeedRuleCache.clear();
    resetDiscoverAccessForTest();
    resetDiscoverFeedExclusionsForTest();
    resetDiscoverForTest();
    resetRecommendPreferenceBridgeForTest();
    resetDiscoverExclusionBridgeForTest();
  });

  group('Solution 1: Unified exclusions on BrowserScreen & SearchScreen', () {
    testWidgets(
      'BrowserScreen tag route applies saved exclusions, exempts exact browsed tag, and resets show-all on host change',
      (tester) async {
        configureDiscoverAccessForTest(initialEnabled: false, markLoaded: true);
        configureDiscoverFeedExclusionsForTest(
          initialOptIn: false,
          markLoaded: true,
        );

        final recStore = RecommendStore(kv: _MemoryRecommendKv());
        await recStore.setEnabled(true);
        await recStore.saveImportedTags(
          orderedTags: const <String>[],
          excludedTags: const <String>['純愛', '重口'],
        );
        await recStore.setFeedback(
          workId: 302,
          vote: TagFeedbackVote.dislike,
          tags: const <String>['純愛'],
        );
        final discoveryStateStore = DiscoveryStateStore(
          kv: _MemoryRecommendKv(),
        );
        await discoveryStateStore.dismiss(const <int>[301]);

        final recController = TagRecommendController(
          store: recStore,
          localDataSource: _StubLocalDataSource(RecommendLocalDataset.empty),
          folderSource: _DummyFolderSource(),
          engine: TagRecommendationEngine(),
        );
        addTearDown(recController.dispose);

        configureRecommendPreferenceBridgeForTest(
          RecommendPreferenceBridge(
            controller: recController,
            discoveryStateStore: discoveryStateStore,
            sessionReader: () => BridgeSessionSnapshot(
              origin: host_config.host,
              isLoggedIn: false,
              loginSessionVersion: 0,
            ),
            subscribeGlobalEvents: false,
          ),
        );

        discoverFilterMetadata.setBridgedNeedsMetadata(true);
        for (final origin in <String>[
          host_config.defaultSiteHost,
          'https://www.wnacg.site',
        ]) {
          discoverFilterMetadata.recordFetchedDetail(
            enabled: true,
            origin: origin,
            comicId: 301,
            metadata: const DiscoverDetailMetadata(tags: <String>['純愛']),
          );
          discoverFilterMetadata.recordFetchedDetail(
            enabled: true,
            origin: origin,
            comicId: 302,
            metadata: const DiscoverDetailMetadata(tags: <String>['純愛']),
          );
          discoverFilterMetadata.recordFetchedDetail(
            enabled: true,
            origin: origin,
            comicId: 303,
            metadata: const DiscoverDetailMetadata(tags: <String>['純愛', '重口']),
          );
          discoverFilterMetadata.recordFetchedDetail(
            enabled: true,
            origin: origin,
            comicId: 304,
            metadata: const DiscoverDetailMetadata(tags: <String>['純愛']),
          );
        }

        site.setSiteHttpClient(
          MockClient((request) async {
            return _htmlResponse(
              _feedPageHtml(const [
                (id: 301, title: '已忽略纯爱本'),
                (id: 302, title: '不喜欢纯爱本'),
                (id: 303, title: '重口纯爱本'),
                (id: 304, title: '正常纯爱本'),
              ]),
            );
          }),
        );

        await tester.pumpWidget(
          const MaterialApp(home: BrowserScreen(tag: '純愛')),
        );
        await _pumpUntil(
          tester,
          () => find.text('正常纯爱本').evaluate().isNotEmpty,
        );
        await tester.pumpAndSettle();

        // Exact browsed tag '純愛' is exempted, while dismissed/disliked works
        // and other blocked tags ('重口') remain hidden.
        expect(find.text('已忽略纯爱本'), findsNothing);
        expect(find.text('不喜欢纯爱本'), findsNothing);
        expect(find.text('重口纯爱本'), findsNothing);
        expect(find.text('正常纯爱本'), findsOneWidget);
        expect(find.text('已隐藏 3 项'), findsOneWidget);
        expect(find.byKey(feedExclusionPreferencesButtonKey), findsOneWidget);

        // Temporary show-all reveals hidden cards.
        await tester.tap(find.text('查看全部'));
        await tester.pumpAndSettle();
        expect(find.text('已忽略纯爱本'), findsOneWidget);
        expect(find.text('重口纯爱本'), findsOneWidget);
        expect(find.text('恢复过滤'), findsOneWidget);

        // Host change resets temporary show-all automatically.
        host_config.host = 'https://www.wnacg.site';
        host_config.hostEvent.value++;
        await _pumpUntil(
          tester,
          () =>
              find.text('正常纯爱本').evaluate().isNotEmpty &&
              find.text('查看全部').evaluate().isNotEmpty,
        );
        await tester.pumpAndSettle();

        expect(find.text('已忽略纯爱本'), findsNothing);
        expect(find.text('重口纯爱本'), findsNothing);
        expect(find.text('正常纯爱本'), findsOneWidget);
        expect(find.text('查看全部'), findsOneWidget);
      },
    );

    testWidgets(
      'BrowserScreen tag route shows FeedExclusionEmptyView when all loaded items are hidden',
      (tester) async {
        configureDiscoverAccessForTest(initialEnabled: false, markLoaded: true);
        configureDiscoverFeedExclusionsForTest(
          initialOptIn: false,
          markLoaded: true,
        );

        final recStore = RecommendStore(kv: _MemoryRecommendKv());
        await recStore.setEnabled(true);
        final discoveryStateStore = DiscoveryStateStore(
          kv: _MemoryRecommendKv(),
        );
        await discoveryStateStore.dismiss(const <int>[311, 312]);

        final recController = TagRecommendController(
          store: recStore,
          localDataSource: _StubLocalDataSource(RecommendLocalDataset.empty),
          folderSource: _DummyFolderSource(),
          engine: TagRecommendationEngine(),
        );
        addTearDown(recController.dispose);

        configureRecommendPreferenceBridgeForTest(
          RecommendPreferenceBridge(
            controller: recController,
            discoveryStateStore: discoveryStateStore,
            sessionReader: () => BridgeSessionSnapshot(
              origin: host_config.host,
              isLoggedIn: false,
              loginSessionVersion: 0,
            ),
            subscribeGlobalEvents: false,
          ),
        );

        site.setSiteHttpClient(
          MockClient((request) async {
            return _htmlResponse(
              _feedPageHtml(const [
                (id: 311, title: '全隐藏一'),
                (id: 312, title: '全隐藏二'),
              ], maxPage: 2),
            );
          }),
        );

        await tester.pumpWidget(
          const MaterialApp(home: BrowserScreen(tag: '短篇')),
        );
        await _pumpUntil(
          tester,
          () => find.byKey(feedExclusionEmptyViewKey).evaluate().isNotEmpty,
        );
        await tester.pumpAndSettle();

        expect(find.byKey(feedExclusionEmptyViewKey), findsOneWidget);
        expect(find.byKey(feedExclusionEmptyShowAllKey), findsOneWidget);
        expect(find.byKey(feedExclusionEmptyLoadNextKey), findsOneWidget);

        await tester.tap(find.byKey(feedExclusionEmptyShowAllKey));
        await tester.pumpAndSettle();

        expect(find.text('全隐藏一'), findsOneWidget);
        expect(find.text('全隐藏二'), findsOneWidget);
      },
    );

    testWidgets(
      'BrowserScreen uploader route applies saved exclusions and preserves sequential pagination',
      (tester) async {
        configureDiscoverAccessForTest(initialEnabled: false, markLoaded: true);
        configureDiscoverFeedExclusionsForTest(
          initialOptIn: false,
          markLoaded: true,
        );

        final recStore = RecommendStore(kv: _MemoryRecommendKv());
        await recStore.setEnabled(true);
        await recStore.saveImportedTags(
          orderedTags: const <String>[],
          excludedTags: const <String>['重口'],
        );
        final discoveryStateStore = DiscoveryStateStore(
          kv: _MemoryRecommendKv(),
        );
        await discoveryStateStore.dismiss(const <int>[401]);

        final recController = TagRecommendController(
          store: recStore,
          localDataSource: _StubLocalDataSource(RecommendLocalDataset.empty),
          folderSource: _DummyFolderSource(),
          engine: TagRecommendationEngine(),
        );
        addTearDown(recController.dispose);

        configureRecommendPreferenceBridgeForTest(
          RecommendPreferenceBridge(
            controller: recController,
            discoveryStateStore: discoveryStateStore,
            sessionReader: () => BridgeSessionSnapshot(
              origin: host_config.host,
              isLoggedIn: false,
              loginSessionVersion: 0,
            ),
            subscribeGlobalEvents: false,
          ),
        );

        discoverFilterMetadata.setBridgedNeedsMetadata(true);
        discoverFilterMetadata.recordFetchedDetail(
          enabled: true,
          origin: host_config.defaultSiteHost,
          comicId: 403,
          metadata: const DiscoverDetailMetadata(tags: <String>['重口']),
        );

        final requestedPaths = <String>[];
        site.setSiteHttpClient(
          MockClient((request) async {
            requestedPaths.add(request.url.path);
            if (request.url.path == '/albums-user-uid-42.html') {
              return _htmlResponse(
                _feedPageHtml(
                  const [
                    (id: 401, title: '上传者忽略本'),
                    (id: 402, title: '上传者第一页保留本'),
                  ],
                  page: 1,
                  maxPage: 2,
                  nextHref: '/albums-index-page-2-user-uid-42.html',
                ),
              );
            }
            if (request.url.path == '/albums-index-page-2-user-uid-42.html') {
              return _htmlResponse(
                _feedPageHtml(
                  const [
                    (id: 403, title: '上传者重口本'),
                    (id: 404, title: '上传者第二页保留本'),
                  ],
                  page: 2,
                  maxPage: 2,
                ),
              );
            }
            return http.Response('not found', 404);
          }),
        );

        const uploader = Uploader(
          name: '测试作者',
          uid: '42',
          listPath: '/albums-user-uid-42.html',
        );
        await tester.pumpWidget(
          const MaterialApp(home: BrowserScreen(uploader: uploader)),
        );
        await _pumpUntil(
          tester,
          () => find.text('上传者第一页保留本').evaluate().isNotEmpty,
        );
        await tester.pumpAndSettle();

        expect(requestedPaths, contains('/albums-user-uid-42.html'));
        expect(find.text('上传者忽略本'), findsNothing);
        expect(find.text('上传者第一页保留本'), findsOneWidget);
        expect(find.text('已隐藏 1 项'), findsOneWidget);
      },
    );

    testWidgets(
      'SearchScreen composes manual -tag with saved exclusions without double-counting, exempts positive query, and updates in memory',
      (tester) async {
        configureDiscoverAccessForTest(initialEnabled: false, markLoaded: true);
        configureDiscoverFeedExclusionsForTest(
          initialOptIn: false,
          markLoaded: true,
        );

        final recStore = RecommendStore(kv: _MemoryRecommendKv());
        await recStore.setEnabled(true);
        await recStore.saveImportedTags(
          orderedTags: const <String>[],
          excludedTags: const <String>['純愛', '重口'],
        );
        await recStore.setFeedback(
          workId: 502,
          vote: TagFeedbackVote.dislike,
          tags: const <String>['重口'],
        );
        final discoveryStateStore = DiscoveryStateStore(
          kv: _MemoryRecommendKv(),
        );
        await discoveryStateStore.dismiss(const <int>[501]);

        final recController = TagRecommendController(
          store: recStore,
          localDataSource: _StubLocalDataSource(RecommendLocalDataset.empty),
          folderSource: _DummyFolderSource(),
          engine: TagRecommendationEngine(),
        );
        addTearDown(recController.dispose);

        configureRecommendPreferenceBridgeForTest(
          RecommendPreferenceBridge(
            controller: recController,
            discoveryStateStore: discoveryStateStore,
            sessionReader: () => BridgeSessionSnapshot(
              origin: host_config.host,
              isLoggedIn: false,
              loginSessionVersion: 0,
            ),
            subscribeGlobalEvents: false,
          ),
        );

        final tagCache = ComicTagCache(kv: _MemoryRecommendKv());
        await tagCache.putMetadataBatch(host_config.defaultSiteHost, const <
          int,
          ({List<String> tags, int? pageCount, int? favoriteCount})
        >{
          501: (tags: <String>['純愛'], pageCount: null, favoriteCount: null),
          502: (tags: <String>['重口'], pageCount: null, favoriteCount: null),
          504: (tags: <String>['純愛'], pageCount: null, favoriteCount: null),
        });

        var fetchCount = 0;
        site.setSiteHttpClient(
          MockClient((request) async {
            fetchCount++;
            return _htmlResponse(
              _feedPageHtml(const [
                (id: 501, title: '搜索忽略本'),
                (id: 502, title: '搜索重口重叠本'),
                (id: 503, title: '搜索触手手动排除本'),
                (id: 504, title: '搜索纯爱保留本'),
              ]),
            );
          }),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: SearchScreen(
              keyword: '純愛 -重口 -触手',
              recommendController: recController,
              tagCache: tagCache,
            ),
          ),
        );
        await _pumpUntil(
          tester,
          () => find.text('搜索纯爱保留本').evaluate().isNotEmpty,
        );
        await tester.pumpAndSettle();

        final initialFetchCount = fetchCount;
        // 501 (dismissed), 502 (disliked + manual -重口), 503 (manual -触手)
        // are hidden; 504 is visible because positive query '純愛' exempts the
        // exact blocked tag '純愛'. Total hidden count is 3 (no double-count).
        expect(find.text('搜索忽略本'), findsNothing);
        expect(find.text('搜索重口重叠本'), findsNothing);
        expect(find.text('搜索触手手动排除本'), findsNothing);
        expect(find.text('搜索纯爱保留本'), findsOneWidget);
        expect(find.text('已隐藏 3 项'), findsOneWidget);
        expect(find.byKey(feedExclusionPreferencesButtonKey), findsOneWidget);

        // Toggle show-all reveals hidden cards.
        await tester.tap(find.text('查看全部'));
        await tester.pumpAndSettle();
        expect(find.text('搜索忽略本'), findsOneWidget);
        expect(find.text('搜索触手手动排除本'), findsOneWidget);
        expect(find.text('恢复过滤'), findsOneWidget);

        // Restore filtering before testing live in-memory dismissal.
        await tester.tap(find.text('恢复过滤'));
        await tester.pumpAndSettle();
        expect(find.text('搜索忽略本'), findsNothing);

        // Dismiss the remaining visible item 504 externally -> updates
        // immediately in memory with ZERO extra network requests and shows
        // ComicFilterEmptyView (manual exclusion active).
        await tester.runAsync(() async {
          await discoveryStateStore.dismiss(const <int>[504]);
        });
        await _pumpUntil(
          tester,
          () => find.byType(ComicFilterEmptyView).evaluate().isNotEmpty,
        );
        await tester.pumpAndSettle();

        expect(fetchCount, initialFetchCount);
        expect(find.text('搜索纯爱保留本'), findsNothing);
        expect(find.byType(ComicFilterEmptyView), findsOneWidget);
        expect(find.text('已隐藏 4 项'), findsOneWidget);
      },
    );

    testWidgets(
      'SearchScreen with only saved exclusions renders FeedExclusionEmptyView when all results are hidden',
      (tester) async {
        configureDiscoverAccessForTest(initialEnabled: false, markLoaded: true);
        configureDiscoverFeedExclusionsForTest(
          initialOptIn: false,
          markLoaded: true,
        );

        final recStore = RecommendStore(kv: _MemoryRecommendKv());
        await recStore.setEnabled(true);
        final discoveryStateStore = DiscoveryStateStore(
          kv: _MemoryRecommendKv(),
        );
        await discoveryStateStore.dismiss(const <int>[551, 552]);

        final recController = TagRecommendController(
          store: recStore,
          localDataSource: _StubLocalDataSource(RecommendLocalDataset.empty),
          folderSource: _DummyFolderSource(),
          engine: TagRecommendationEngine(),
        );
        addTearDown(recController.dispose);

        configureRecommendPreferenceBridgeForTest(
          RecommendPreferenceBridge(
            controller: recController,
            discoveryStateStore: discoveryStateStore,
            sessionReader: () => BridgeSessionSnapshot(
              origin: host_config.host,
              isLoggedIn: false,
              loginSessionVersion: 0,
            ),
            subscribeGlobalEvents: false,
          ),
        );

        site.setSiteHttpClient(
          MockClient((request) async {
            return _htmlResponse(
              _feedPageHtml(const [
                (id: 551, title: '搜索全隐藏一'),
                (id: 552, title: '搜索全隐藏二'),
              ]),
            );
          }),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: SearchScreen(
              keyword: '测试',
              recommendController: recController,
              tagCache: ComicTagCache(kv: _MemoryRecommendKv()),
            ),
          ),
        );
        await _pumpUntil(
          tester,
          () => find.byKey(feedExclusionEmptyViewKey).evaluate().isNotEmpty,
        );
        await tester.pumpAndSettle();

        expect(find.byKey(feedExclusionEmptyViewKey), findsOneWidget);
        expect(find.byKey(feedExclusionEmptyShowAllKey), findsOneWidget);

        await tester.tap(find.byKey(feedExclusionEmptyShowAllKey));
        await tester.pumpAndSettle();
        expect(find.text('搜索全隐藏一'), findsOneWidget);
        expect(find.text('搜索全隐藏二'), findsOneWidget);
      },
    );
  });

  group('Solution 2: Reactive Exclusion Bridges & Completion Hydration', () {
    test(
      'RecommendPreferenceBridge notifies on LoginState.logging -> success, deduplicates identical signals, and disposes cleanly',
      () async {
        final recStore = RecommendStore(kv: _MemoryRecommendKv());
        await recStore.setEnabled(true);
        await recStore.saveImportedTags(
          orderedTags: const <String>[],
          excludedTags: const <String>['重口'],
        );
        final discoveryStateStore = DiscoveryStateStore(
          kv: _MemoryRecommendKv(),
        );
        await discoveryStateStore.dismiss(const <int>[701]);

        final recController = TagRecommendController(
          store: recStore,
          localDataSource: _StubLocalDataSource(RecommendLocalDataset.empty),
          folderSource: _DummyFolderSource(),
          engine: TagRecommendationEngine(),
        );
        addTearDown(recController.dispose);

        var verifying = true;
        var loggedIn = false;
        var accountScope = 'acct-1';
        var loginVersion = 1;

        final bridge = RecommendPreferenceBridge(
          controller: recController,
          discoveryStateStore: discoveryStateStore,
          sessionReader: () => BridgeSessionSnapshot(
            origin: host_config.defaultSiteHost,
            isLoggedIn: loggedIn,
            loginSessionVersion: loginVersion,
            accountScope: loggedIn ? accountScope : null,
            isVerifying: verifying,
          ),
          subscribeGlobalEvents: true,
        );

        var notifications = 0;
        bridge.changes.addListener(() => notifications++);

        // While LoginState.logging, bridge fails closed without latching suspension.
        final duringLogging = await bridge.loadForFiltering();
        expect(duringLogging.isEmpty, isTrue);

        // Rapid identical loginEvent signals are deduplicated.
        final beforeDup = notifications;
        login_config.loginEvent.value++;
        login_config.loginEvent.value++;
        expect(notifications, beforeDup);

        // Transition logging -> success notifies once and unlocks bridged exclusions.
        verifying = false;
        loggedIn = true;
        login_config.loginEvent.value++;
        expect(notifications, beforeDup + 1);

        final afterSuccess = await bridge.loadForFiltering();
        expect(afterSuccess.active, isTrue);
        expect(afterSuccess.excludedTags, contains('重口'));
        expect(afterSuccess.dismissedWorkIds, contains(701));

        // External DiscoveryStateStore dismissal notifies bridge listeners.
        final beforeDismiss = notifications;
        await discoveryStateStore.dismiss(const <int>[702]);
        expect(notifications, greaterThan(beforeDismiss));

        // Disposal unregisters all listeners cleanly.
        bridge.dispose();
        final afterDispose = notifications;
        loginVersion = 2;
        accountScope = 'acct-2';
        login_config.loginEvent.value++;
        host_config.hostEvent.value++;
        await discoveryStateStore.dismiss(const <int>[703]);
        expect(notifications, afterDispose);
      },
    );

    test(
      'FeedExclusionController automatically refreshes when RecommendPreferenceBridge transitions logging -> success',
      () async {
        configureDiscoverAccessForTest(initialEnabled: false, markLoaded: true);
        configureDiscoverFeedExclusionsForTest(
          initialOptIn: false,
          markLoaded: true,
        );

        final recStore = RecommendStore(kv: _MemoryRecommendKv());
        await recStore.setEnabled(true);
        final discoveryStateStore = DiscoveryStateStore(
          kv: _MemoryRecommendKv(),
        );
        await discoveryStateStore.dismiss(const <int>[801]);

        final recController = TagRecommendController(
          store: recStore,
          localDataSource: _StubLocalDataSource(RecommendLocalDataset.empty),
          folderSource: _DummyFolderSource(),
          engine: TagRecommendationEngine(),
        );
        addTearDown(recController.dispose);

        var verifying = true;
        var loggedIn = false;
        final bridge = RecommendPreferenceBridge(
          controller: recController,
          discoveryStateStore: discoveryStateStore,
          sessionReader: () => BridgeSessionSnapshot(
            origin: host_config.defaultSiteHost,
            isLoggedIn: loggedIn,
            loginSessionVersion: 1,
            accountScope: loggedIn ? 'acct-auto' : null,
            isVerifying: verifying,
          ),
          subscribeGlobalEvents: true,
        );
        addTearDown(bridge.dispose);

        final controller = FeedExclusionController(
          source: DiscoverSource.updates,
          recommendController: recController,
          preferenceBridge: bridge,
          ensureMatcherLoaded: () async => discoverMatcherProvider.current,
        );
        addTearDown(controller.dispose);

        const comics = <ComicSimple>[
          ComicSimple(id: 801, cover: '', title: '待隐藏作品', favouriteId: 0),
          ComicSimple(id: 802, cover: '', title: '保留作品', favouriteId: 0),
        ];

        await controller.preparePage(
          origin: host_config.defaultSiteHost,
          scopeKey: 'updates',
          comics: comics,
        );
        controller.syncLoadedItems(
          'updates',
          comics,
          origin: host_config.defaultSiteHost,
        );
        expect(controller.hiddenCountFor('updates'), 0);

        // Transition logging -> success without manual refresh.
        verifying = false;
        loggedIn = true;
        login_config.loginEvent.value++;
        await Future<void>.delayed(const Duration(milliseconds: 50));

        expect(controller.hiddenCountFor('updates'), 1);
        expect(controller.isComicExcluded('updates', comics.first), isTrue);
        expect(controller.isComicExcluded('updates', comics.last), isFalse);
      },
    );

    test(
      'DiscoverExclusionBridge notifies reactively, gates completion hydration strictly on DiscoverRuleTarget.completed, bounds cache, and clears on scope change',
      () async {
        configureDiscoverAccessForTest(initialEnabled: true, markLoaded: true);

        var activeRules = DiscoverRuleSet(const <DiscoverRule>[
          DiscoverRule(
            id: 'r1',
            kind: DiscoverRuleKind.exclude,
            keyword: '重口',
            target: DiscoverRuleTarget.title,
          ),
        ]);
        var origin = host_config.defaultSiteHost;
        var accountScope = 'acct-a';
        var historyCalls = 0;

        final bridge = DiscoverExclusionBridge(
          ruleRepositoryReader: () => DiscoverRuleRepository(
            readProperty: (_) async => activeRules.encodeJson(),
            writeProperty: (_, _) async {},
          ),
          discoverEnabledReader: () => discoverEnabled.value,
          ensureDiscoverEnabledLoaded: () async => discoverEnabled.value,
          accountScopeReader: () => accountScope,
          originReader: () => origin,
          readHistory: (reqOrigin, ids) async {
            historyCalls++;
            const titles = <int, String>{901: '完结作品', 902: '未完作品', 903: '第三作品'};
            return <int, DiscoverReadingEvidence>{
              for (final id in ids)
                id: id == 901
                    ? DiscoverReadingEvidence(
                        20,
                        totalPages: 20,
                        title: titles[id] ?? '',
                      )
                    : DiscoverReadingEvidence(
                        3,
                        totalPages: 20,
                        title: titles[id] ?? '',
                      ),
            };
          },
          maxCompletionCacheEntries: 2,
          subscribeGlobalEvents: true,
        );

        var notifications = 0;
        bridge.changes.addListener(() => notifications++);

        // 1. Without DiscoverRuleTarget.completed, 0 SQL queries are executed.
        final withoutCompleted = await bridge.load();
        expect(withoutCompleted.hasExclusions, isTrue);
        expect(withoutCompleted.needsCompletionMetadata, isFalse);

        final comics = const <ComicSimple>[
          ComicSimple(id: 901, cover: '', title: '完结作品', favouriteId: 0),
          ComicSimple(id: 902, cover: '', title: '未完作品', favouriteId: 0),
          ComicSimple(id: 903, cover: '', title: '第三作品', favouriteId: 0),
        ];
        await bridge.hydrateCompletionForComics(
          origin: origin,
          comics: comics,
          exclusions: withoutCompleted,
        );
        expect(bridge.lookupCompleted(origin, 901), isNull);
        expect(historyCalls, 0);

        // 2. Adding a completed rule + invalidating cache notifies listeners.
        activeRules = DiscoverRuleSet(const <DiscoverRule>[
          DiscoverRule(
            id: 'c1',
            kind: DiscoverRuleKind.exclude,
            keyword: 'completed',
            target: DiscoverRuleTarget.completed,
          ),
        ]);
        final beforeInvalidate = notifications;
        discoverFeedRuleCache.invalidate(DiscoverSource.updates);
        expect(notifications, beforeInvalidate + 1);

        final withCompleted = await bridge.load();
        expect(withCompleted.needsCompletionMetadata, isTrue);

        // 3. Hydrates completion via readHistory, caches bounded LRU, and skips
        // cached IDs on subsequent calls.
        await bridge.hydrateCompletionForComics(
          origin: origin,
          comics: comics.take(2),
          exclusions: withCompleted,
        );
        expect(historyCalls, 1);
        expect(bridge.lookupCompleted(origin, 901), isTrue);
        expect(bridge.lookupCompleted(origin, 902), isFalse);

        // Already cached -> 0 extra SQL calls.
        await bridge.hydrateCompletionForComics(
          origin: origin,
          comics: comics.take(2),
          exclusions: withCompleted,
        );
        expect(historyCalls, 1);

        // Bound of 2 evicts oldest (901) when 903 is hydrated.
        await bridge.hydrateCompletionForComics(
          origin: origin,
          comics: <ComicSimple>[comics[2]],
          exclusions: withCompleted,
        );
        expect(historyCalls, 2);
        expect(bridge.lookupCompleted(origin, 901), isNull);
        expect(bridge.lookupCompleted(origin, 903), isFalse);

        // 4. Origin/account change notifies once (deduplicated) and clears cache.
        final beforeScope = notifications;
        accountScope = 'acct-b';
        login_config.loginEvent.value++;
        login_config.loginEvent.value++;
        expect(notifications, beforeScope + 1);
        expect(bridge.lookupCompleted(origin, 903), isNull);

        // 5. Disabling discoverEnabled notifies and disposal stops notifications.
        final beforeDisable = notifications;
        discoverEnabled.value = false;
        expect(notifications, beforeDisable + 1);

        bridge.dispose();
        final afterDispose = notifications;
        discoverEnabled.value = true;
        discoverFeedRuleCache.invalidate(DiscoverSource.updates);
        host_config.hostEvent.value++;
        expect(notifications, afterDispose);
      },
    );

    testWidgets(
      'DiscoverScreen hides newly dismissed work immediately while mounted when DiscoveryStateStore.dismiss fires externally',
      (tester) async {
        const origin = 'https://www.wnacg.buzz';
        host_config.host = origin;
        configureDiscoverAccessForTest(initialEnabled: true, markLoaded: true);
        resetDiscoverForTest(
          ruleRepository: DiscoverRuleRepository(
            readProperty: (_) async => DiscoverRuleSet.empty.encodeJson(),
            writeProperty: (_, _) async {},
          ),
        );

        final recStore = RecommendStore(kv: _MemoryRecommendKv());
        await recStore.setEnabled(true);
        final recController = TagRecommendController(
          store: recStore,
          localDataSource: _StubLocalDataSource(RecommendLocalDataset.empty),
          folderSource: _DummyFolderSource(),
          engine: TagRecommendationEngine(),
        );
        addTearDown(recController.dispose);

        final discoveryStateStore = DiscoveryStateStore(
          kv: _MemoryRecommendKv(),
        );
        configureRecommendPreferenceBridgeForTest(
          RecommendPreferenceBridge(
            controller: recController,
            discoveryStateStore: discoveryStateStore,
            sessionReader: () => const BridgeSessionSnapshot(
              origin: origin,
              isLoggedIn: false,
              loginSessionVersion: 0,
            ),
            subscribeGlobalEvents: false,
          ),
        );

        discoverStore.recordLoadedPage(
          origin: origin,
          source: DiscoverSource.updates,
          channelKey: 'all',
          channelLabel: '全部更新',
          page: 1,
          result: FetchComicResult(
            comics: const <ComicSimple>[
              ComicSimple(id: 911, cover: '', title: '实时忽略本', favouriteId: 0),
              ComicSimple(id: 912, cover: '', title: '实时保留本', favouriteId: 0),
            ],
            currentPage: 1,
            maxPage: 1,
          ),
        );

        await tester.pumpWidget(const MaterialApp(home: DiscoverScreen()));
        await tester.pumpAndSettle();
        expect(find.text('实时忽略本'), findsOneWidget);
        expect(find.text('实时保留本'), findsOneWidget);

        // External dismissal while DiscoverScreen remains mounted hides 911 immediately.
        await tester.runAsync(() async {
          await discoveryStateStore.dismiss(const <int>[911]);
        });
        await _pumpUntil(tester, () => find.text('实时忽略本').evaluate().isEmpty);
        await tester.pumpAndSettle();

        expect(find.text('实时忽略本'), findsNothing);
        expect(find.text('实时保留本'), findsOneWidget);
      },
    );

    testWidgets(
      'RecommendDiscoveryScreen prunes mounted picks on external dismiss and live Discover rule edits, and gates completion hydration',
      (tester) async {
        configureDiscoverAccessForTest(initialEnabled: true, markLoaded: true);

        var activeRules = DiscoverRuleSet(const <DiscoverRule>[
          DiscoverRule(
            id: 'c1',
            kind: DiscoverRuleKind.exclude,
            keyword: 'completed',
            target: DiscoverRuleTarget.completed,
          ),
        ]);
        var historyCalls = 0;

        final discoverBridge = DiscoverExclusionBridge(
          ruleRepositoryReader: () => DiscoverRuleRepository(
            readProperty: (_) async => activeRules.encodeJson(),
            writeProperty: (_, _) async {},
          ),
          discoverEnabledReader: () => discoverEnabled.value,
          ensureDiscoverEnabledLoaded: () async => discoverEnabled.value,
          accountScopeReader: () => 'guest',
          originReader: () => host_config.defaultSiteHost,
          readHistory: (origin, ids) async {
            historyCalls++;
            return const <int, DiscoverReadingEvidence>{
              601: DiscoverReadingEvidence(20, totalPages: 20, title: '已读完隐藏本'),
              602: DiscoverReadingEvidence(3, totalPages: 20, title: '未读完保留本'),
            };
          },
          subscribeGlobalEvents: true,
        );
        addTearDown(discoverBridge.dispose);

        final recStore = RecommendStore(kv: _MemoryRecommendKv());
        await recStore.setEnabled(true);
        await recStore.saveImportedTags(
          orderedTags: const <String>['純愛'],
          excludedTags: const <String>[],
        );
        final recController = TagRecommendController(
          store: recStore,
          localDataSource: _StubLocalDataSource(RecommendLocalDataset.empty),
          folderSource: _DummyFolderSource(),
          engine: TagRecommendationEngine(),
        );
        await recController.loadView();
        addTearDown(recController.dispose);

        final stateStore = DiscoveryStateStore(kv: _MemoryRecommendKv());
        final modeStore = DiscoveryModePreferenceStore(
          kv: _MemoryRecommendKv(),
        );
        await modeStore.save(false);

        await tester.pumpWidget(
          MaterialApp(
            home: RecommendDiscoveryScreen(
              controller: recController,
              stateStoreForTest: stateStore,
              modePreferenceStoreForTest: modeStore,
              tagCacheForTest: ComicTagCache(kv: _MemoryRecommendKv()),
              currentSiteOriginForTest: () => host_config.defaultSiteHost,
              discoverExclusionBridgeForTest: discoverBridge,
              readingListStoreForTest: ReadingListStore(
                read: (_) async => null,
                write: (_, _) async {},
              ),
              watchedArtistsForTest: () => const [],
              tagPageLoaderForTest: (tag, page) async => FetchComicResult(
                comics: const <ComicSimple>[
                  ComicSimple(
                    id: 601,
                    cover: '',
                    title: '已读完隐藏本',
                    favouriteId: 0,
                  ),
                  ComicSimple(
                    id: 602,
                    cover: '',
                    title: '未读完保留本',
                    favouriteId: 0,
                  ),
                  ComicSimple(
                    id: 603,
                    cover: '',
                    title: '未知进度保留本',
                    favouriteId: 0,
                  ),
                  ComicSimple(
                    id: 604,
                    cover: '',
                    title: '待规则排除本',
                    favouriteId: 0,
                  ),
                ],
                currentPage: 1,
                maxPage: 1,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(discoverySearchButtonKey));
        await _pumpUntil(
          tester,
          () => find.text('未读完保留本').evaluate().isNotEmpty,
        );
        await tester.pumpAndSettle();

        // Completed rule hydrated local history and excluded confirmed-completed
        // 601 while retaining in-progress 602 and unknown-progress 603.
        expect(historyCalls, greaterThan(0));
        expect(find.text('已读完隐藏本'), findsNothing);
        expect(find.text('未读完保留本'), findsOneWidget);
        expect(find.text('未知进度保留本'), findsOneWidget);
        expect(find.text('待规则排除本'), findsOneWidget);

        // Live Discover rule edit + cache invalidation prunes 604 immediately.
        activeRules = DiscoverRuleSet(const <DiscoverRule>[
          DiscoverRule(
            id: 'c1',
            kind: DiscoverRuleKind.exclude,
            keyword: 'completed',
            target: DiscoverRuleTarget.completed,
          ),
          DiscoverRule(
            id: 't1',
            kind: DiscoverRuleKind.exclude,
            keyword: '待规则排除',
            target: DiscoverRuleTarget.title,
          ),
        ]);
        discoverFeedRuleCache.invalidate(DiscoverSource.updates);
        await _pumpUntil(tester, () => find.text('待规则排除本').evaluate().isEmpty);
        await tester.pumpAndSettle();
        expect(find.text('待规则排除本'), findsNothing);
        expect(find.text('未读完保留本'), findsOneWidget);

        // External DiscoveryStateStore dismissal prunes 602 immediately.
        await tester.runAsync(() async {
          await stateStore.dismiss(const <int>[602]);
        });
        await _pumpUntil(tester, () => find.text('未读完保留本').evaluate().isEmpty);
        await tester.pumpAndSettle();
        expect(find.text('未读完保留本'), findsNothing);
        expect(find.text('未知进度保留本'), findsOneWidget);
      },
    );
  });
}
