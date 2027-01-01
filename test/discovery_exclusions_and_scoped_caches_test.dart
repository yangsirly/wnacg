import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/jm_id_lookup.dart';
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/lab/discover/creator_watch.dart';
import 'package:wnacg/lab/discover/discover_access.dart';
import 'package:wnacg/lab/discover/discover_filter.dart';
import 'package:wnacg/lab/discover/discover_matcher.dart';
import 'package:wnacg/lab/discover/discover_models.dart';
import 'package:wnacg/lab/discover/discover_screen.dart';
import 'package:wnacg/lab/discover/discover_store.dart';
import 'package:wnacg/lab/discover/feed_exclusions.dart';
import 'package:wnacg/lab/discover/recommend_preference_bridge.dart';
import 'package:wnacg/lab/recommend/discovery_screen.dart';
import 'package:wnacg/lab/recommend/discovery_state_store.dart';
import 'package:wnacg/lab/recommend/folder_tag_checkpoint.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_detail_feedback.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_repository.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';
import 'package:wnacg/lab/share/reading_list_store.dart';
import 'package:wnacg/screens/browser_screen.dart';
import 'package:wnacg/screens/comic_info_screen.dart';
import 'package:wnacg/screens/components/comic_detail_tag_chip.dart';
import 'package:wnacg/screens/components/comic_pager.dart';
import 'package:wnacg/screens/rank_position_store.dart';
import 'package:wnacg/screens/rank_screen.dart';
import 'package:wnacg/screens/search_screen.dart';

class _RejectNetwork extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      throw const SocketException('Direct network disabled in test');
}

class _MemorySessionStore implements account.SessionStore {
  final Map<String, String> _cookies = <String, String>{};

  @override
  Future<String?> readCookie(String origin) async => _cookies[origin];

  @override
  Future<void> writeCookie(String origin, String cookie) async {
    _cookies[origin] = cookie;
  }

  @override
  Future<void> deleteCookie(String origin) async {
    _cookies.remove(origin);
  }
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
  int loadCalls = 0;

  _StubLocalDataSource(this.dataset);

