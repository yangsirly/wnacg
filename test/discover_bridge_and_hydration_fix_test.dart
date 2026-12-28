import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/lab/discover/discover_access.dart';
import 'package:wnacg/lab/discover/discover_filter.dart';
import 'package:wnacg/lab/discover/discover_matcher.dart';
import 'package:wnacg/lab/discover/discover_models.dart';
import 'package:wnacg/lab/discover/discover_screen.dart';
import 'package:wnacg/lab/discover/discover_store.dart';
import 'package:wnacg/lab/discover/feed_exclusions.dart';
import 'package:wnacg/lab/discover/recommend_preference_bridge.dart';
import 'package:wnacg/lab/recommend/comic_tag_cache.dart';
import 'package:wnacg/lab/recommend/discovery_state_store.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_repository.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';
import 'package:wnacg/lab/shelf/shelf_models.dart';
import 'package:wnacg/screens/browser_screen.dart';
import 'package:wnacg/screens/comic_info_screen.dart';
import 'package:wnacg/screens/components/feed_exclusion_controller.dart';
import 'package:wnacg/screens/rank_position_store.dart';
import 'package:wnacg/screens/rank_screen.dart';

const String _testOrigin = 'https://bridge-fix.example.test';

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

class _CountingLocalDataSource implements RecommendLocalDataSource {
  final RecommendLocalDataset dataset;
  int loadCalls = 0;

