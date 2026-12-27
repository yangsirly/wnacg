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
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/lab/discover/creator_watch_screen.dart';
import 'package:wnacg/lab/discover/discover_access.dart';
import 'package:wnacg/lab/discover/discover_filter.dart';
import 'package:wnacg/lab/discover/discover_store.dart';
import 'package:wnacg/lab/discover/feed_exclusions.dart';
import 'package:wnacg/lab/discover/recommend_preference_bridge.dart';
import 'package:wnacg/lab/recommend/comic_tag_cache.dart';
import 'package:wnacg/lab/recommend/discovery_screen.dart';
import 'package:wnacg/lab/recommend/discovery_state_store.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_detail_feedback.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/screens/browser_screen.dart';
import 'package:wnacg/screens/comic_info_screen.dart';
import 'package:wnacg/screens/components/comic_quick_action_sheet.dart';
import 'package:wnacg/screens/components/feed_exclusion_widgets.dart';
import 'package:wnacg/screens/home_screen.dart';

const String _testOrigin = 'https://mirror-browse-pers.example.test';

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

http.Response _htmlResponse(String html) => http.Response.bytes(
  utf8.encode(html),
  200,
  headers: const {'content-type': 'text/html; charset=utf-8'},
);

String _feedPageHtml(List<({int id, String title})> comics) {
  final items = comics
      .map(
        (c) =>
            '<li class="gallary_item">'
            '<div class="pic_box"><a href="/photos-index-aid-${c.id}.html" title="${c.title}">'
            '<img src="/cover/${c.id}.webp" /></a></div>'
            '<div class="info"><div class="title">'
            '<a href="/photos-index-aid-${c.id}.html">${c.title}</a>'
            '</div><div class="info_col">12張照片，創建於2026-01-01</div></div>'
            '</li>',
      )
      .join();
  return '<!doctype html><html><body>'
      '<div class="gallary_wrap"><ul class="cc">$items</ul></div>'
      '<div class="paginator"><span class="thispage">1</span></div>'
      '</body></html>';
}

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
      buf.write(
        '<li class="gallary_item">'
        '<div class="pic_box"><a href="/photos-index-aid-${item.id}.html" title="${item.title}">'
        '<img src="/cover/${item.id}.webp" /></a></div>'
        '<div class="info">'
        '<div class="title"><a href="/photos-index-aid-${item.id}.html">${item.title}</a></div>'
        '<div class="info_col">24張照片</div>'
        '</div>'
        '</li>',
      );
    }
    buf.write('</ul></div>');
  }
  buf.write('</body></html>');
  return buf.toString();
}