  @override
  Future<RecommendLocalDataset> loadTaggedLocalData({
    int historyLimit = defaultRecommendHistoryLimit,
  }) async {
    loadCalls++;
    return dataset;
  }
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

String _feedPageHtml(List<({int id, String title})> items) {
  final cards = StringBuffer();
  for (final item in items) {
    cards.write('''
<li class="gallary_item">
  <div class="pic_box"><a href="/photos-index-aid-${item.id}.html" title="${item.title}">
    <img src="/cover/${item.id}.webp" /></a></div>
  <div class="info"><div class="title"><a href="/photos-index-aid-${item.id}.html">${item.title}</a></div></div>
</li>''');
  }
  return '''
<html><body>
<div class="gallary_wrap"><ul class="cc">$cards</ul></div>
<div class="paginator"><span class="thispage">1</span></div>
</body></html>''';
}

const String _detailWithTagHtml = '''
<!doctype html><html><body>
  <div class="uwconn">
    <label>分類：同人誌</label>
    <a class="tagshow" href="/albums-index-tag-NTR.html">NTR</a>
    <p>簡介：測試作品</p>
  </div>
  <div class="uwuinfo"><p>測試作者</p></div>
</body></html>''';

const String _detailUntaggedHtml = '''
<!doctype html><html><body>
  <div class="uwconn">
    <label>分類：同人誌</label>
    <p>簡介：無標籤測試作品</p>
  </div>
  <div class="uwuinfo"><p>測試作者</p></div>
</body></html>''';

void main() {
  Directory? tempDir;
  HttpOverrides? originalOverrides;

  setUp(() {
    tempDir = null;
    originalOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectNetwork();
    host_config.host = host_config.defaultSiteHost;
    cache.configureImageCacheForTest(
      httpClientFactory: () =>
          throw const SocketException('Offline cover fixture'),
    );
    configureJmIdLookupForTest(
      resolver: ({required String title, String? author}) async => null,
      loadProperty: (_) async => '',
      saveProperty: (_, _) async {},
    );
    discoverStore.clear();
    discoverFilterMetadata.clear();
    discoverFeedRuleCache.clear();
    resetDiscoverAccessForTest();
    resetDiscoverFeedExclusionsForTest();
    resetDiscoverForTest();
    resetRecommendPreferenceBridgeForTest();
  });

  tearDown(() async {
    resetJmIdLookupForTest();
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
    await closeStorage();
    final dir = tempDir;
    if (dir != null && await dir.exists()) {
      await dir.delete(recursive: true);
    }
  });

  group('Solution 2: Scoped caches, guest bridge rebinding, mirror families', () {
    test(
      'DiscoverFeedRuleCache partitions entries by account scope and clears on account hook',
      () async {
        var currentScope = 'acct_alpha';
        final cache = DiscoverFeedRuleCache(scopeProvider: () => currentScope);
        var reads = 0;

        final alphaRules = await cache.load(DiscoverSource.updates, () async {
          reads++;
          return DiscoverRuleSet(const <DiscoverRule>[
            DiscoverRule(
              id: 'alpha',
              kind: DiscoverRuleKind.exclude,
              keyword: 'alpha',
            ),
          ]);
        });
        expect(alphaRules.rules.single.id, 'alpha');
        expect(reads, 1);

        // Same scope hits cache.
        await cache.load(DiscoverSource.updates, () async {
          reads++;
          return DiscoverRuleSet.empty;
        });
        expect(reads, 1);

        // Switching account scope misses prior account cache and loads fresh rules.
        currentScope = 'acct_beta';
        final betaRules = await cache.load(DiscoverSource.updates, () async {
          reads++;
          return DiscoverRuleSet(const <DiscoverRule>[
            DiscoverRule(
              id: 'beta',
              kind: DiscoverRuleKind.exclude,
              keyword: 'beta',
            ),
          ]);
        });
        expect(betaRules.rules.single.id, 'beta');
        expect(reads, 2);

        // clear() evicts all scopes.
        cache.clear();
        await cache.load(DiscoverSource.updates, () async {
          reads++;
          return DiscoverRuleSet.empty;
        });
        expect(reads, 3);

        // registerFolderTagCheckpointAccountHooks wires discoverFeedRuleCache.clear
        // and creatorWatchController.handleAccountSessionChanged.
        registerFolderTagCheckpointAccountHooks();
        var globalReads = 0;
        await discoverFeedRuleCache.load(DiscoverSource.rank, () async {
          globalReads++;
          return DiscoverRuleSet.empty;
        });
        expect(globalReads, 1);
        var creatorWatchNotified = 0;
        void onCreatorWatchChanged() => creatorWatchNotified++;
        creatorWatchController.addListener(onCreatorWatchChanged);
        addTearDown(
          () => creatorWatchController.removeListener(onCreatorWatchChanged),
        );
        final client = account.AccountService(store: _MemorySessionStore());
        await client.clearSession(host: host_config.defaultSiteHost);
        expect(creatorWatchNotified, greaterThanOrEqualTo(1));
        expect(creatorWatchController.state, isNull);
        await discoverFeedRuleCache.load(DiscoverSource.rank, () async {
          globalReads++;
          return DiscoverRuleSet.empty;
        });
        expect(globalReads, 2);
      },
    );

    test(
      'RecommendPreferenceBridge rebinds guest and same-account sessions across official wnacg mirrors and suspends on unverified, cross-account, or custom transitions',
      () async {
        final kv = _MemoryRecommendKv();
        final store = RecommendStore(kv: kv);
        await store.setEnabled(true);
        await store.saveImportedTags(
          orderedTags: const <String>[],
          excludedTags: const <String>['重口'],
        );
        final controller = TagRecommendController(
          store: store,
          localDataSource: _StubLocalDataSource(RecommendLocalDataset.empty),
          folderSource: _DummyFolderSource(),
          engine: TagRecommendationEngine(),
        );
        addTearDown(controller.dispose);

        var session = const BridgeSessionSnapshot(
          origin: 'https://www.wnacg.buzz',
          isLoggedIn: false,
          loginSessionVersion: 0,
        );
        final bridge = RecommendPreferenceBridge(
          controller: controller,
          discoveryStateStore: DiscoveryStateStore(kv: _MemoryRecommendKv()),
          sessionReader: () => session,
          subscribeGlobalEvents: false,
        );
        addTearDown(bridge.dispose);

        // Initial load on wnacg.buzz succeeds.
        final first = await bridge.loadForFiltering();
        expect(first.active, isTrue);
        expect(first.excludedTags, contains('重口'));

        // Guest rotates to another active official mirror (wnacg.site) -> stays active.
        session = const BridgeSessionSnapshot(
          origin: 'https://www.wnacg.site',
          isLoggedIn: false,
          loginSessionVersion: 0,
        );
        final afterActiveMirror = await bridge.loadForFiltering();
        expect(afterActiveMirror.active, isTrue);
        expect(afterActiveMirror.excludedTags, contains('重口'));

        // Guest rotates to retired official mirror -> stays active.
        session = const BridgeSessionSnapshot(
          origin: 'https://www.wnacg05.cc',
          isLoggedIn: false,
          loginSessionVersion: 0,
        );
        final afterRetiredMirror = await bridge.loadForFiltering();
        expect(afterRetiredMirror.active, isTrue);

        // Guest switches to custom non-wnacg host -> suspends.
        session = const BridgeSessionSnapshot(
          origin: 'https://custom.example.test',
          isLoggedIn: false,
          loginSessionVersion: 0,
        );
        expect(
          await bridge.loadForFiltering(),
          BridgedRecommendPreferences.empty,
        );

        // Legacy logged-in snapshot omitting accountScope switching mirrors -> fails closed.
        var legacyLoggedInSession = const BridgeSessionSnapshot(
          origin: 'https://www.wnacg.buzz',
          isLoggedIn: true,
          loginSessionVersion: 1,
        );
        final legacyLoggedInBridge = RecommendPreferenceBridge(
          controller: controller,
          discoveryStateStore: DiscoveryStateStore(kv: _MemoryRecommendKv()),
          sessionReader: () => legacyLoggedInSession,
          subscribeGlobalEvents: false,
        );
        addTearDown(legacyLoggedInBridge.dispose);
        expect((await legacyLoggedInBridge.loadForFiltering()).active, isTrue);

        legacyLoggedInSession = const BridgeSessionSnapshot(
          origin: 'https://www.wnacg.site',
          isLoggedIn: true,
          loginSessionVersion: 1,
        );
        expect(
          await legacyLoggedInBridge.loadForFiltering(),
          BridgedRecommendPreferences.empty,
        );

        // Verified logged-in session switching official mirrors through
        // LoginState.logging pauses fail-closed and resumes for the same accountScope.
        final scopeA = 'a' * 64;
        final scopeB = 'b' * 64;
        var verifiedSession = BridgeSessionSnapshot(
          origin: 'https://www.wnacg.buzz',
          isLoggedIn: true,
          loginSessionVersion: 1,
          accountScope: scopeA,
        );
        final verifiedBridge = RecommendPreferenceBridge(
          controller: controller,
          discoveryStateStore: DiscoveryStateStore(kv: _MemoryRecommendKv()),
          sessionReader: () => verifiedSession,
          subscribeGlobalEvents: false,
        );
        addTearDown(verifiedBridge.dispose);
        expect((await verifiedBridge.loadForFiltering()).active, isTrue);

        // Transient LoginState.logging pause during mirror switch.
        verifiedSession = BridgeSessionSnapshot(
          origin: 'https://www.wnacg.site',
          isLoggedIn: false,
          loginSessionVersion: 2,
          accountScope: scopeA,
          isVerifying: true,
        );
        expect(
          await verifiedBridge.loadForFiltering(),
          BridgedRecommendPreferences.empty,
        );

        // Verification succeeds on wnacg.site with same accountScope -> resumes.
        verifiedSession = BridgeSessionSnapshot(
          origin: 'https://www.wnacg.site',
          isLoggedIn: true,
          loginSessionVersion: 2,
          accountScope: scopeA,
        );
        final resumed = await verifiedBridge.loadForFiltering();
        expect(resumed.active, isTrue);
        expect(resumed.excludedTags, contains('重口'));

        // Switching to a custom host suspends even with the same accountScope.
        verifiedSession = BridgeSessionSnapshot(
          origin: 'https://custom.example.test',
          isLoggedIn: true,
          loginSessionVersion: 3,
          accountScope: scopeA,
        );
        expect(
          await verifiedBridge.loadForFiltering(),
          BridgedRecommendPreferences.empty,
        );

        // Switching to a different accountScope on an official mirror suspends.
        var crossAccountSession = BridgeSessionSnapshot(
          origin: 'https://www.wnacg.buzz',
          isLoggedIn: true,
          loginSessionVersion: 1,
          accountScope: scopeA,
        );
        final crossAccountBridge = RecommendPreferenceBridge(
          controller: controller,
          discoveryStateStore: DiscoveryStateStore(kv: _MemoryRecommendKv()),
          sessionReader: () => crossAccountSession,
          subscribeGlobalEvents: false,
        );
        addTearDown(crossAccountBridge.dispose);
        expect((await crossAccountBridge.loadForFiltering()).active, isTrue);

        crossAccountSession = BridgeSessionSnapshot(
          origin: 'https://www.wnacg.site',
          isLoggedIn: true,
          loginSessionVersion: 2,
          accountScope: scopeB,
        );
        expect(
          await crossAccountBridge.loadForFiltering(),
          BridgedRecommendPreferences.empty,
        );
      },
    );

    test(
      'readingListHostsCompatible matches active/retired wnacg mirrors and isolates custom hosts',
      () async {
        expect(
          readingListHostsCompatible(
            'https://www.wnacg.buzz',
            'https://www.wnacg.site',
          ),
          isTrue,
        );
        expect(
          readingListHostsCompatible(
            'https://www.wnacg05.cc',
            'https://www.wnacg.buzz',
          ),
          isTrue,
        );
        expect(
          readingListHostsCompatible('www.wn01.shop', 'www.wnacg.site'),
          isTrue,
        );
        expect(
          readingListHostsCompatible(
            'https://custom-a.example.test',
            'https://custom-b.example.test',
          ),
          isFalse,
        );
        expect(
          readingListHostsCompatible(
            'https://www.wnacg.buzz',
            'https://custom.example.test',
          ),
          isFalse,
        );
        expect(
          readingListHostsCompatible(
            'https://custom-a.example.test',
            'https://custom-a.example.test',
          ),
          isTrue,
        );

        // ReadingListStore.loadSavedWorkIds deduplicates across wnacg mirror rotation.
        final mem = <String, String>{};
        final store = ReadingListStore(
          read: (k) async => mem[k],
          write: (k, v) async => mem[k] = v,
        );
        await store.saveEntries(<ReadingListWorkEntry>[
          ReadingListWorkEntry(
            id: 7001,
            title: 'Official Mirror Work',
            sourceHost: 'https://www.wnacg05.cc',
          ),
          ReadingListWorkEntry(
            id: 7002,
            title: 'Custom Host Work',
            sourceHost: 'https://custom-a.example.test',
          ),
        ]);

        final onBuzz = await store.loadSavedWorkIds(
          sourceHost: 'https://www.wnacg.buzz',
        );
        expect(onBuzz.ids, contains(7001));
        expect(onBuzz.ids, isNot(contains(7002)));

        final onCustomB = await store.loadSavedWorkIds(
          sourceHost: 'https://custom-b.example.test',
        );
        expect(onCustomB.ids, isEmpty);
      },
    );

    testWidgets(
      'DiscoverScreen reloads bridged preferences after returning from RecommendDiscoveryScreen',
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

        final recKv = _MemoryRecommendKv();
        final recStore = RecommendStore(kv: recKv);
        await recStore.setEnabled(true);
        final recController = TagRecommendController(
          store: recStore,
          localDataSource: _StubLocalDataSource(RecommendLocalDataset.empty),
          folderSource: _DummyFolderSource(),
          engine: TagRecommendationEngine(),
        );
        addTearDown(recController.dispose);

        final discoveryStateKv = _MemoryRecommendKv();
        final discoveryStateStore = DiscoveryStateStore(kv: discoveryStateKv);
        final bridge = RecommendPreferenceBridge(
          controller: recController,
          discoveryStateStore: discoveryStateStore,
          sessionReader: () => const BridgeSessionSnapshot(
            origin: origin,
            isLoggedIn: false,
            loginSessionVersion: 0,
          ),
          subscribeGlobalEvents: false,
        );
        configureRecommendPreferenceBridgeForTest(bridge);

        discoverStore.recordLoadedPage(
          origin: origin,
          source: DiscoverSource.updates,
          channelKey: 'all',
          channelLabel: '全部更新',
          page: 1,
          result: FetchComicResult(
            comics: const <ComicSimple>[
              ComicSimple(id: 901, cover: '', title: '待忽略作品', favouriteId: 0),
              ComicSimple(id: 902, cover: '', title: '保留作品', favouriteId: 0),
            ],
            currentPage: 1,
            maxPage: 1,
          ),
        );

        await tester.pumpWidget(const MaterialApp(home: DiscoverScreen()));
        await tester.pumpAndSettle();
        expect(find.text('待忽略作品'), findsOneWidget);
        expect(find.text('保留作品'), findsOneWidget);

        // Open RecommendDiscoveryScreen from DiscoverScreen.
        await tester.tap(find.byKey(discoverOpenRecommendDiscoveryActionKey));
        await tester.pumpAndSettle();

        // Simulate tagless dismissal persisted to DiscoveryStateStore while in Discovery.
        await tester.runAsync(() async {
          await discoveryStateStore.dismiss(const <int>[901]);
        });

        // Pop back to DiscoverScreen -> triggers _loadBridgedPreferences and hides 901.
        tester.state<NavigatorState>(find.byType(Navigator)).pop();
        await tester.pumpAndSettle();

        expect(find.text('待忽略作品'), findsNothing);
        expect(find.text('保留作品'), findsOneWidget);
      },
    );
  });

