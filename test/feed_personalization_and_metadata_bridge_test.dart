import 'dart:convert' show utf8;
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/home.dart' as home_backend;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/lab/discover/discover_access.dart';
import 'package:wnacg/lab/discover/discover_filter.dart';
import 'package:wnacg/lab/discover/discover_matcher.dart';
import 'package:wnacg/lab/discover/discover_models.dart';
import 'package:wnacg/lab/discover/discover_store.dart';
import 'package:wnacg/lab/discover/feed_exclusions.dart';
import 'package:wnacg/lab/discover/feed_personalization_coordinator.dart';
import 'package:wnacg/lab/discover/recommend_preference_bridge.dart';
import 'package:wnacg/lab/recommend/comic_tag_cache.dart';
import 'package:wnacg/lab/recommend/discover_exclusion_bridge.dart';
import 'package:wnacg/lab/recommend/discovery_screen.dart';
import 'package:wnacg/lab/recommend/discovery_state_store.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_repository.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/share/reading_list_store.dart';
import 'package:wnacg/screens/browser_screen.dart';
import 'package:wnacg/screens/comic_info_screen.dart';
import 'package:wnacg/screens/components/main_tab_header.dart';
import 'package:wnacg/screens/home_screen.dart';
import 'package:wnacg/screens/rank_screen.dart';

class _RejectHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Direct network calls disabled in test');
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
        maxPage: 1,
      );
}

ComicSimple _comic(int id, String title, {int? pageCount = 24}) => ComicSimple(
  id: id,
  title: title,
  cover: '',
  favouriteId: 0,
  pageCount: pageCount,
);

http.Response _htmlResponse(String html) => http.Response.bytes(
  utf8.encode(html),
  200,
  headers: const <String, String>{'content-type': 'text/html; charset=utf-8'},
);

String _homeHtml(
  List<({String title, String? morePath, List<({int id, String title})> items})>
  sections,
) {
  final buf = StringBuffer('<!doctype html><html><body>');
  for (final sec in sections) {
    buf.write('<div class="title_sort">');
    buf.write('<div class="title_h2">${sec.title}</div>');
    if (sec.morePath != null) {
      buf.write('<div class="r"><a href="${sec.morePath}">更多</a></div>');
    }
    buf.write('</div><div class="bodywrap"><ul class="cc">');
    for (final item in sec.items) {
      buf.write('''
<li class="gallary_item">
  <div class="pic_box"><a href="/photos-index-aid-${item.id}.html" title="${item.title}">
    <img src="/cover/${item.id}.webp" /></a></div>
  <div class="info">
    <div class="title"><a href="/photos-index-aid-${item.id}.html">${item.title}</a></div>
    <div class="info_col">24張照片</div>
  </div>
</li>''');
    }
    buf.write('</ul></div>');
  }
  buf.write('</body></html>');
  return buf.toString();
}

Future<TagRecommendController> _createEnabledController({
  List<String> importedTags = const <String>['纯爱'],
}) async {
  final kv = _MemoryRecommendKv();
  final controller = TagRecommendController(
    store: RecommendStore(kv: kv),
    localDataSource: _StubLocalDataSource(RecommendLocalDataset.empty),
    folderSource: _DummyFolderSource(),
  );
  await controller.setEnabled(true);
  await controller.applyImportedTags(
    orderedTags: importedTags,
    excludedTags: const <String>[],
  );
  await controller.loadView();
  return controller;
}

ReadingListStore _memoryReadingListStore() {
  final mem = <String, String>{};
  return ReadingListStore(
    read: (k) async => mem[k],
    write: (k, v) async => mem[k] = v,
  );
}

DiscoveryStateStore _memoryDiscoveryStateStore() {
  return DiscoveryStateStore(kv: _MemoryRecommendKv());
}