  _CountingLocalDataSource(this.dataset);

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

void main() {
  Directory? tempDir;
  HttpOverrides? originalOverrides;

  setUp(() {
    tempDir = null;
    originalOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectNetwork();
    cache.configureImageCacheForTest(
      httpClientFactory: () =>
          throw const SocketException('Offline cover fixture'),
    );
    discoverStore.clear();
    discoverFilterMetadata.clear();
    discoverFeedRuleCache.invalidate(DiscoverSource.updates);
    discoverFeedRuleCache.invalidate(DiscoverSource.rank);
    resetDiscoverAccessForTest();
    resetDiscoverFeedExclusionsForTest();
    resetDiscoverForTest();
    resetRecommendPreferenceBridgeForTest();
  });

  tearDown(() async {
    site.setSiteHttpClient(null);
    site.closeSiteHttpClient();
    cache.resetImageCacheForTest();
    HttpOverrides.global = originalOverrides;
    discoverStore.clear();
    discoverFilterMetadata.clear();
    discoverFeedRuleCache.invalidate(DiscoverSource.updates);
    discoverFeedRuleCache.invalidate(DiscoverSource.rank);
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

  group('RecommendPreferenceBridge dislike bridging', () {
    test(
      'exports TagFeedbackVote.dislike as workDislike in loadForFiltering and loadForRanking without hydrating history in filtering mode',
      () async {
        final kv = _MemoryRecommendKv();
        final store = RecommendStore(kv: kv);
        await store.setEnabled(true);
        await store.setFeedback(
          workId: 101,
          vote: TagFeedbackVote.dislike,
          tags: const <String>['纯爱'],
        );
        await store.setFeedback(
          workId: 102,
          vote: TagFeedbackVote.like,
          tags: const <String>['校园'],
        );
        final localData = _CountingLocalDataSource(
          buildRecommendLocalDataset(const <ShelfItem>[]),
        );
        final controller = TagRecommendController(
          store: store,
          localDataSource: localData,
          folderSource: _DummyFolderSource(),
          engine: TagRecommendationEngine(),
        );
        var session = const BridgeSessionSnapshot(
          origin: _testOrigin,
          isLoggedIn: true,
          loginSessionVersion: 1,
        );
        final bridge = RecommendPreferenceBridge(
          controller: controller,
          discoveryStateStore: DiscoveryStateStore(kv: _MemoryRecommendKv()),
          sessionReader: () => session,
          subscribeGlobalEvents: false,
        );
        addTearDown(() {
          bridge.dispose();
          controller.dispose();
        });

        final filtering = await bridge.loadForFiltering();
        expect(localData.loadCalls, 0);
        expect(filtering.active, isTrue);
        expect(filtering.dislikedWorkIds, contains(101));
        expect(filtering.dislikedWorkIds, isNot(contains(102)));
        final filterRules = filtering.toExclusionRules();
        expect(
          filterRules.any(
            (r) =>
                r.target == DiscoverRuleTarget.workDislike &&
                r.keyword == '101',
          ),
          isTrue,
        );

        // Keep-exception still takes precedence over bridged workDislike.
        final comics = <ComicSimple>[
          const ComicSimple(
            id: 101,
            cover: '',
            title: 'Keep Me',
            favouriteId: 0,
          ),
          const ComicSimple(
            id: 102,
            cover: '',
            title: 'Normal',
            favouriteId: 0,
          ),
        ];
        final excludedController = FeedExclusionController(
          source: DiscoverSource.updates,
          discoverFeedExclusionsEnabledReader: () => true,
          loadSourceRules: (_) async => DiscoverRuleSet.empty,
          loadBridgedPreferences: () async => filtering,
          ensureMatcherLoaded: () async => const DiscoverTextMatcher(),
          metadataIndex: DiscoverFilterMetadataIndex(),
        );
        addTearDown(excludedController.dispose);
        await excludedController.preparePage(
          origin: _testOrigin,
          scopeKey: 'updates',
          comics: comics,
        );
        excludedController.syncLoadedItems(
          'updates',
          comics,
          origin: _testOrigin,
        );
        final excludedFilter = excludedController.itemFilterFor('updates')!;
        expect(comics.where(excludedFilter).map((c) => c.id), [102]);

        final keepRules = DiscoverRuleSet(const <DiscoverRule>[
          DiscoverRule(
            id: 'keep-101',
            kind: DiscoverRuleKind.keepException,
            keyword: 'Keep Me',
          ),
        ]);
        final combinedKeepRules = buildFeedExclusionRuleSet(
          rules: keepRules,
          bridgedPreferences: filtering,
        );
        expect(
          combinedKeepRules.keepExceptions.map((r) => r.id),
          contains('keep-101'),
        );
        final keptController = FeedExclusionController(
          source: DiscoverSource.updates,
          discoverFeedExclusionsEnabledReader: () => true,
          loadSourceRules: (_) async => keepRules,
          loadBridgedPreferences: () async => filtering,
          ensureMatcherLoaded: () async => const DiscoverTextMatcher(),
          metadataIndex: DiscoverFilterMetadataIndex(),
        );
        addTearDown(keptController.dispose);
        await keptController.preparePage(
          origin: _testOrigin,
          scopeKey: 'updates',
          comics: comics,
        );
        keptController.syncLoadedItems('updates', comics, origin: _testOrigin);
        final keptFilter = keptController.itemFilterFor('updates')!;
        expect(comics.where(keptFilter).map((c) => c.id), [101, 102]);

        // loadForRanking also exports dislikedWorkIds from both stored feedback & profile.
        final ranking = await bridge.loadForRanking();
        expect(localData.loadCalls, 1);
        expect(ranking.dislikedWorkIds, contains(101));
        expect(
          ranking.toExclusionRules().any(
            (r) =>
                r.target == DiscoverRuleTarget.workDislike &&
                r.keyword == '101',
          ),
          isTrue,
        );

        // Clears on session switch.
        session = const BridgeSessionSnapshot(
          origin: _testOrigin,
          isLoggedIn: true,
          loginSessionVersion: 2,
        );
        expect(
          await bridge.loadForFiltering(),
          BridgedRecommendPreferences.empty,
        );
        expect(
          await bridge.loadForRanking(),
          BridgedRecommendPreferences.empty,
        );

        // Clears when Recommend is disabled.
        await controller.setEnabled(false);
        expect(
          await bridge.loadForFiltering(),
          BridgedRecommendPreferences.empty,
        );
      },
    );
  });

  group('BrowserScreen and RankScreen cold-session matcher loading', () {
    Future<void> initStorageEnv(WidgetTester tester, String prefix) async {
      await tester.runAsync(() async {
        tempDir = await Directory.systemTemp.createTemp(prefix);
        await initStorage(root: tempDir!.path);
        host_config.host = _testOrigin;
      });
    }

    testWidgets(
      'BrowserScreen awaits discoverMatcherProvider.ensureLoaded() on cold session and filters cross-script Chinese titles',
      (tester) async {
        await initStorageEnv(tester, 'wnacg_browser_t2s_');
        configureDiscoverAccessForTest(initialEnabled: true, markLoaded: true);
        configureDiscoverFeedExclusionsForTest(
          initialOptIn: true,
          markLoaded: true,
        );
        var loaderCalls = 0;
        resetDiscoverForTest(
          ruleRepository: DiscoverRuleRepository(
            readProperty: (_) async => DiscoverRuleSet(const <DiscoverRule>[
              DiscoverRule(
                id: 'r-t2s',
                kind: DiscoverRuleKind.exclude,
                keyword: '漢體',
              ),
              DiscoverRule(
                id: 'r-uploader',
                kind: DiscoverRuleKind.exclude,
                keyword: 'BadUploader',
                target: DiscoverRuleTarget.uploader,
              ),
            ]).encodeJson(),
            writeProperty: (_, _) async {},
          ),
          resetMatcher: false,
        );
        discoverMatcherProvider.resetForTest(
          assetLoader: (path) async {
            loaderCalls++;
            if (path.endsWith('TSCharacters.txt')) {
              return '漢\t汉\n體\t体\n';
            }
            return '';
          },
        );
        site.setSiteHttpClient(
          MockClient((request) async {
            return _htmlResponse(
              _feedPageHtml(const [
                (id: 201, title: '这是汉体测试作品'),
                (id: 202, title: '保留的正常作品'),
              ]),
            );
          }),
        );

        await tester.pumpWidget(
          const MaterialApp(home: BrowserScreen(inMainTab: true)),
        );
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 120));
        });
        await tester.pumpAndSettle();

        expect(loaderCalls, greaterThan(0));
        expect(discoverMatcherProvider.current.supportsZhScriptFolding, isTrue);
        expect(discoverFilterMetadata.needsMetadata, isTrue);
        expect(find.text('这是汉体测试作品'), findsNothing);
        expect(find.text('保留的正常作品'), findsOneWidget);
      },
    );

    testWidgets(
      'RankScreen awaits discoverMatcherProvider.ensureLoaded() on cold session and filters cross-script Chinese titles',
      (tester) async {
        await initStorageEnv(tester, 'wnacg_rank_t2s_');
        configureDiscoverAccessForTest(initialEnabled: true, markLoaded: true);
        configureDiscoverFeedExclusionsForTest(
          initialOptIn: true,
          markLoaded: true,
        );
        var loaderCalls = 0;
        resetDiscoverForTest(
          ruleRepository: DiscoverRuleRepository(
            readProperty: (_) async => DiscoverRuleSet(const <DiscoverRule>[
              DiscoverRule(
                id: 'rank-t2s',
                kind: DiscoverRuleKind.exclude,
                keyword: '漢體',
              ),
              DiscoverRule(
                id: 'rank-uploader',
                kind: DiscoverRuleKind.exclude,
                keyword: 'BlockedUploader',
                target: DiscoverRuleTarget.uploader,
              ),
            ]).encodeJson(),
            writeProperty: (_, _) async {},
          ),
          resetMatcher: false,
        );
        discoverMatcherProvider.resetForTest(
          assetLoader: (path) async {
            loaderCalls++;
            if (path.endsWith('TSCharacters.txt')) {
              return '漢\t汉\n體\t体\n';
            }
            return '';
          },
        );
        site.setSiteHttpClient(
          MockClient((request) async {
            return _htmlResponse(
              _feedPageHtml(const [
                (id: 301, title: '排行汉体作品'),
                (id: 302, title: '排行保留作品'),
              ]),
            );
          }),
        );

        final posStore = RankPositionStore(
          readProperty: (_) async => '',
          writeProperty: (_, _) async {},
        );
        await tester.pumpWidget(
          MaterialApp(
            home: RankScreen(inMainTab: true, positionStore: posStore),
          ),
        );
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 120));
        });
        await tester.pumpAndSettle();

        expect(loaderCalls, greaterThan(0));
        expect(discoverMatcherProvider.current.supportsZhScriptFolding, isTrue);
        expect(discoverFilterMetadata.needsMetadata, isTrue);
        expect(find.text('排行汉体作品'), findsNothing);
        expect(find.text('排行保留作品'), findsOneWidget);
      },
    );
  });

  group('DiscoverScreen Rank tab metadata hydration', () {
    testWidgets(
      'switching from Updates to Rank after bridged preferences load hydrates Rank metadata and applies bridged tag exclusions',
      (tester) async {
        host_config.host = _testOrigin;
        configureDiscoverAccessForTest(initialEnabled: true, markLoaded: true);
        configureDiscoverFeedExclusionsForTest(
          initialOptIn: false,
          markLoaded: true,
        );
        resetDiscoverForTest(
          ruleRepository: DiscoverRuleRepository(
            readProperty: (_) async => DiscoverRuleSet.empty.encodeJson(),
            writeProperty: (_, _) async {},
          ),
        );

        final kv = _MemoryRecommendKv();
        final recStore = RecommendStore(kv: kv);
        await recStore.setEnabled(true);
        await recStore.saveImportedTags(
          orderedTags: const <String>[],
          excludedTags: const <String>['重口'],
        );
        final recController = TagRecommendController(
          store: recStore,
          localDataSource: _CountingLocalDataSource(
            buildRecommendLocalDataset(const <ShelfItem>[]),
          ),
          folderSource: _DummyFolderSource(),
          engine: TagRecommendationEngine(),
        );
        final bridge = RecommendPreferenceBridge(
          controller: recController,
          discoveryStateStore: DiscoveryStateStore(kv: _MemoryRecommendKv()),
          sessionReader: () => const BridgeSessionSnapshot(
            origin: _testOrigin,
            isLoggedIn: false,
            loginSessionVersion: 0,
          ),
          subscribeGlobalEvents: false,
        );
        configureRecommendPreferenceBridgeForTest(bridge);
        addTearDown(recController.dispose);

        // Seed both Updates and Rank snapshots.
        discoverStore.recordLoadedPage(
          origin: _testOrigin,
          source: DiscoverSource.updates,
          channelKey: 'all',
          channelLabel: '全部更新',
          page: 1,
          result: FetchComicResult(
            comics: const <ComicSimple>[
              ComicSimple(id: 401, cover: '', title: '更新普通作品', favouriteId: 0),
            ],
            currentPage: 1,
            maxPage: 1,
          ),
        );
        discoverStore.recordLoadedPage(
          origin: _testOrigin,
          source: DiscoverSource.rank,
          channelKey: 'day',
          channelLabel: '日榜',
          page: 1,
          result: FetchComicResult(
            comics: const <ComicSimple>[
              ComicSimple(id: 402, cover: '', title: '排行被排除作品', favouriteId: 0),
              ComicSimple(id: 403, cover: '', title: '排行可见作品', favouriteId: 0),
            ],
            currentPage: 1,
            maxPage: 1,
          ),
        );

        // Record cached tag metadata for the Rank item so metadata hydration finds it.
        discoverFilterMetadata.setBridgedNeedsMetadata(true);
        discoverFilterMetadata.recordFetchedDetail(
          enabled: true,
          origin: _testOrigin,
          comicId: 402,
          metadata: const DiscoverDetailMetadata(tags: <String>['重口']),
        );
        discoverFilterMetadata.recordFetchedDetail(
          enabled: true,
          origin: _testOrigin,
          comicId: 403,
          metadata: const DiscoverDetailMetadata(tags: <String>['纯爱']),
        );

        await tester.pumpWidget(const MaterialApp(home: DiscoverScreen()));
        await tester.pumpAndSettle();

        // Initially on Updates tab.
        expect(find.text('更新普通作品'), findsOneWidget);

        // Switch to Rank tab via ChoiceChip.
        await tester.tap(find.byKey(const Key('DISCOVER_SOURCE_RANK')));
        await tester.pumpAndSettle();

        expect(find.text('排行可见作品'), findsOneWidget);
        expect(find.text('排行被排除作品'), findsNothing);
      },
    );
  });

  group('Direct feed browsing uploader metadata capture', () {
    testWidgets(
      'FeedExclusionController updates discoverFilterMetadata.needsMetadata so ComicInfoScreen captures uploader metadata without opening Discover',
      (tester) async {
        await tester.runAsync(() async {
          tempDir = await Directory.systemTemp.createTemp(
            'wnacg_uploader_cap_',
          );
          await initStorage(root: tempDir!.path);
          host_config.host = _testOrigin;
        });
        configureDiscoverAccessForTest(initialEnabled: true, markLoaded: true);

        expect(discoverFilterMetadata.needsMetadata, isFalse);

        final uploaderRules = DiscoverRuleSet(const <DiscoverRule>[
          DiscoverRule(
            id: 'up-1',
            kind: DiscoverRuleKind.exclude,
            keyword: 'SpamUploader',
            target: DiscoverRuleTarget.uploader,
          ),
        ]);

        // Direct feed filtering syncs discoverFilterMetadata.setRules().
        final initialController = FeedExclusionController(
          source: DiscoverSource.updates,
          discoverFeedExclusionsEnabledReader: () => true,
          loadSourceRules: (_) async => uploaderRules,
          loadBridgedPreferences: () async => BridgedRecommendPreferences.empty,
          ensureMatcherLoaded: () async => const DiscoverTextMatcher(),
          tagCache: ComicTagCache(kv: _MemoryRecommendKv()),
        );
        addTearDown(initialController.dispose);
        await initialController.preparePage(
          origin: _testOrigin,
          scopeKey: 'updates',
          comics: const <ComicSimple>[
            ComicSimple(id: 501, cover: '', title: '待查看作品', favouriteId: 0),
          ],
        );
        expect(discoverFilterMetadata.needsMetadata, isTrue);

        // Opening ComicInfoScreen now records uploaderName & uploaderUid.
        site.setSiteHttpClient(
          MockClient((request) async {
            return _htmlResponse('''
<html><body>
  <div class="uwconn">
    <label>分類：同人誌</label>
    <label>頁數：24P</label>
    <a class="tagshow" href="/albums-index-tag-test.html">测试标签</a>
  </div>
  <div class="uwuinfo">
    <a href="/albums-index-uid-98765.html"><p>SpamUploader</p></a>
  </div>
</body></html>''');
          }),
        );

        await tester.pumpWidget(
          const MaterialApp(
            home: ComicInfoScreen(
              ComicSimple(id: 501, cover: '', title: '待查看作品', favouriteId: 0),
            ),
          ),
        );
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 120));
        });
        await tester.pumpAndSettle();

        // Subsequent feed filtering excludes the comic via captured uploader metadata.
        const postDetailComics = <ComicSimple>[
          ComicSimple(id: 501, cover: '', title: '待查看作品', favouriteId: 0),
          ComicSimple(id: 502, cover: '', title: '其他作品', favouriteId: 0),
        ];
        final afterDetailController = FeedExclusionController(
          source: DiscoverSource.updates,
          discoverFeedExclusionsEnabledReader: () => true,
          loadSourceRules: (_) async => uploaderRules,
          loadBridgedPreferences: () async => BridgedRecommendPreferences.empty,
          ensureMatcherLoaded: () async => const DiscoverTextMatcher(),
          tagCache: ComicTagCache(kv: _MemoryRecommendKv()),
        );
        addTearDown(afterDetailController.dispose);
        await afterDetailController.preparePage(
          origin: _testOrigin,
          scopeKey: 'updates',
          comics: postDetailComics,
        );
        afterDetailController.syncLoadedItems(
          'updates',
          postDetailComics,
          origin: _testOrigin,
        );
        final afterDetailFilter = afterDetailController.itemFilterFor(
          'updates',
        )!;
        expect(postDetailComics.where(afterDetailFilter).map((c) => c.id), [
          502,
        ]);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 11));
      },
    );
  });
}