  group('Solution 1: Unified graduated preference exclusions', () {
    Future<void> initStorageEnv(WidgetTester tester, String prefix) async {
      await tester.runAsync(() async {
        tempDir = await Directory.systemTemp.createTemp(prefix);
        await initStorage(root: tempDir!.path);
        host_config.host = host_config.defaultSiteHost;
      });
    }

    testWidgets(
      'RecommendDiscoveryScreen._buildDisabledView enables Reading Preferences in one tap',
      (tester) async {
        final kv = _MemoryRecommendKv();
        final controller = TagRecommendController(
          store: RecommendStore(kv: kv),
          localDataSource: _StubLocalDataSource(RecommendLocalDataset.empty),
          folderSource: _DummyFolderSource(),
          engine: TagRecommendationEngine(),
        );
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: RecommendDiscoveryScreen(
              controller: controller,
              stateStoreForTest: DiscoveryStateStore(kv: _MemoryRecommendKv()),
              modePreferenceStoreForTest: DiscoveryModePreferenceStore(
                kv: _MemoryRecommendKv(),
              ),
              readingListStoreForTest: ReadingListStore(
                read: (_) async => null,
                write: (_, _) async {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(discoveryDisabledCardKey), findsOneWidget);
        expect(find.byKey(discoveryEnableRecommendButtonKey), findsOneWidget);
        expect(find.byKey(discoveryOpenRecommendButtonKey), findsOneWidget);

        await tester.tap(find.byKey(discoveryEnableRecommendButtonKey));
        await tester.pumpAndSettle();

        expect(controller.isEnabled, isTrue);
        expect(find.byKey(discoveryDisabledCardKey), findsNothing);
      },
    );

    testWidgets(
      'Updates, category-filtered Updates, and Rank apply bridged Reading Preferences exclusions when Lab Discover is off',
      (tester) async {
        await initStorageEnv(tester, 'wnacg_graduated_feed_');
        // Lab Discover is explicitly OFF.
        configureDiscoverAccessForTest(initialEnabled: false, markLoaded: true);
        configureDiscoverFeedExclusionsForTest(
          initialOptIn: false,
          markLoaded: true,
        );
        discoverMatcherProvider.resetForTest(assetLoader: (_) async => '');

        final recKv = _MemoryRecommendKv();
        final recStore = RecommendStore(kv: recKv);
        await recStore.setEnabled(true);
        await recStore.saveImportedTags(
          orderedTags: const <String>[],
          excludedTags: const <String>['重口'],
        );
        await recStore.setFeedback(
          workId: 202,
          vote: TagFeedbackVote.dislike,
          tags: const <String>[],
        );
        final discoveryStateStore = DiscoveryStateStore(
          kv: _MemoryRecommendKv(),
        );
        await discoveryStateStore.dismiss(const <int>[203]);

        final recController = TagRecommendController(
          store: recStore,
          localDataSource: _StubLocalDataSource(RecommendLocalDataset.empty),
          folderSource: _DummyFolderSource(),
          engine: TagRecommendationEngine(),
        );
        addTearDown(recController.dispose);

        final bridge = RecommendPreferenceBridge(
          controller: recController,
          discoveryStateStore: discoveryStateStore,
          sessionReader: () => BridgeSessionSnapshot(
            origin: host_config.defaultSiteHost,
            isLoggedIn: false,
            loginSessionVersion: 0,
          ),
          subscribeGlobalEvents: false,
        );
        configureRecommendPreferenceBridgeForTest(bridge);

        // Seed tag metadata for comic 201 (excluded tag) while leaving 204 uncached.
        discoverFilterMetadata.setBridgedNeedsMetadata(true);
        discoverFilterMetadata.recordFetchedDetail(
          enabled: true,
          origin: host_config.defaultSiteHost,
          comicId: 201,
          metadata: const DiscoverDetailMetadata(tags: <String>['重口']),
        );

        site.setSiteHttpClient(
          MockClient((request) async {
            return _htmlResponse(
              _feedPageHtml(const [
                (id: 201, title: '标签排除作品'),
                (id: 202, title: '无标签不喜欢作品'),
                (id: 203, title: '发现已忽略作品'),
                (id: 204, title: '正常保留作品'),
              ]),
            );
          }),
        );

        Future<void> waitForVisibleText(String text) async {
          for (var i = 0; i < 40; i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 50)),
            );
            await tester.pump();
            if (find.text(text).evaluate().isNotEmpty) {
              return;
            }
          }
        }

        // 1. Category-filtered Updates view filters out 201/202/203 while keeping updatePositionScope null.
        await tester.pumpWidget(
          const MaterialApp(home: BrowserScreen(inMainTab: true, cate: '1')),
        );
        await waitForVisibleText('正常保留作品');

        final pager = tester.widget<ComicPager>(find.byType(ComicPager));
        expect(pager.updatePositionScope, isNull);
        expect(find.text('标签排除作品'), findsNothing);
        expect(find.text('无标签不喜欢作品'), findsNothing);
        expect(find.text('发现已忽略作品'), findsNothing);
        expect(find.text('正常保留作品'), findsOneWidget);

        // 2. RankScreen also applies bridged exclusions with Lab Discover OFF.
        final posStore = RankPositionStore(
          readProperty: (_) async => '',
          writeProperty: (_, _) async {},
        );
        await tester.pumpWidget(
          MaterialApp(
            home: RankScreen(inMainTab: true, positionStore: posStore),
          ),
        );
        await waitForVisibleText('正常保留作品');

        expect(find.text('标签排除作品'), findsNothing);
        expect(find.text('无标签不喜欢作品'), findsNothing);
        expect(find.text('发现已忽略作品'), findsNothing);
        expect(find.text('正常保留作品'), findsOneWidget);
      },
    );

    testWidgets(
      'ComicInfoScreen supports tag exclusion into Reading Preferences with undo and untagged work dislike',
      (tester) async {
        await initStorageEnv(tester, 'wnacg_detail_pref_');
        await tester.runAsync(() async {
          await labTagRecommendController.ensureTagCanonicalizer();
          await labTagRecommendController.setEnabled(true);
          await labTagRecommendController.clearImportedTags();
        });
        addTearDown(() async {
          await labTagRecommendController.setEnabled(false);
        });

        // 1. Tagged comic: long-pressing tag chip offers both search and Reading Preferences exclusion.
        site.setSiteHttpClient(
          MockClient((request) async => _htmlResponse(_detailWithTagHtml)),
        );
        await tester.pumpWidget(
          const MaterialApp(
            home: ComicInfoScreen(
              ComicSimple(id: 8101, cover: '', title: '带标签详情本', favouriteId: 0),
            ),
          ),
        );
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 120));
        });
        await tester.pumpAndSettle();

        await tester.longPress(find.byType(ComicDetailTagChip).first);
        await tester.pumpAndSettle();

        expect(find.byKey(comicDetailTagSheetExcludeKey), findsOneWidget);
        expect(
          find.byKey(comicDetailTagSheetExcludeRecommendKey),
          findsOneWidget,
        );

        Future<void> pumpUntilReady(
          bool Function() predicate, {
          Duration timeout = const Duration(seconds: 5),
        }) async {
          final sw = Stopwatch()..start();
          while (!predicate() || hasPendingStorageWriteForTest) {
            if (sw.elapsed > timeout) {
              break;
            }
            await tester.pump(const Duration(milliseconds: 20));
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 20)),
            );
          }
          await tester.pumpAndSettle();
        }

        await tester.tap(find.byKey(comicDetailTagSheetExcludeRecommendKey));
        await pumpUntilReady(
          () => labTagRecommendController
              .snapshot
              .stored
              .importedTags
              .excludedTags
              .contains('NTR'),
        );

        expect(
          labTagRecommendController.snapshot.stored.importedTags.excludedTags,
          contains('NTR'),
        );
        expect(find.text('撤销'), findsOneWidget);

        // Undo removes the tag from Reading Preferences excluded tags.
        await tester.tap(find.text('撤销'));
        await pumpUntilReady(
          () => !labTagRecommendController
              .snapshot
              .stored
              .importedTags
              .excludedTags
              .contains('NTR'),
        );
        expect(
          labTagRecommendController.snapshot.stored.importedTags.excludedTags,
          isNot(contains('NTR')),
        );

        // 2. Untagged comic: renders Dislike (not Like) and persists work-level dislike.
        site.setSiteHttpClient(
          MockClient((request) async => _htmlResponse(_detailUntaggedHtml)),
        );
        await tester.pumpWidget(
          const MaterialApp(
            home: ComicInfoScreen(
              ComicSimple(id: 8102, cover: '', title: '无标签详情本', favouriteId: 0),
            ),
          ),
        );
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 120));
        });
        await tester.pumpAndSettle();

        expect(find.byKey(comicInfoRecommendLikeKey), findsNothing);
        expect(find.byKey(comicInfoRecommendDislikeKey), findsOneWidget);

        await tester.tap(find.byKey(comicInfoRecommendDislikeKey));
        await pumpUntilReady(
          () =>
              labTagRecommendController.activeVoteFor(8102) ==
              TagFeedbackVote.dislike,
        );

        expect(
          labTagRecommendController.activeVoteFor(8102),
          TagFeedbackVote.dislike,
        );
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 11));
        await pumpUntilReady(() => true);
      },
    );

    testWidgets(
      'SearchScreen opts into importing Reading Preferences excluded tags and saves exclusions back with undo',
      (tester) async {
        final recKv = _MemoryRecommendKv();
        final recStore = RecommendStore(kv: recKv);
        await recStore.setEnabled(true);
        await recStore.saveImportedTags(
          orderedTags: const <String>[],
          excludedTags: const <String>['重口', '猎奇'],
        );
        final recController = TagRecommendController(
          store: recStore,
          localDataSource: _StubLocalDataSource(RecommendLocalDataset.empty),
          folderSource: _DummyFolderSource(),
          engine: TagRecommendationEngine(),
        );
        await recController.ensureOptInLoaded();
        addTearDown(recController.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: SearchScreen(keyword: '', recommendController: recController),
          ),
        );
        await tester.pumpAndSettle();

        // Ad-hoc search does NOT mutate _excludedTags automatically.
        expect(find.byKey(searchExclusionChipBarKey), findsNothing);

        // User opens the exclusion bar: redundant import-preferences chip is
        // removed, empty template strip is hidden, and 模板与偏好 menu shows
        // passive global preference count + adjust shortcut.
        await tester.tap(find.byKey(searchExclusionFilterActionKey));
        await tester.pumpAndSettle();

        expect(
          find.byKey(searchExclusionImportPreferencesChipKey),
          findsNothing,
        );
        expect(find.byKey(searchExclusionTemplateStripKey), findsNothing);
        expect(find.byKey(searchExclusionMenuButtonKey), findsOneWidget);

        await tester.tap(find.byKey(searchExclusionMenuButtonKey));
        await tester.pumpAndSettle();

        expect(find.text('已自动套用 2 条阅读偏好'), findsOneWidget);
        expect(
          find.byKey(searchExclusionAdjustPreferencesMenuItemKey),
          findsOneWidget,
        );

        // Dismiss popup menu before updating SearchScreen widget.
        Navigator.of(
          tester.element(
            find.byKey(searchExclusionAdjustPreferencesMenuItemKey),
          ),
        ).pop();
        await tester.pumpAndSettle();

        // Save a new search exclusion back to Reading Preferences with undo
        // via the 模板与偏好 menu.
        await tester.pumpWidget(
          MaterialApp(
            home: SearchScreen(
              keyword: '',
              initialExcludedTags: const <String>['生肉'],
              recommendController: recController,
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(searchExclusionMenuButtonKey));
        await tester.pumpAndSettle();

        expect(
          find.byKey(searchExclusionSaveToPreferencesChipKey),
          findsOneWidget,
        );
        await tester.tap(find.byKey(searchExclusionSaveToPreferencesChipKey));
        await tester.pumpAndSettle();

        expect(
          recController.snapshot.stored.importedTags.excludedTags,
          contains('生肉'),
        );
        expect(find.text('撤销'), findsOneWidget);

        await tester.tap(find.text('撤销'));
        await tester.pumpAndSettle();
        expect(
          recController.snapshot.stored.importedTags.excludedTags,
          isNot(contains('生肉')),
        );
      },
    );
  });
}