Future<DiscoveryModePreferenceStore> _memoryModeStore({
  bool? initialWide,
}) async {
  final store = DiscoveryModePreferenceStore(kv: _MemoryRecommendKv());
  if (initialWide != null) {
    await store.save(initialWide);
  }
  return store;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  HttpOverrides? previousHttpOverrides;
  final tempDirs = <Directory>[];

  Future<void> pumpUntil(
    WidgetTester tester,
    bool Function() predicate, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    final sw = Stopwatch()..start();
    while (sw.elapsed < timeout) {
      await tester.pump();
      if (predicate()) return;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 25));
      if (predicate()) return;
    }
    fail('Condition not satisfied within ${timeout.inMilliseconds}ms');
  }

  setUp(() {
    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectHttpOverrides();
    host_config.host = 'https://www.wnacg.buzz';
    cache.configureImageCacheForTest(
      httpClientFactory: () =>
          throw const SocketException('Offline cover fixture'),
    );
    discoverStore.clear();
    discoverFilterMetadata.clear();
    discoverFeedRuleCache.clear();
    resetDiscoverAccessForTest();
    resetDiscoverFeedExclusionsForTest();
    resetDiscoverForTest();
    resetRecommendPreferenceBridgeForTest();
    resetDiscoverExclusionBridgeForTest();
    resetFeedPersonalizationCoordinatorForTest();
  });

  tearDown(() async {
    site.setSiteHttpClient(null);
    site.closeSiteHttpClient();
    cache.resetImageCacheForTest();
    discoverStore.clear();
    discoverFilterMetadata.clear();
    discoverFeedRuleCache.clear();
    resetDiscoverAccessForTest();
    resetDiscoverFeedExclusionsForTest();
    resetDiscoverForTest();
    resetRecommendPreferenceBridgeForTest();
    resetDiscoverExclusionBridgeForTest();
    resetFeedPersonalizationCoordinatorForTest();
    await closeStorage();
    HttpOverrides.global = previousHttpOverrides;
    for (final dir in List<Directory>.from(tempDirs)) {
      if (await dir.exists()) {
        try {
          await dir.delete(recursive: true);
        } catch (_) {}
      }
    }
    tempDirs.clear();
  });

  group('FeedPersonalizationCoordinator unit tests', () {
    test(
      'personalizeHomePage combines rules across sources + bridged prefs, honors keepException, drops empty sections, and observes Creator Watch',
      () async {
        const origin = 'https://www.wnacg.buzz';
        final observedIds = <int>[];
        final metadata = DiscoverFilterMetadataIndex();
        final tagCache = ComicTagCache(kv: _MemoryRecommendKv());
        await tagCache.putMetadataBatch(origin, <int, ({List<String> tags, int? pageCount, int? favoriteCount})>{
          102: (tags: <String>['猎奇', '重口'], pageCount: null, favoriteCount: null),
          103: (tags: <String>['猎奇', '白名单'], pageCount: null, favoriteCount: null),
        });

        final updatesRules = DiscoverRuleSet(const <DiscoverRule>[
          DiscoverRule(
            id: 'e_title',
            kind: DiscoverRuleKind.exclude,
            keyword: '机翻',
            target: DiscoverRuleTarget.title,
          ),
          DiscoverRule(
            id: 'k_tag',
            kind: DiscoverRuleKind.keepException,
            keyword: '白名单',
            target: DiscoverRuleTarget.tag,
          ),
        ]);
        final rankRules = DiscoverRuleSet(const <DiscoverRule>[
          DiscoverRule(
            id: 'e_tag',
            kind: DiscoverRuleKind.exclude,
            keyword: '猎奇',
            target: DiscoverRuleTarget.tag,
          ),
        ]);
        final bridged = BridgedRecommendPreferences(
          active: true,
          dislikedWorkIds: const <int>{201},
        );

        final coordinator = FeedPersonalizationCoordinator(
          observeCreators: (comics) async {
            observedIds.addAll(comics.map((c) => c.id));
          },
          discoverFeedExclusionsEnabledReader: () => true,
          loadSourceRules: (source) async =>
              source == DiscoverSource.updates ? updatesRules : rankRules,
          loadBridgedPreferences: () async => bridged,
          ensureMatcherLoaded: () async => const DiscoverTextMatcher(),
          metadataIndex: metadata,
          tagCache: tagCache,
          hostReader: () => origin,
          accountScopeReader: () => 'guest',
        );

        final rawPage = home_backend.HomePageResult(
          sourceUri: Uri.parse('$origin/'),
          sections: <home_backend.HomeSection>[
            home_backend.HomeSection(
              id: 'latest',
              title: '最新更新',
              morePath: '/albums.html',
              cateId: '',
              items: <home_backend.HomeComicItem>[
                home_backend.HomeComicItem(
                  comic: _comic(101, '[机翻] 应被隐藏'),
                  subtitle: 's1',
                ),
                home_backend.HomeComicItem(
                  comic: _comic(102, '标签命中猎奇应被隐藏'),
                  subtitle: 's2',
                ),
                home_backend.HomeComicItem(
                  comic: _comic(103, '猎奇但命中保留例外'),
                  subtitle: 's3',
                  badges: const <String>['汉化'],
                ),
                home_backend.HomeComicItem(
                  comic: _comic(104, '未知标签必须保留'),
                  subtitle: 's4',
                ),
              ],
            ),
            home_backend.HomeSection(
              id: 'cate-5',
              title: '全部被隐藏的分区',
              morePath: '/albums-index-cate-5.html',
              cateId: '5',
              items: <home_backend.HomeComicItem>[
                home_backend.HomeComicItem(comic: _comic(201, '阅读偏好不喜欢')),
              ],
            ),
          ],
        );

        final filtered = await coordinator.personalizeHomePage(
          origin: origin,
          pageResult: rawPage,
          isStillCurrent: () => true,
        );

        expect(observedIds, equals(<int>[101, 102, 103, 104, 201]));
        expect(filtered.sections, hasLength(1));
        expect(filtered.sections.single.id, 'latest');
        expect(filtered.sections.single.cateId, '');
        expect(filtered.sourceUri, rawPage.sourceUri);
        expect(
          filtered.sections.single.items.map((i) => i.comic.id).toList(),
          equals(<int>[103, 104]),
        );
        expect(
          filtered.sections.single.items.first.badges,
          equals(const <String>['汉化']),
        );
        expect(metadata.needsMetadata, isTrue);
      },
    );

    test(
      'personalizeHomePage aborts filtering when host or account scope changes mid-flight',
      () async {
        var currentHost = 'https://www.wnacg.buzz';
        var currentScope = 'acct_a';
        var matcherLoaded = false;

        final coordinator = FeedPersonalizationCoordinator(
          observeCreators: (_) async {},
          discoverFeedExclusionsEnabledReader: () => true,
          loadSourceRules: (_) async {
            currentScope = 'acct_b';
            return DiscoverRuleSet(const <DiscoverRule>[
              DiscoverRule(
                id: 'e1',
                kind: DiscoverRuleKind.exclude,
                keyword: '机翻',
              ),
            ]);
          },
          loadBridgedPreferences: () async => BridgedRecommendPreferences.empty,
          ensureMatcherLoaded: () async {
            matcherLoaded = true;
            return const DiscoverTextMatcher();
          },
          metadataIndex: DiscoverFilterMetadataIndex(),
          hostReader: () => currentHost,
          accountScopeReader: () => currentScope,
        );

        final rawPage = home_backend.HomePageResult(
          sections: <home_backend.HomeSection>[
            home_backend.HomeSection(
              id: 'latest',
              title: '最新更新',
              items: <home_backend.HomeComicItem>[
                home_backend.HomeComicItem(comic: _comic(1, '[机翻] 作品')),
              ],
            ),
          ],
        );

        final result = await coordinator.personalizeHomePage(
          origin: currentHost,
          pageResult: rawPage,
          isStillCurrent: () => true,
        );

        expect(matcherLoaded, isFalse);
        expect(identical(result, rawPage), isTrue);
      },
    );
  });

  group('HomeScreen & RankScreen personalization and discovery shortcut', () {
    testWidgets(
      'HomeScreen filters excluded items, drops empty sections, observes Creator Watch, and keeps pull-to-refresh + host switching',
      (tester) async {
        final observedBatches = <List<int>>[];
        var requestCount = 0;

        site.setSiteHttpClient(
          MockClient((request) async {
            requestCount++;
            if (request.url.host == 'www.wnacg.buzz') {
              return _htmlResponse(
                _homeHtml([
                  (
                    title: '最新更新',
                    morePath: '/albums.html',
                    items: [
                      (id: 301, title: '[机翻] 首页隐藏作品'),
                      (id: 302, title: '[画师Alpha] 首页保留作品'),
                    ],
                  ),
                  (
                    title: '应被隐藏的空分区',
                    morePath: '/albums-index-cate-5.html',
                    items: [(id: 303, title: '[机翻] 唯一作品')],
                  ),
                ]),
              );
            }
            return _htmlResponse(
              _homeHtml([
                (
                  title: '镜像站最新',
                  morePath: '/albums.html',
                  items: [(id: 401, title: '镜像站可见作品')],
                ),
              ]),
            );
          }),
        );

        configureFeedPersonalizationCoordinatorForTest(
          FeedPersonalizationCoordinator(
            observeCreators: (comics) async {
              observedBatches.add(comics.map((c) => c.id).toList());
            },
            discoverFeedExclusionsEnabledReader: () => true,
            loadSourceRules: (source) async => source == DiscoverSource.updates
                ? DiscoverRuleSet(const <DiscoverRule>[
                    DiscoverRule(
                      id: 'e_mt',
                      kind: DiscoverRuleKind.exclude,
                      keyword: '机翻',
                      target: DiscoverRuleTarget.title,
                    ),
                  ])
                : DiscoverRuleSet.empty,
            loadBridgedPreferences: () async =>
                BridgedRecommendPreferences.empty,
            ensureMatcherLoaded: () async => const DiscoverTextMatcher(),
            metadataIndex: DiscoverFilterMetadataIndex(),
            accountScopeReader: () => 'guest',
          ),
        );

        await tester.pumpWidget(const MaterialApp(home: HomeScreen()));
        await pumpUntil(
          tester,
          () => find.text('[画师Alpha] 首页保留作品').evaluate().isNotEmpty,
        );

        expect(find.text('[机翻] 首页隐藏作品'), findsNothing);
        expect(find.text('应被隐藏的空分区'), findsNothing);
        expect(find.text('最新更新'), findsOneWidget);
        expect(observedBatches, isNotEmpty);
        expect(observedBatches.first, containsAll(<int>[301, 302, 303]));

        // Host switch reloads cleanly on the new mirror.
        host_config.host = 'https://www.wnacg.ru';
        host_config.hostEvent.value++;
        await pumpUntil(
          tester,
          () => find.text('镜像站可见作品').evaluate().isNotEmpty,
        );
        expect(find.text('[画师Alpha] 首页保留作品'), findsNothing);
        expect(requestCount, greaterThanOrEqualTo(2));

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 1));
      },
    );

    testWidgets(
      'HomeScreen, BrowserScreen, and RankScreen all wire mainTabDiscoveryActionKey to RecommendDiscoveryScreen',
      (tester) async {
        site.setSiteHttpClient(
          MockClient((request) async {
            return _htmlResponse(
              _homeHtml([
                (
                  title: '最新更新',
                  morePath: '/albums.html',
                  items: [(id: 501, title: '首页作品')],
                ),
              ]),
            );
          }),
        );

        for (final screen in <Widget>[
          const HomeScreen(),
          const BrowserScreen(inMainTab: true),
          const RankScreen(inMainTab: true),
        ]) {
          await tester.pumpWidget(MaterialApp(home: screen));
          await tester.pump();
          final discoveryButton = find.byKey(mainTabDiscoveryActionKey);
          expect(
            discoveryButton,
            findsOneWidget,
            reason: 'Expected discovery action on ${screen.runtimeType}',
          );
          await tester.tap(discoveryButton);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
          expect(
            find.byType(RecommendDiscoveryScreen),
            findsOneWidget,
            reason:
                'Expected tapping discovery on ${screen.runtimeType} to open RecommendDiscoveryScreen',
          );
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(seconds: 1));
        }
      },
    );
  });

  group('DiscoverExclusionBridge.load() metadata activation', () {
    test(
      'activates discoverFilterMetadata.needsMetadata for tag/uploader/completed rules and clears on disable or title-only without clobbering bridged prefs',
      () async {
        final metadata = DiscoverFilterMetadataIndex();
        var discoverOn = true;
        var updatesRules = DiscoverRuleSet(const <DiscoverRule>[
          DiscoverRule(
            id: 'e_tag',
            kind: DiscoverRuleKind.exclude,
            keyword: '猎奇',
            target: DiscoverRuleTarget.tag,
          ),
        ]);
        var rankRules = DiscoverRuleSet.empty;

        final kv = <String, String>{};
        final repo = DiscoverRuleRepository(
          readProperty: (k) async => kv[k] ?? '',
          writeProperty: (k, v) async => kv[k] = v,
        );
        await repo.save(DiscoverSource.updates, updatesRules);
        await repo.save(DiscoverSource.rank, rankRules);

        final bridge = DiscoverExclusionBridge(
          ruleRepository: repo,
          discoverEnabledReader: () => discoverOn,
          ensureDiscoverEnabledLoaded: () async {},
          accountScopeReader: () => 'guest',
          originReader: () => 'https://www.wnacg.buzz',
          matcherProvider: DiscoverMatcherProvider()..resetForTest(),
          metadataIndex: metadata,
        );

        expect(metadata.needsMetadata, isFalse);

        // Loading a tag rule activates needsMetadata immediately.
        final loaded = await bridge.load();
        expect(loaded.hasExclusions, isTrue);
        expect(metadata.needsMetadata, isTrue);

        // Even if BrowserScreen clears per-source rules (e.g. feed opt-in off),
        // DiscoverExclusionBridge's metadata flag keeps indexing active.
        metadata.setRules(DiscoverSource.updates, DiscoverRuleSet.empty);
        expect(metadata.needsMetadata, isTrue);

        // Switching to title-only rules clears the discover-bridge flag.
        await repo.save(
          DiscoverSource.updates,
          DiscoverRuleSet(const <DiscoverRule>[
            DiscoverRule(
              id: 'e_title',
              kind: DiscoverRuleKind.exclude,
              keyword: '机翻',
              target: DiscoverRuleTarget.title,
            ),
          ]),
        );
        final titleOnly = await bridge.load();
        expect(titleOnly.hasExclusions, isTrue);
        expect(metadata.needsMetadata, isFalse);

        // Uploader rule activates needsMetadata again.
        await repo.save(
          DiscoverSource.rank,
          DiscoverRuleSet(const <DiscoverRule>[
            DiscoverRule(
              id: 'e_uploader',
              kind: DiscoverRuleKind.exclude,
              keyword: 'spammer',
              target: DiscoverRuleTarget.uploader,
            ),
          ]),
        );
        await bridge.load();
        expect(metadata.needsMetadata, isTrue);

        // Disabling Discover clears discover-bridge metadata flag while
        // preserving unrelated Reading Preferences bridged flag.
        metadata.setBridgedNeedsMetadata(true);
        discoverOn = false;
        final disabled = await bridge.load();
        expect(disabled.hasExclusions, isFalse);
        expect(metadata.needsMetadata, isTrue);

        metadata.setBridgedNeedsMetadata(false);
        expect(metadata.needsMetadata, isFalse);
      },
    );

    testWidgets(
      'ComicInfoScreen indexes visited detail immediately after DiscoverExclusionBridge.load() activates needsMetadata',
      (tester) async {
        const origin = 'https://www.wnacg.buzz';
        host_config.host = origin;
        configureDiscoverAccessForTest(initialEnabled: true, markLoaded: true);

        final kv = <String, String>{};
        final repo = DiscoverRuleRepository(
          readProperty: (k) async => kv[k] ?? '',
          writeProperty: (k, v) async => kv[k] = v,
        );
        await repo.save(
          DiscoverSource.updates,
          DiscoverRuleSet(const <DiscoverRule>[
            DiscoverRule(
              id: 'e_uploader',
              kind: DiscoverRuleKind.exclude,
              keyword: 'BadUploader',
              target: DiscoverRuleTarget.uploader,
            ),
          ]),
        );

        final bridge = DiscoverExclusionBridge(
          ruleRepository: repo,
          discoverEnabledReader: () => true,
          ensureDiscoverEnabledLoaded: () async {},
          accountScopeReader: () => 'guest',
          originReader: () => origin,
          matcherProvider: DiscoverMatcherProvider()..resetForTest(),
        );

        expect(discoverFilterMetadata.needsMetadata, isFalse);
        await bridge.load();
        expect(discoverFilterMetadata.needsMetadata, isTrue);

        site.setSiteHttpClient(
          MockClient((request) async {
            if (request.url.path.contains('photos-index-aid-777.html')) {
              return _htmlResponse('''
<!doctype html><html><body>
  <div class="uwconn">
    <label>分類：同人誌</label>
    <label>頁數：24P</label>
    <a class="tagshow" href="/albums-index-tag-NTR.html">NTR</a>
    <p>簡介：測試作品</p>
  </div>
  <div class="uwuinfo"><p>BadUploader</p></div>
</body></html>''');
            }
            return _htmlResponse('<html><body></body></html>');
          }),
        );

        await tester.pumpWidget(
          MaterialApp(home: ComicInfoScreen(_comic(777, '測試詳情作品'))),
        );
        await pumpUntil(
          tester,
          () => discoverFilterMetadata.forOriginAndId(origin, 777) != null,
        );

        final indexed = discoverFilterMetadata.forOriginAndId(origin, 777)!;
        expect(indexed.tags, contains('NTR'));
        expect(indexed.uploaderName, 'BadUploader');

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 1));
      },
    );
  });

  group(
    'RecommendDiscoveryScreen tag-cache warming & _lookupDiscoverMetadata merge',
    () {
      testWidgets(
        'warms SQLite-persisted ComicTagCache on cold start (manual & wide) and merges with discoverFilterMetadata with zero extra network calls',
        (tester) async {
          const origin = 'https://www.wnacg.buzz';
          host_config.host = origin;
          configureDiscoverAccessForTest(
            initialEnabled: true,
            markLoaded: true,
          );

          final dir = await tester.runAsync(
            () => Directory.systemTemp.createTemp('wnacg_tag_warm_test_'),
          );
          tempDirs.add(dir!);
          await tester.runAsync(() async {
            await initStorage(root: dir.path);
          });

          // Populate SQLite cache in a prior "session", then instantiate a fresh
          // cold ComicTagCache with an empty in-memory LRU.
          await tester.runAsync(() async {
            final writerCache = ComicTagCache();
            await writerCache.load();
            await writerCache.putMetadataBatch(origin, <int, ({List<String> tags, int? pageCount, int? favoriteCount})>{
              901: (tags: <String>['猎奇'], pageCount: null, favoriteCount: null),
              902: (tags: <String>['猎奇', '白名单'], pageCount: null, favoriteCount: null),
              903: (tags: <String>['日常'], pageCount: null, favoriteCount: null),
            });
          });

          final coldTagCache = ComicTagCache();
          // Verify cold LRU is empty before RecommendDiscoveryScreen warms it.
          expect(coldTagCache.lookupEntry(origin, 901), isNull);

          final metadataIndex = DiscoverFilterMetadataIndex();
          final kv = <String, String>{};
          final repo = DiscoverRuleRepository(
            readProperty: (k) async => kv[k] ?? '',
            writeProperty: (k, v) async => kv[k] = v,
          );
          await repo.save(
            DiscoverSource.updates,
            DiscoverRuleSet(const <DiscoverRule>[
              DiscoverRule(
                id: 'e_tag',
                kind: DiscoverRuleKind.exclude,
                keyword: '猎奇',
                target: DiscoverRuleTarget.tag,
              ),
              DiscoverRule(
                id: 'k_tag',
                kind: DiscoverRuleKind.keepException,
                keyword: '白名单',
                target: DiscoverRuleTarget.tag,
              ),
              DiscoverRule(
                id: 'e_uploader',
                kind: DiscoverRuleKind.exclude,
                keyword: 'BlockedUp',
                target: DiscoverRuleTarget.uploader,
              ),
            ]),
          );
          final bridge = DiscoverExclusionBridge(
            ruleRepository: repo,
            discoverEnabledReader: () => true,
            ensureDiscoverEnabledLoaded: () async {},
            accountScopeReader: () => 'guest',
            originReader: () => origin,
            matcherProvider: DiscoverMatcherProvider()..resetForTest(),
            metadataIndex: metadataIndex,
          );

          // Pre-record uploader-only metadata for 903 in RAM index so we verify
          // _lookupDiscoverMetadata merges RAM uploader + cached tags.
          await bridge.load();
          metadataIndex.recordFetchedDetail(
            enabled: true,
            origin: origin,
            comicId: 903,
            metadata: const DiscoverDetailMetadata(uploaderName: 'BlockedUp'),
          );

          final controller = await _createEnabledController(
            importedTags: const <String>['纯爱'],
          );
          var tagLoaderCalls = 0;

          // 1) Manual mode: warms cold SQLite cache for batch candidates.
          await tester.pumpWidget(
            MaterialApp(
              home: RecommendDiscoveryScreen(
                controller: controller,
                stateStoreForTest: _memoryDiscoveryStateStore(),
                modePreferenceStoreForTest: await _memoryModeStore(
                  initialWide: false,
                ),
                readingListStoreForTest: _memoryReadingListStore(),
                discoverExclusionBridgeForTest: bridge,
                discoverMetadataIndexForTest: metadataIndex,
                tagCacheForTest: coldTagCache,
                currentSiteOriginForTest: () => origin,
                autoFirstStageEnrichForTest: false,
                tagPageLoaderForTest: (tag, page) async {
                  tagLoaderCalls++;
                  return FetchComicResult(
                    comics: <ComicSimple>[
                      _comic(901, 'SQLite缓存猎奇作品'),
                      _comic(902, 'SQLite缓存保留例外作品'),
                      _comic(903, '上传者命中排除作品'),
                      _comic(904, '无缓存正常作品'),
                    ],
                    currentPage: page,
                    maxPage: 1,
                  );
                },
              ),
            ),
          );
          await tester.pump();
          await tester.tap(find.byKey(discoverySearchButtonKey));
          await pumpUntil(
            tester,
            () => find.text('无缓存正常作品').evaluate().isNotEmpty,
          );

          expect(find.text('SQLite缓存猎奇作品'), findsNothing);
          expect(find.text('SQLite缓存保留例外作品'), findsOneWidget);
          expect(find.text('上传者命中排除作品'), findsNothing);
          expect(find.text('无缓存正常作品'), findsOneWidget);
          expect(tagLoaderCalls, 1);

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(seconds: 1));

          // 2) Wide mode: fresh cold cache also warms via warming loader before
          // WideDiscoverySession filters candidates.
          final coldWideCache = ComicTagCache();
          expect(coldWideCache.lookupEntry(origin, 901), isNull);

          var wideLoaderCalls = 0;
          await tester.pumpWidget(
            MaterialApp(
              home: RecommendDiscoveryScreen(
                controller: controller,
                stateStoreForTest: _memoryDiscoveryStateStore(),
                modePreferenceStoreForTest: await _memoryModeStore(
                  initialWide: true,
                ),
                readingListStoreForTest: _memoryReadingListStore(),
                discoverExclusionBridgeForTest: bridge,
                discoverMetadataIndexForTest: metadataIndex,
                tagCacheForTest: coldWideCache,
                currentSiteOriginForTest: () => origin,
                autoFirstStageEnrichForTest: false,
                tagPageLoaderForTest: (tag, page) async {
                  wideLoaderCalls++;
                  return FetchComicResult(
                    comics: <ComicSimple>[
                      _comic(901, '综合模式SQLite猎奇作品'),
                      _comic(902, '综合模式保留例外作品'),
                      _comic(904, '综合模式正常作品'),
                    ],
                    currentPage: page,
                    maxPage: 1,
                  );
                },
              ),
            ),
          );
          await tester.pump();
          await tester.tap(find.byKey(wideDiscoverySearchButtonKey));
          await pumpUntil(
            tester,
            () => find.text('综合模式正常作品').evaluate().isNotEmpty,
          );

          expect(find.text('综合模式SQLite猎奇作品'), findsNothing);
          expect(find.text('综合模式保留例外作品'), findsOneWidget);
          expect(find.text('综合模式正常作品'), findsOneWidget);
          expect(wideLoaderCalls, greaterThanOrEqualTo(1));

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(seconds: 1));
        },
      );
    },
  );
}