String _detailHtml({
  required int id,
  required String title,
  required List<String> tags,
}) {
  final tagsHtml = tags
      .map((t) => '<a class="tagshow" href="/albums-index-tag-$t.html">$t</a>')
      .join();
  return '''
<!doctype html>
<html>
<body>
  <div id="bodywrap">
    <h2>$title</h2>
    <div class="asTB">
      <div class="asTBcell uwthumb"><img src="//cdn.example/cover/$id.webp" /></div>
      <div class="asTBcell uwconn">
        <label>分類：同人誌</label>
        <label>頁數：24P</label>
        <div class="addtags">$tagsHtml</div>
        <p>簡介：測試作品</p>
      </div>
      <div class="asTBcell uwuinfo"><p>UploaderA</p></div>
    </div>
  </div>
</body>
</html>
''';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Directory? tempDir;
  HttpOverrides? originalOverrides;

  Future<void> initEnv(WidgetTester tester, String prefix) async {
    await tester.runAsync(() async {
      tempDir = await Directory.systemTemp.createTemp(prefix);
      await initStorage(root: tempDir!.path);
      host_config.host = _testOrigin;
      await methods.saveProperty(
        k: 'pager_controller_mode',
        v: PagerControllerMode.stream.name,
      );
      await initPagerControllerMode();
    });
  }

  Future<void> settleAsync(
    WidgetTester tester, {
    Duration realDelay = const Duration(milliseconds: 60),
  }) async {
    await tester.runAsync(() => Future<void>.delayed(realDelay));
    await tester.pumpAndSettle();
  }

  setUp(() {
    tempDir = null;
    originalOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectNetwork();
    host_config.host = _testOrigin;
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
    labTagRecommendController.resetForTest();
  });

  tearDown(() async {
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
    labTagRecommendController.resetForTest();
    await closeStorage();
    final dir = tempDir;
    if (dir != null && await dir.exists()) {
      await dir.delete(recursive: true);
    }
  });

  group('Solution 1: Exclusion gating, notifier sync, and Home reactivity', () {
    test(
      'DiscoveryStateStore.changes increments on dismiss and undismiss',
      () async {
        final store = DiscoveryStateStore(kv: _MemoryRecommendKv());
        var notifications = 0;
        void listener() => notifications++;
        DiscoveryStateStore.changes.addListener(listener);
        addTearDown(() => DiscoveryStateStore.changes.removeListener(listener));

        await store.dismiss(const <int>[101]);
        expect(notifications, 1);
        // Duplicate dismiss is a no-op and does not notify.
        await store.dismiss(const <int>[101]);
        expect(notifications, 1);

        await store.undismiss(const <int>[101]);
        expect(notifications, 2);
        // Duplicate undismiss is a no-op and does not notify.
        await store.undismiss(const <int>[101]);
        expect(notifications, 2);
      },
    );

    testWidgets(
      'Pushed category and tag BrowserScreen (inMainTab: false) enforce exclusions and show status strip',
      (WidgetTester tester) async {
        await initEnv(tester, 'wnacg_cat_excl_');
        final discoveryKv = _MemoryRecommendKv();
        final discoveryStore = DiscoveryStateStore(kv: discoveryKv);
        await tester.runAsync(() async {
          await discoveryStore.dismiss(const <int>[201]);
          await labTagRecommendController.setEnabled(true);
          configureRecommendPreferenceBridgeForTest(
            RecommendPreferenceBridge(
              controller: labTagRecommendController,
              discoveryStateStore: discoveryStore,
              sessionReader: () => const BridgeSessionSnapshot(
                origin: _testOrigin,
                isLoggedIn: false,
                loginSessionVersion: 0,
              ),
              subscribeGlobalEvents: false,
            ),
          );
        });

        var fetchCount = 0;
        site.setSiteHttpClient(
          MockClient((request) async {
            fetchCount++;
            return _htmlResponse(
              _feedPageHtml(const [
                (id: 201, title: '被忽略分类本'),
                (id: 202, title: '可见分类本'),
              ]),
            );
          }),
        );

        // Pushed category route (inMainTab: false) enforces exclusions.
        await tester.pumpWidget(
          const MaterialApp(home: BrowserScreen(cate: '1', inMainTab: false)),
        );
        await settleAsync(tester);

        expect(fetchCount, 1);
        expect(find.text('被忽略分类本'), findsNothing);
        expect(find.text('可见分类本'), findsOneWidget);
        expect(find.byKey(feedExclusionStatusStripKey), findsOneWidget);
        expect(find.text('已隐藏 1 项'), findsOneWidget);

        // Toggling show-all reveals the hidden item with zero refetch.
        await tester.tap(find.byKey(feedExclusionShowAllButtonKey));
        await tester.pumpAndSettle();
        expect(fetchCount, 1);
        expect(find.text('被忽略分类本'), findsOneWidget);

        // Explicit tag route still enforces dismissed work exclusions and shows
        // status strip (while exempting the exact requested tag itself).
        await tester.pumpWidget(
          const MaterialApp(home: BrowserScreen(tag: '純愛', inMainTab: false)),
        );
        await settleAsync(tester);
        expect(find.text('被忽略分类本'), findsNothing);
        expect(find.text('可见分类本'), findsOneWidget);
        expect(find.byKey(feedExclusionStatusStripKey), findsOneWidget);
        expect(find.text('已隐藏 1 项'), findsOneWidget);
      },
    );

    testWidgets(
      'Dismissing a work via DiscoveryStateStore updates mounted Updates BrowserScreen immediately with zero refetch',
      (WidgetTester tester) async {
        await initEnv(tester, 'wnacg_dismiss_sync_');
        final discoveryStore = DiscoveryStateStore(kv: _MemoryRecommendKv());
        await tester.runAsync(() async {
          await labTagRecommendController.setEnabled(true);
          configureRecommendPreferenceBridgeForTest(
            RecommendPreferenceBridge(
              controller: labTagRecommendController,
              discoveryStateStore: discoveryStore,
              sessionReader: () => const BridgeSessionSnapshot(
                origin: _testOrigin,
                isLoggedIn: false,
                loginSessionVersion: 0,
              ),
              subscribeGlobalEvents: false,
            ),
          );
        });

        var fetchCount = 0;
        site.setSiteHttpClient(
          MockClient((request) async {
            fetchCount++;
            return _htmlResponse(
              _feedPageHtml(const [
                (id: 301, title: '待忽略更新本'),
                (id: 302, title: '保留更新本'),
              ]),
            );
          }),
        );

        await tester.pumpWidget(
          const MaterialApp(home: BrowserScreen(inMainTab: true)),
        );
        await settleAsync(tester);

        expect(fetchCount, 1);
        expect(find.text('待忽略更新本'), findsOneWidget);
        expect(find.text('保留更新本'), findsOneWidget);

        // Dismiss without dislike via DiscoveryStateStore.
        await tester.runAsync(() => discoveryStore.dismiss(const <int>[301]));
        await settleAsync(tester);

        expect(fetchCount, 1);
        expect(find.text('待忽略更新本'), findsNothing);
        expect(find.text('保留更新本'), findsOneWidget);
        expect(find.byKey(feedExclusionStatusStripKey), findsOneWidget);
      },
    );

    testWidgets(
      'HomeScreen reacts to preference/dismissal changes in memory, shows status strip, and renders recovery view when all sections are hidden',
      (WidgetTester tester) async {
        await initEnv(tester, 'wnacg_home_react_');
        final discoveryStore = DiscoveryStateStore(kv: _MemoryRecommendKv());
        await tester.runAsync(() async {
          await labTagRecommendController.setEnabled(true);
          configureRecommendPreferenceBridgeForTest(
            RecommendPreferenceBridge(
              controller: labTagRecommendController,
              discoveryStateStore: discoveryStore,
              sessionReader: () => const BridgeSessionSnapshot(
                origin: _testOrigin,
                isLoggedIn: false,
                loginSessionVersion: 0,
              ),
              subscribeGlobalEvents: false,
            ),
          );
        });

        var fetchCount = 0;
        site.setSiteHttpClient(
          MockClient((request) async {
            fetchCount++;
            return _htmlResponse(
              _homeHtml(const [
                (
                  title: '最新同人誌',
                  morePath: '/albums-index-cate-1.html',
                  items: [(id: 401, title: '首页作品A'), (id: 402, title: '首页作品B')],
                ),
              ]),
            );
          }),
        );

        await tester.pumpWidget(const MaterialApp(home: HomeScreen()));
        await settleAsync(tester);

        expect(fetchCount, 1);
        expect(find.text('首页作品A'), findsOneWidget);
        expect(find.text('首页作品B'), findsOneWidget);
        expect(find.byKey(feedExclusionStatusStripKey), findsNothing);

        // Dismiss one item: Home re-filters locally with zero refetch and shows strip.
        await tester.runAsync(() => discoveryStore.dismiss(const <int>[401]));
        await settleAsync(tester);

        expect(fetchCount, 1);
        expect(find.text('首页作品A'), findsNothing);
        expect(find.text('首页作品B'), findsOneWidget);
        expect(find.byKey(feedExclusionStatusStripKey), findsOneWidget);
        expect(find.text('已隐藏 1 项'), findsOneWidget);

        // Dismiss the remaining item: all sections hidden -> shows FeedExclusionEmptyView.
        await tester.runAsync(() => discoveryStore.dismiss(const <int>[402]));
        await settleAsync(tester);

        expect(fetchCount, 1);
        expect(find.byKey(feedExclusionEmptyViewKey), findsOneWidget);
        expect(find.byKey(feedExclusionEmptyShowAllKey), findsOneWidget);
        expect(find.byKey(feedExclusionEmptyPreferencesKey), findsOneWidget);

        // Tapping 查看全部 restores all raw sections locally with zero refetch.
        await tester.tap(find.byKey(feedExclusionEmptyShowAllKey));
        await tester.pumpAndSettle();

        expect(fetchCount, 1);
        expect(find.text('首页作品A'), findsOneWidget);
        expect(find.text('首页作品B'), findsOneWidget);
      },
    );

    testWidgets(
      'ComicInfoScreen indexes detail tags into discoverFilterMetadata when Lab Discover is OFF and needsMetadata is true',
      (WidgetTester tester) async {
        await initEnv(tester, 'wnacg_detail_meta_off_');
        expect(discoverEnabled.value, isFalse);
        discoverFilterMetadata.setBridgedNeedsMetadata(true);
        expect(discoverFilterMetadata.needsMetadata, isTrue);

        site.setSiteHttpClient(
          MockClient(
            (request) async => _htmlResponse(
              _detailHtml(
                id: 501,
                title: '详情元数据索引测试',
                tags: const <String>['NTR', '純愛'],
              ),
            ),
          ),
        );

        await tester.pumpWidget(
          const MaterialApp(
            home: ComicInfoScreen(
              ComicSimple(
                id: 501,
                cover: '',
                title: '详情元数据索引测试',
                favouriteId: 0,
              ),
            ),
          ),
        );
        await settleAsync(tester, realDelay: const Duration(milliseconds: 120));

        final recorded = discoverFilterMetadata.forOriginAndId(
          normalizeDiscoverOrigin(_testOrigin),
          501,
        );
        expect(recorded, isNotNull);
        expect(recorded!.tags, containsAll(const <String>['NTR', '純愛']));
      },
    );
  });

  group('Solution 2: Personalization quick actions and inline discovery entry', () {
    testWidgets(
      'ComicQuickActionSheet shows Hide work, Watch creator, and Block tag conditionally and executes Hide + Undo',
      (WidgetTester tester) async {
        await initEnv(tester, 'wnacg_quick_actions_');
        final discoveryStore = DiscoveryStateStore(kv: _MemoryRecommendKv());
        final tagCache = ComicTagCache(kv: _MemoryRecommendKv());
        final recommendController = TagRecommendController(
          store: RecommendStore(kv: _MemoryRecommendKv()),
          engine: const TagRecommendationEngine(),
        );
        await tester.runAsync(() async {
          await recommendController.setEnabled(true);
          await tagCache.putMetadataBatch(_testOrigin, {
            601: (
              tags: const <String>['純愛', '短篇'],
              pageCount: 20,
              favoriteCount: null,
            ),
          });
        });

        const comicWithCreatorAndTags = ComicSimple(
          id: 601,
          cover: '',
          title: '[CircleA (ArtistB)] 测试作品',
          favouriteId: 0,
        );
        const plainComic = ComicSimple(
          id: 602,
          cover: '',
          title: '普通无括号无标签标题',
          favouriteId: 0,
        );

        late BuildContext hostContext;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) {
                  hostContext = context;
                  return const SizedBox.shrink();
                },
              ),
            ),
          ),
        );

        // 1. Comic with creator candidates + cached tags shows all 3 personalization actions.
        showComicQuickActionSheet(
          hostContext,
          comic: comicWithCreatorAndTags,
          discoveryStateStore: discoveryStore,
          recommendController: recommendController,
          tagCache: tagCache,
        );
        await tester.pumpAndSettle();

        expect(find.byKey(comicQuickActionHideKey), findsOneWidget);
        expect(find.byKey(comicQuickActionWatchCreatorKey), findsOneWidget);
        expect(find.byKey(comicQuickActionBlockTagKey), findsOneWidget);

        // Tap Hide work -> persists dismissal + shows Undo snackbar.
        await tester.tap(find.byKey(comicQuickActionHideKey));
        await settleAsync(tester);

        expect(discoveryStore.current.dismissedIds, contains(601));
        expect(find.text('撤销'), findsOneWidget);

        // Tap Undo -> undismisses comic.
        await tester.tap(find.text('撤销'));
        await settleAsync(tester);
        expect(discoveryStore.current.dismissedIds, isNot(contains(601)));

        // 2. Tap Watch creator -> opens CreatorWatchScreen.
        showComicQuickActionSheet(
          hostContext,
          comic: comicWithCreatorAndTags,
          discoveryStateStore: discoveryStore,
          recommendController: recommendController,
          tagCache: tagCache,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(comicQuickActionWatchCreatorKey));
        await tester.pumpAndSettle();
        expect(find.byType(CreatorWatchScreen), findsOneWidget);
        Navigator.of(hostContext).pop();
        await tester.pumpAndSettle();

        // 3. Tap Block tag -> opens local tag picker and excludes chosen tag.
        showComicQuickActionSheet(
          hostContext,
          comic: comicWithCreatorAndTags,
          discoveryStateStore: discoveryStore,
          recommendController: recommendController,
          tagCache: tagCache,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(comicQuickActionBlockTagKey));
        await tester.pumpAndSettle();
        expect(find.byKey(comicQuickActionBlockTagPickerKey), findsOneWidget);
        await tester.tap(find.widgetWithText(ActionChip, '短篇'));
        await tester.pumpAndSettle();
        expect(find.byKey(comicQuickActionBlockTagPickerKey), findsNothing);
        await tester.pump();
        await tester.pumpAndSettle();
        expect(
          recommendController.snapshot.stored.importedTags.excludedTags,
          contains('短篇'),
        );

        // 4. Plain comic without creator candidates or local tags hides Watch creator & Block tag.
        showComicQuickActionSheet(
          hostContext,
          comic: plainComic,
          discoveryStateStore: discoveryStore,
          recommendController: recommendController,
          tagCache: tagCache,
        );
        await tester.pumpAndSettle();
        expect(find.byKey(comicQuickActionHideKey), findsOneWidget);
        expect(find.byKey(comicQuickActionWatchCreatorKey), findsNothing);
        expect(find.byKey(comicQuickActionBlockTagKey), findsNothing);
      },
    );

    testWidgets(
      'RecommendDetailFeedbackButtons shows opt-in chip when disabled, enables with disclosure, and reveals Like/Dislike in place',
      (WidgetTester tester) async {
        final kv = _MemoryRecommendKv();
        final controller = TagRecommendController(
          store: RecommendStore(kv: kv),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: RecommendDetailFeedbackButtons(
                comicId: 701,
                tags: const <String>['純愛', '校服'],
                controller: controller,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(controller.isEnabled, isFalse);
        expect(find.byKey(comicInfoRecommendOptInKey), findsOneWidget);
        expect(find.byKey(comicInfoRecommendLikeKey), findsNothing);
        expect(find.byKey(comicInfoRecommendDislikeKey), findsNothing);

        // Tap opt-in chip -> disclosure dialog appears.
        await tester.tap(find.byKey(comicInfoRecommendOptInKey));
        await tester.pumpAndSettle();
        expect(find.byKey(comicInfoRecommendOptInConfirmKey), findsOneWidget);

        // Confirm -> enables Reading Preferences and reveals Like/Dislike in place.
        await tester.tap(find.byKey(comicInfoRecommendOptInConfirmKey));
        await tester.pumpAndSettle();

        expect(controller.isEnabled, isTrue);
        expect(find.byKey(comicInfoRecommendOptInKey), findsNothing);
        expect(find.byKey(comicInfoRecommendLikeKey), findsOneWidget);
        expect(find.byKey(comicInfoRecommendDislikeKey), findsOneWidget);
      },
    );

    testWidgets(
      'HomeScreen renders inline Personalized Discovery entry module and opens RecommendDiscoveryScreen with zero extra network calls',
      (WidgetTester tester) async {
        await initEnv(tester, 'wnacg_home_disc_entry_');

        var fetchCount = 0;
        site.setSiteHttpClient(
          MockClient((request) async {
            fetchCount++;
            return _htmlResponse(
              _homeHtml(const [
                (
                  title: '最新同人誌',
                  morePath: '/albums-index-cate-1.html',
                  items: [(id: 801, title: '首页测试本')],
                ),
              ]),
            );
          }),
        );

        await tester.pumpWidget(const MaterialApp(home: HomeScreen()));
        await settleAsync(tester);

        expect(fetchCount, 1);
        expect(find.byKey(homeDiscoveryEntryCardKey), findsOneWidget);
        expect(find.text('按需开启'), findsOneWidget);

        await tester.tap(find.byKey(homeDiscoveryEntryCardKey));
        await tester.pumpAndSettle();

        expect(find.byType(RecommendDiscoveryScreen), findsOneWidget);
        // Zero background network calls fired when opening discovery.
        expect(fetchCount, 1);
      },
    );

    testWidgets(
      'ComicInfoScreen renders Find similar works action and launches RecommendDiscoveryScreen seeded with comic tags',
      (WidgetTester tester) async {
        await initEnv(tester, 'wnacg_find_similar_');
        await tester.runAsync(() async {
          await labTagRecommendController.setEnabled(true);
        });

        var fetchCount = 0;
        site.setSiteHttpClient(
          MockClient((request) async {
            fetchCount++;
            return _htmlResponse(
              _detailHtml(
                id: 901,
                title: '相似作品种子测试',
                tags: const <String>['純愛', '校服'],
              ),
            );
          }),
        );

        await tester.pumpWidget(
          const MaterialApp(
            home: ComicInfoScreen(
              ComicSimple(
                id: 901,
                cover: '',
                title: '相似作品种子测试',
                favouriteId: 0,
              ),
            ),
          ),
        );
        await settleAsync(tester, realDelay: const Duration(milliseconds: 120));

        expect(fetchCount, 1);
        expect(find.byKey(comicInfoFindSimilarButtonKey), findsOneWidget);

        await tester.tap(find.byKey(comicInfoFindSimilarButtonKey));
        await settleAsync(tester, realDelay: const Duration(milliseconds: 120));

        final screenFinder = find.byType(RecommendDiscoveryScreen);
        expect(screenFinder, findsOneWidget);
        final discoveryScreen = tester.widget<RecommendDiscoveryScreen>(
          screenFinder,
        );
        expect(
          discoveryScreen.initialSeedTags,
          containsAll(const <String>['純愛', '校服']),
        );
        // Zero automatic tag page fetches on open.
        expect(fetchCount, 1);
      },
    );
  });
}
