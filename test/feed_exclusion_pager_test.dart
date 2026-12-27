import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/lab/discover/discover_access.dart';
import 'package:wnacg/lab/discover/discover_filter.dart';
import 'package:wnacg/lab/discover/discover_matcher.dart';
import 'package:wnacg/lab/discover/discover_models.dart';
import 'package:wnacg/lab/discover/discover_store.dart';
import 'package:wnacg/lab/discover/feed_exclusions.dart';
import 'package:wnacg/lab/discover/recommend_preference_bridge.dart';
import 'package:wnacg/lab/recommend/comic_tag_cache.dart';
import 'package:wnacg/lab/recommend/discovery_state_store.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_screen.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/screens/browser_screen.dart';
import 'package:wnacg/screens/components/feed_exclusion_widgets.dart';
import 'package:wnacg/screens/home_screen.dart';
import 'package:wnacg/screens/rank_category_filter.dart';
import 'package:wnacg/screens/rank_position_store.dart';
import 'package:wnacg/screens/rank_screen.dart';

const String _testOrigin = 'https://mirror-feed-excl.example.test';
const String _testOriginAlt = 'https://mirror-feed-excl-alt.example.test';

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

String _feedPageHtml(
  List<({int id, String title})> comics, {
  int currentPage = 1,
  int maxPage = 1,
}) {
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
  final paginator = maxPage > 1
      ? '<div class="paginator">'
            '${currentPage > 1 ? '<a href="/albums-index-page-${currentPage - 1}.html">上一页</a>' : ''}'
            '<span class="thispage">$currentPage</span>'
            '<a href="/albums-index-page-$maxPage.html">$maxPage</a>'
            '</div>'
      : '<div class="paginator"><span class="thispage">$currentPage</span></div>';
  return '<!doctype html><html><body>'
      '<div class="gallary_wrap"><ul class="cc">$items</ul></div>'
      '$paginator'
      '</body></html>';
}

String _homePageHtml(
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
        '<div class="info"><div class="title">'
        '<a href="/photos-index-aid-${item.id}.html">${item.title}</a>'
        '</div><div class="info_col">24張照片</div></div>'
        '</li>',
      );
    }
    buf.write('</ul></div>');
  }
  buf.write('</body></html>');
  return buf.toString();
}

int _pageFromUrl(Uri uri) {
  final match = RegExp(r'page-(\d+)').firstMatch(uri.path);
  if (match != null) {
    return int.tryParse(match.group(1)!) ?? 1;
  }
  return 1;
}

Future<void> _setPagerMode(PagerControllerMode mode) async {
  await methods.saveProperty(k: 'pager_controller_mode', v: mode.name);
  await initPagerControllerMode();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Directory? tempDir;
  HttpOverrides? originalOverrides;

  Future<void> initEnv(
    WidgetTester tester,
    String prefix, {
    PagerControllerMode pagerMode = PagerControllerMode.stream,
  }) async {
    await tester.runAsync(() async {
      tempDir = await Directory.systemTemp.createTemp(prefix);
      await initStorage(root: tempDir!.path);
      host_config.host = _testOrigin;
      await _setPagerMode(pagerMode);
    });
  }

  Future<TagRecommendController> setupRecommendController({
    List<String> excludedTags = const <String>[],
  }) async {
    labTagRecommendController.resetForTest();
    await labTagRecommendController.setEnabled(true);
    await labTagRecommendController.applyImportedTags(
      orderedTags: const <String>['纯爱'],
      excludedTags: excludedTags,
    );
    configureRecommendPreferenceBridgeForTest(
      RecommendPreferenceBridge(
        controller: labTagRecommendController,
        discoveryStateStore: DiscoveryStateStore(kv: _MemoryRecommendKv()),
        sessionReader: () => const BridgeSessionSnapshot(
          origin: _testOrigin,
          isLoggedIn: false,
          loginSessionVersion: 0,
        ),
        subscribeGlobalEvents: false,
      ),
    );
    return labTagRecommendController;
  }

  setUp(() {
    originalOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectNetwork();
    cache.configureImageCacheForTest(
      httpClientFactory: () =>
          throw const SocketException('Offline cover fixture'),
    );
    discoverFilterMetadata.clear();
    discoverMatcherProvider.resetForTest(assetLoader: (_) async => '');
    configureDiscoverAccessForTest(initialEnabled: false, markLoaded: true);
    configureDiscoverFeedExclusionsForTest(
      initialOptIn: false,
      markLoaded: true,
    );
    resetDiscoverForTest(resetMatcher: false);
    discoverFeedRuleCache.clear();
  });

  tearDown(() async {
    HttpOverrides.global = originalOverrides;
    cache.resetImageCacheForTest();
    site.setSiteHttpClient(null);
    labTagRecommendController.resetForTest();
    resetRecommendPreferenceBridgeForTest();
    resetDiscoverAccessForTest();
    resetDiscoverFeedExclusionsForTest();
    resetDiscoverForTest();
    discoverFeedRuleCache.clear();
    discoverFilterMetadata.clear();
    await sharedComicTagCache.clear();
    await closeStorage();
    if (tempDir != null && await tempDir!.exists()) {
      await tempDir!.delete(recursive: true);
    }
    tempDir = null;
  });

  group('Updates (BrowserScreen) feed exclusions in ComicPager', () {
    testWidgets(
      'shows status strip with hidden count, toggles 查看全部/恢复过滤 with zero refetch, meets 44dp touch target, and opens RecommendScreen',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(390, 844));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await initEnv(tester, 'wnacg_updates_strip_');

        await tester.runAsync(() async {
          await setupRecommendController(excludedTags: const <String>['猎奇']);
          await sharedComicTagCache.putMetadataBatch(
            _testOrigin,
            <int, ({List<String> tags, int? pageCount, int? favoriteCount})>{
              101: (tags: <String>['猎奇'], pageCount: null, favoriteCount: null),
              102: (tags: <String>['猎奇'], pageCount: null, favoriteCount: null),
              103: (tags: <String>['纯爱'], pageCount: null, favoriteCount: null),
            },
          );
        });

        var networkCalls = 0;
        site.setSiteHttpClient(
          MockClient((request) async {
            networkCalls++;
            return _htmlResponse(
              _feedPageHtml(const [
                (id: 101, title: '被隐藏作品一'),
                (id: 102, title: '被隐藏作品二'),
                (id: 103, title: '正常显示作品'),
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

        expect(networkCalls, 1);
        expect(find.byKey(feedExclusionStatusStripKey), findsOneWidget);
        expect(find.text('已隐藏 2 项'), findsOneWidget);
        expect(find.text('查看全部'), findsOneWidget);
        expect(find.text('调整偏好'), findsOneWidget);
        expect(find.text('被隐藏作品一'), findsNothing);
        expect(find.text('被隐藏作品二'), findsNothing);
        expect(find.text('正常显示作品'), findsOneWidget);

        // Verify >= 44dp touch targets for both status strip actions.
        final showAllSize = tester.getSize(
          find.byKey(feedExclusionShowAllButtonKey),
        );
        final prefSize = tester.getSize(
          find.byKey(feedExclusionPreferencesButtonKey),
        );
        expect(showAllSize.height, greaterThanOrEqualTo(44));
        expect(prefSize.height, greaterThanOrEqualTo(44));

        // Tap 查看全部 -> reveals hidden items in place with zero extra network requests.
        await tester.tap(find.byKey(feedExclusionShowAllButtonKey));
        await tester.pumpAndSettle();

        expect(networkCalls, 1);
        expect(find.text('已临时显示全部（原隐藏 2 项）'), findsOneWidget);
        expect(find.text('恢复过滤'), findsOneWidget);
        expect(find.text('被隐藏作品一'), findsOneWidget);
        expect(find.text('被隐藏作品二'), findsOneWidget);
        expect(find.text('正常显示作品'), findsOneWidget);

        // Tap 恢复过滤 -> re-hides excluded items with zero extra network requests.
        await tester.tap(find.byKey(feedExclusionShowAllButtonKey));
        await tester.pumpAndSettle();

        expect(networkCalls, 1);
        expect(find.text('已隐藏 2 项'), findsOneWidget);
        expect(find.text('被隐藏作品一'), findsNothing);
        expect(find.text('正常显示作品'), findsOneWidget);

        // Tap 调整偏好 -> opens RecommendScreen.
        await tester.tap(find.byKey(feedExclusionPreferencesButtonKey));
        await tester.pumpAndSettle();
        expect(find.byType(RecommendScreen), findsOneWidget);
      },
    );

    testWidgets('keeps status strip hidden when no loaded items are excluded', (
      tester,
    ) async {
      await initEnv(tester, 'wnacg_updates_no_hidden_');
      site.setSiteHttpClient(
        MockClient((request) async {
          return _htmlResponse(
            _feedPageHtml(const [(id: 111, title: '普通漫画一')]),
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

      expect(find.byKey(feedExclusionStatusStripKey), findsNothing);
      expect(find.text('普通漫画一'), findsOneWidget);
    });

    testWidgets(
      'renders filter-empty view with 加载下一页, 查看全部, and 调整偏好 in stream mode and loads page 2 on tap',
      (tester) async {
        await initEnv(
          tester,
          'wnacg_updates_empty_stream_',
          pagerMode: PagerControllerMode.stream,
        );
        await tester.runAsync(() async {
          await setupRecommendController(excludedTags: const <String>['猎奇']);
          await sharedComicTagCache.putMetadataBatch(
            _testOrigin,
            <int, ({List<String> tags, int? pageCount, int? favoriteCount})>{
              201: (tags: <String>['猎奇'], pageCount: null, favoriteCount: null),
              202: (tags: <String>['猎奇'], pageCount: null, favoriteCount: null),
              203: (tags: <String>['纯爱'], pageCount: null, favoriteCount: null),
            },
          );
        });

        site.setSiteHttpClient(
          MockClient((request) async {
            final page = _pageFromUrl(request.url);
            if (page == 1) {
              return _htmlResponse(
                _feedPageHtml(
                  const [
                    (id: 201, title: '第一页隐藏一'),
                    (id: 202, title: '第一页隐藏二'),
                  ],
                  currentPage: 1,
                  maxPage: 2,
                ),
              );
            }
            return _htmlResponse(
              _feedPageHtml(
                const [(id: 203, title: '第二页可见作品')],
                currentPage: 2,
                maxPage: 2,
              ),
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

        expect(find.byKey(feedExclusionEmptyViewKey), findsOneWidget);
        expect(find.byKey(feedExclusionEmptyLoadNextKey), findsOneWidget);
        expect(find.byKey(feedExclusionEmptyShowAllKey), findsOneWidget);
        expect(find.byKey(feedExclusionEmptyPreferencesKey), findsOneWidget);
        expect(find.text('加载下一页'), findsOneWidget);
        expect(find.text('暂无漫画'), findsNothing);

        // Tap 加载下一页 -> fetches page 2 and shows page 2 visible comic.
        await tester.tap(find.byKey(feedExclusionEmptyLoadNextKey));
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 120));
        });
        await tester.pumpAndSettle();

        expect(find.byKey(feedExclusionEmptyViewKey), findsNothing);
        expect(find.text('第二页可见作品'), findsOneWidget);
        expect(find.text('已隐藏 2 项'), findsOneWidget);
      },
    );

    testWidgets(
      'renders filter-empty view in paged mode and loads page 2 on tap',
      (tester) async {
        await initEnv(
          tester,
          'wnacg_updates_empty_paged_',
          pagerMode: PagerControllerMode.pager,
        );
        await tester.runAsync(() async {
          await setupRecommendController(excludedTags: const <String>['猎奇']);
          await sharedComicTagCache.putMetadataBatch(
            _testOrigin,
            <int, ({List<String> tags, int? pageCount, int? favoriteCount})>{
              211: (tags: <String>['猎奇'], pageCount: null, favoriteCount: null),
              212: (tags: <String>['纯爱'], pageCount: null, favoriteCount: null),
            },
          );
        });

        site.setSiteHttpClient(
          MockClient((request) async {
            final page = _pageFromUrl(request.url);
            if (page == 1) {
              return _htmlResponse(
                _feedPageHtml(
                  const [(id: 211, title: '分页第一页隐藏')],
                  currentPage: 1,
                  maxPage: 2,
                ),
              );
            }
            return _htmlResponse(
              _feedPageHtml(
                const [(id: 212, title: '分页第二页可见')],
                currentPage: 2,
                maxPage: 2,
              ),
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

        expect(find.byKey(feedExclusionEmptyViewKey), findsOneWidget);
        expect(find.byKey(feedExclusionEmptyLoadNextKey), findsOneWidget);

        await tester.tap(find.byKey(feedExclusionEmptyLoadNextKey));
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 120));
        });
        await tester.pumpAndSettle();

        expect(find.byKey(feedExclusionEmptyViewKey), findsNothing);
        expect(find.text('分页第二页可见'), findsOneWidget);
        expect(find.byKey(feedExclusionStatusStripKey), findsNothing);
      },
    );

    testWidgets(
      'live-updates mounted Updates feed when labTagRecommendController or discoverFeedExclusionsOptIn changes with zero extra network calls',
      (tester) async {
        await initEnv(tester, 'wnacg_updates_live_');
        late TagRecommendController recommend;
        await tester.runAsync(() async {
          recommend = await setupRecommendController(
            excludedTags: const <String>[],
          );
          await sharedComicTagCache.putMetadataBatch(
            _testOrigin,
            <int, ({List<String> tags, int? pageCount, int? favoriteCount})>{
              301: (tags: <String>['机翻'], pageCount: null, favoriteCount: null),
              302: (tags: <String>['纯爱'], pageCount: null, favoriteCount: null),
            },
          );
        });

        configureDiscoverAccessForTest(initialEnabled: true, markLoaded: true);
        configureDiscoverFeedExclusionsForTest(
          initialOptIn: false,
          markLoaded: true,
        );
        resetDiscoverForTest(
          ruleRepository: DiscoverRuleRepository(
            readProperty: (_) async => DiscoverRuleSet(const <DiscoverRule>[
              DiscoverRule(
                id: 'title-rule',
                kind: DiscoverRuleKind.exclude,
                keyword: '广告',
              ),
            ]).encodeJson(),
            writeProperty: (_, _) async {},
          ),
          resetMatcher: false,
        );

        var networkCalls = 0;
        site.setSiteHttpClient(
          MockClient((request) async {
            networkCalls++;
            return _htmlResponse(
              _feedPageHtml(const [
                (id: 301, title: '标签测试作品'),
                (id: 302, title: '广告测试作品'),
                (id: 303, title: '常驻可见作品'),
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

        expect(networkCalls, 1);
        expect(find.byKey(feedExclusionStatusStripKey), findsNothing);
        expect(find.text('标签测试作品'), findsOneWidget);
        expect(find.text('广告测试作品'), findsOneWidget);

        // 1. Add excluded tag in Reading Preferences -> updates immediately without refetch.
        await tester.runAsync(() async {
          await recommend.applyImportedTags(
            orderedTags: const <String>['纯爱'],
            excludedTags: const <String>['机翻'],
          );
          await Future<void>.delayed(const Duration(milliseconds: 60));
        });
        await tester.pumpAndSettle();

        expect(networkCalls, 1);
        expect(find.text('已隐藏 1 项'), findsOneWidget);
        expect(find.text('标签测试作品'), findsNothing);
        expect(find.text('广告测试作品'), findsOneWidget);

        // 2. Toggle discoverFeedExclusionsOptIn on -> title rule also hides 广告测试作品.
        discoverFeedExclusionsOptIn.value = true;
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 60));
        });
        await tester.pumpAndSettle();

        expect(networkCalls, 1);
        expect(find.text('已隐藏 2 项'), findsOneWidget);
        expect(find.text('标签测试作品'), findsNothing);
        expect(find.text('广告测试作品'), findsNothing);
        expect(find.text('常驻可见作品'), findsOneWidget);
      },
    );

    testWidgets(
      'resets temporary show-all on host change and respects large system text scaling without overflow',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(360, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await initEnv(tester, 'wnacg_updates_reset_scale_');

        configureDiscoverAccessForTest(initialEnabled: true, markLoaded: true);
        configureDiscoverFeedExclusionsForTest(
          initialOptIn: true,
          markLoaded: true,
        );
        resetDiscoverForTest(
          ruleRepository: DiscoverRuleRepository(
            readProperty: (_) async => DiscoverRuleSet(const <DiscoverRule>[
              DiscoverRule(
                id: 'r1',
                kind: DiscoverRuleKind.exclude,
                keyword: '屏蔽词',
              ),
            ]).encodeJson(),
            writeProperty: (_, _) async {},
          ),
          resetMatcher: false,
        );

        site.setSiteHttpClient(
          MockClient((request) async {
            return _htmlResponse(
              _feedPageHtml(const [
                (id: 401, title: '屏蔽词作品'),
                (id: 402, title: '正常作品'),
              ]),
            );
          }),
        );

        await tester.pumpWidget(
          MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: const TextScaler.linear(1.8)),
              child: child!,
            ),
            home: const BrowserScreen(inMainTab: true),
          ),
        );
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 200));
        });
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(tester.takeException(), isNull);
        expect(find.text('已隐藏 1 项'), findsOneWidget);

        await tester.tap(find.byKey(feedExclusionShowAllButtonKey));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.text('恢复过滤'), findsOneWidget);
        expect(find.text('屏蔽词作品'), findsOneWidget);

        // Manual pull-to-refresh resets temporary show-all back to filtered state.
        await tester.fling(
          find.byType(Scrollable).first,
          const Offset(0, 300),
          1000,
        );
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 200));
        });
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));

        expect(find.text('查看全部'), findsOneWidget);
        expect(find.text('屏蔽词作品'), findsNothing);

        // Re-enable show-all, then switch host -> also resets temporary show-all.
        await tester.tap(find.byKey(feedExclusionShowAllButtonKey));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.text('恢复过滤'), findsOneWidget);
        expect(find.text('屏蔽词作品'), findsOneWidget);

        host_config.host = _testOriginAlt;
        host_config.hostEvent.value++;
        await tester.pump();
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 200));
        });
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(find.text('查看全部'), findsOneWidget);
        expect(find.text('屏蔽词作品'), findsNothing);
      },
    );
  });

  group('Ranking (RankScreen) feed exclusions in ComicPager', () {
    testWidgets(
      'stacks active category filter bar and exclusion status strip cleanly above TabBarView, toggles show-all with zero refetch, and resets show-all on period switch',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(390, 844));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await initEnv(tester, 'wnacg_rank_stack_');

        await tester.runAsync(() async {
          await setupRecommendController(excludedTags: const <String>['猎奇']);
          await sharedComicTagCache.putMetadataBatch(
            _testOrigin,
            <int, ({List<String> tags, int? pageCount, int? favoriteCount})>{
              501: (tags: <String>['猎奇'], pageCount: null, favoriteCount: null),
              502: (tags: <String>['纯爱'], pageCount: null, favoriteCount: null),
              503: (tags: <String>['猎奇'], pageCount: null, favoriteCount: null),
              504: (tags: <String>['纯爱'], pageCount: null, favoriteCount: null),
            },
          );
        });

        var networkCalls = 0;
        site.setSiteHttpClient(
          MockClient((request) async {
            networkCalls++;
            if (request.url.path.contains('week')) {
              return _htmlResponse(
                _feedPageHtml(const [
                  (id: 503, title: '周榜隐藏作品'),
                  (id: 504, title: '周榜可见作品'),
                ]),
              );
            }
            return _htmlResponse(
              _feedPageHtml(const [
                (id: 501, title: '日榜隐藏作品'),
                (id: 502, title: '日榜可见作品'),
              ]),
            );
          }),
        );

        final posStore = RankPositionStore(
          readProperty: (_) async => '',
          writeProperty: (_, _) async {},
        );
        final filterKv = <String, String>{};
        final filterStore = RankCategoryFilterStore(
          readProperty: (k) async => filterKv[k] ?? '',
          writeProperty: (k, v) async => filterKv[k] = v,
        );
        await filterStore.save(
          origin: _testOrigin,
          filter: RankCategoryFilter(categoryIds: const <String>['1']),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: RankScreen(
              inMainTab: true,
              positionStore: posStore,
              filterStore: filterStore,
            ),
          ),
        );
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 160));
        });
        await tester.pumpAndSettle();

        expect(find.byKey(rankActiveFilterBarKey), findsOneWidget);
        expect(find.byKey(feedExclusionStatusStripKey), findsOneWidget);
        expect(find.text('已隐藏 1 项'), findsOneWidget);
        expect(find.text('日榜隐藏作品'), findsNothing);
        expect(find.text('日榜可见作品'), findsOneWidget);

        // Verify clean vertical stacking with no clipping or overlap.
        final filterBarRect = tester.getRect(
          find.byKey(rankActiveFilterBarKey),
        );
        final stripRect = tester.getRect(
          find.byKey(feedExclusionStatusStripKey),
        );
        final tabViewRect = tester.getRect(find.byType(TabBarView));
        expect(filterBarRect.bottom, lessThanOrEqualTo(stripRect.top + 0.5));
        expect(stripRect.bottom, lessThanOrEqualTo(tabViewRect.top + 0.5));

        final callsBeforeToggle = networkCalls;
        await tester.tap(find.byKey(feedExclusionShowAllButtonKey));
        await tester.pumpAndSettle();

        expect(networkCalls, callsBeforeToggle);
        expect(find.text('恢复过滤'), findsOneWidget);
        expect(find.text('日榜隐藏作品'), findsOneWidget);

        // Switch ranking period from 日榜 -> 周榜 resets temporary show-all.
        await tester.tap(find.text('周榜'));
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 160));
        });
        await tester.pumpAndSettle();

        expect(find.text('查看全部'), findsOneWidget);
        expect(find.text('已隐藏 1 项'), findsOneWidget);
        expect(find.text('周榜隐藏作品'), findsNothing);
        expect(find.text('周榜可见作品'), findsOneWidget);
      },
    );

    testWidgets(
      'renders filter-empty view in RankScreen and updates live on preference change without refetch',
      (tester) async {
        await initEnv(tester, 'wnacg_rank_empty_live_');

        late TagRecommendController recommend;
        await tester.runAsync(() async {
          recommend = await setupRecommendController(
            excludedTags: const <String>['猎奇'],
          );
          await sharedComicTagCache.putMetadataBatch(
            _testOrigin,
            <int, ({List<String> tags, int? pageCount, int? favoriteCount})>{
              601: (tags: <String>['猎奇'], pageCount: null, favoriteCount: null),
              602: (tags: <String>['纯爱'], pageCount: null, favoriteCount: null),
            },
          );
        });

        var networkCalls = 0;
        site.setSiteHttpClient(
          MockClient((request) async {
            networkCalls++;
            final page = _pageFromUrl(request.url);
            if (page == 1) {
              return _htmlResponse(
                _feedPageHtml(
                  const [(id: 601, title: '排行全部隐藏')],
                  currentPage: 1,
                  maxPage: 2,
                ),
              );
            }
            return _htmlResponse(
              _feedPageHtml(
                const [(id: 602, title: '排行第二页可见')],
                currentPage: 2,
                maxPage: 2,
              ),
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
          await Future<void>.delayed(const Duration(milliseconds: 160));
        });
        await tester.pumpAndSettle();

        expect(networkCalls, 1);
        expect(find.byKey(feedExclusionEmptyViewKey), findsOneWidget);
        expect(find.byKey(feedExclusionEmptyLoadNextKey), findsOneWidget);
        expect(find.byKey(feedExclusionEmptyShowAllKey), findsOneWidget);
        expect(find.byKey(feedExclusionEmptyPreferencesKey), findsOneWidget);
        expect(find.text('暂无排行数据'), findsNothing);

        // Removing excluded tag in Reading Preferences immediately restores the comic with zero refetch.
        await tester.runAsync(() async {
          await recommend.applyImportedTags(
            orderedTags: const <String>['纯爱'],
            excludedTags: const <String>[],
          );
          await Future<void>.delayed(const Duration(milliseconds: 60));
        });
        await tester.pumpAndSettle();

        expect(networkCalls, 1);
        expect(find.byKey(feedExclusionEmptyViewKey), findsNothing);
        expect(find.byKey(feedExclusionStatusStripKey), findsNothing);
        expect(find.text('排行全部隐藏'), findsOneWidget);
      },
    );

    testWidgets(
      'renders filter-empty view in RankScreen paged mode and loads page 2 on tap',
      (tester) async {
        await initEnv(
          tester,
          'wnacg_rank_empty_paged_',
          pagerMode: PagerControllerMode.pager,
        );
        await tester.runAsync(() async {
          await setupRecommendController(excludedTags: const <String>['猎奇']);
          await sharedComicTagCache.putMetadataBatch(
            _testOrigin,
            <int, ({List<String> tags, int? pageCount, int? favoriteCount})>{
              611: (tags: <String>['猎奇'], pageCount: null, favoriteCount: null),
              612: (tags: <String>['纯爱'], pageCount: null, favoriteCount: null),
            },
          );
        });

        site.setSiteHttpClient(
          MockClient((request) async {
            final page = _pageFromUrl(request.url);
            if (page == 1) {
              return _htmlResponse(
                _feedPageHtml(
                  const [(id: 611, title: '排行分页第一页隐藏')],
                  currentPage: 1,
                  maxPage: 2,
                ),
              );
            }
            return _htmlResponse(
              _feedPageHtml(
                const [(id: 612, title: '排行分页第二页可见')],
                currentPage: 2,
                maxPage: 2,
              ),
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
          await Future<void>.delayed(const Duration(milliseconds: 160));
        });
        await tester.pumpAndSettle();

        expect(find.byKey(feedExclusionEmptyViewKey), findsOneWidget);
        expect(find.byKey(feedExclusionEmptyLoadNextKey), findsOneWidget);

        await tester.tap(find.byKey(feedExclusionEmptyLoadNextKey));
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 160));
        });
        await tester.pumpAndSettle();

        expect(find.byKey(feedExclusionEmptyViewKey), findsNothing);
        expect(find.text('排行分页第二页可见'), findsOneWidget);
        expect(find.byKey(feedExclusionStatusStripKey), findsNothing);
      },
    );
  });

  group('Home (HomeScreen) feed exclusions', () {
    testWidgets(
      'combines multi-source rules, shows status strip, toggles 查看全部/恢复过滤 with zero refetch, and opens RecommendScreen',
      (tester) async {
        await initEnv(tester, 'wnacg_home_excl_partial_');
        await tester.runAsync(() async {
          await setupRecommendController(excludedTags: const <String>['猎奇']);
          configureDiscoverAccessForTest(
            initialEnabled: true,
            markLoaded: true,
          );
          configureDiscoverFeedExclusionsForTest(
            initialOptIn: true,
            markLoaded: true,
          );
          await discoverRuleRepository.save(
            DiscoverSource.updates,
            DiscoverRuleSet(const <DiscoverRule>[
              DiscoverRule(
                id: 'u_mt',
                kind: DiscoverRuleKind.exclude,
                keyword: '机翻',
                target: DiscoverRuleTarget.title,
              ),
            ]),
          );
          await discoverRuleRepository.save(
            DiscoverSource.rank,
            DiscoverRuleSet(const <DiscoverRule>[
              DiscoverRule(
                id: 'r_ad',
                kind: DiscoverRuleKind.exclude,
                keyword: '广告',
                target: DiscoverRuleTarget.title,
              ),
            ]),
          );
          discoverFeedRuleCache.clear();
          await sharedComicTagCache.putMetadataBatch(
            _testOrigin,
            <int, ({List<String> tags, int? pageCount, int? favoriteCount})>{
              701: (tags: <String>['猎奇'], pageCount: null, favoriteCount: null),
              702: (tags: <String>['纯爱'], pageCount: null, favoriteCount: null),
            },
          );
        });

        var networkCalls = 0;
        site.setSiteHttpClient(
          MockClient((request) async {
            networkCalls++;
            return _htmlResponse(
              _homePageHtml([
                (
                  title: '最新上传',
                  morePath: '/albums.html',
                  items: [
                    (id: 701, title: '首页标签隐藏作品'),
                    (id: 702, title: '首页正常可见作品'),
                    (id: 703, title: '[机翻] 首页更新规则隐藏'),
                  ],
                ),
                (
                  title: '单行本',
                  morePath: '/albums-index-cate-6.html',
                  items: [(id: 704, title: '[广告] 首页排行规则隐藏')],
                ),
              ]),
            );
          }),
        );

        await tester.pumpWidget(const MaterialApp(home: HomeScreen()));
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 160));
        });
        await tester.pumpAndSettle();

        expect(networkCalls, 1);
        expect(find.byKey(feedExclusionStatusStripKey), findsOneWidget);
        expect(find.text('已隐藏 3 项'), findsOneWidget);
        expect(find.text('首页正常可见作品'), findsOneWidget);
        expect(find.text('首页标签隐藏作品'), findsNothing);
        expect(find.text('[机翻] 首页更新规则隐藏'), findsNothing);
        expect(find.text('单行本'), findsNothing);

        // Tap 查看全部 -> reveals all hidden comics and emptied section in memory.
        await tester.tap(find.byKey(feedExclusionShowAllButtonKey));
        await tester.pumpAndSettle();

        expect(networkCalls, 1);
        expect(find.text('已临时显示全部（原隐藏 3 项）'), findsOneWidget);
        expect(find.text('恢复过滤'), findsOneWidget);
        expect(find.text('首页标签隐藏作品'), findsOneWidget);
        expect(find.text('[机翻] 首页更新规则隐藏'), findsOneWidget);
        expect(find.text('单行本'), findsOneWidget);
        expect(find.text('[广告] 首页排行规则隐藏'), findsOneWidget);

        // Tap 恢复过滤 -> reapplies exclusions in memory.
        await tester.tap(find.byKey(feedExclusionShowAllButtonKey));
        await tester.pumpAndSettle();

        expect(networkCalls, 1);
        expect(find.text('已隐藏 3 项'), findsOneWidget);
        expect(find.text('首页标签隐藏作品'), findsNothing);
        expect(find.text('单行本'), findsNothing);

        // Tap 调整偏好 -> opens RecommendScreen.
        await tester.tap(find.byKey(feedExclusionPreferencesButtonKey));
        await tester.pumpAndSettle();
        expect(find.byType(RecommendScreen), findsOneWidget);
      },
    );

    testWidgets(
      'renders non-paginated empty recovery view when all Home sections are excluded, and resets show-all on pull-to-refresh',
      (tester) async {
        await initEnv(tester, 'wnacg_home_excl_empty_');
        await tester.runAsync(() async {
          await setupRecommendController(excludedTags: const <String>['猎奇']);
          await sharedComicTagCache.putMetadataBatch(
            _testOrigin,
            <int, ({List<String> tags, int? pageCount, int? favoriteCount})>{
              711: (tags: <String>['猎奇'], pageCount: null, favoriteCount: null),
              712: (tags: <String>['猎奇'], pageCount: null, favoriteCount: null),
            },
          );
        });

        var networkCalls = 0;
        site.setSiteHttpClient(
          MockClient((request) async {
            networkCalls++;
            return _htmlResponse(
              _homePageHtml([
                (
                  title: '最新上传',
                  morePath: '/albums.html',
                  items: [
                    (id: 711, title: '首页全隐藏作品A'),
                    (id: 712, title: '首页全隐藏作品B'),
                  ],
                ),
              ]),
            );
          }),
        );

        await tester.pumpWidget(const MaterialApp(home: HomeScreen()));
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 160));
        });
        await tester.pumpAndSettle();

        expect(networkCalls, 1);
        expect(find.byKey(feedExclusionStatusStripKey), findsOneWidget);
        expect(find.byKey(feedExclusionEmptyViewKey), findsOneWidget);
        expect(find.byKey(feedExclusionEmptyLoadNextKey), findsNothing);
        expect(find.text('首页已隐藏 2 项'), findsOneWidget);
        expect(find.byKey(feedExclusionEmptyShowAllKey), findsOneWidget);
        expect(find.byKey(feedExclusionEmptyPreferencesKey), findsOneWidget);

        // Tap 查看全部 inside empty recovery view -> reveals items with zero refetch.
        await tester.tap(find.byKey(feedExclusionEmptyShowAllKey));
        await tester.pumpAndSettle();

        expect(networkCalls, 1);
        expect(find.byKey(feedExclusionEmptyViewKey), findsNothing);
        expect(find.text('首页全隐藏作品A'), findsOneWidget);
        expect(find.text('恢复过滤'), findsOneWidget);

        // Manual pull-to-refresh resets temporary show-all state.
        await tester.drag(
          find.byKey(const PageStorageKey<String>('home_sections_list')),
          const Offset(0, 300),
        );
        await tester.pump();
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 220));
        });
        await tester.pumpAndSettle();

        expect(networkCalls, greaterThanOrEqualTo(2));
        expect(find.byKey(feedExclusionEmptyViewKey), findsOneWidget);
        expect(find.text('查看全部'), findsWidgets);
      },
    );

    testWidgets(
      'live-updates mounted HomeScreen on preference changes with zero refetch and resets show-all on host switch',
      (tester) async {
        await initEnv(tester, 'wnacg_home_excl_live_');
        late TagRecommendController recommend;
        await tester.runAsync(() async {
          recommend = await setupRecommendController(
            excludedTags: const <String>[],
          );
          configureDiscoverAccessForTest(
            initialEnabled: true,
            markLoaded: true,
          );
          configureDiscoverFeedExclusionsForTest(
            initialOptIn: false,
            markLoaded: true,
          );
          await discoverRuleRepository.save(
            DiscoverSource.rank,
            DiscoverRuleSet(const <DiscoverRule>[
              DiscoverRule(
                id: 'r_ad',
                kind: DiscoverRuleKind.exclude,
                keyword: '广告',
                target: DiscoverRuleTarget.title,
              ),
            ]),
          );
          discoverFeedRuleCache.clear();
          await sharedComicTagCache.putMetadataBatch(
            _testOrigin,
            <int, ({List<String> tags, int? pageCount, int? favoriteCount})>{
              721: (tags: <String>['猎奇'], pageCount: null, favoriteCount: null),
              722: (tags: <String>['纯爱'], pageCount: null, favoriteCount: null),
            },
          );
        });

        var networkCalls = 0;
        site.setSiteHttpClient(
          MockClient((request) async {
            networkCalls++;
            if (request.url.host == Uri.parse(_testOriginAlt).host) {
              return _htmlResponse(
                _homePageHtml([
                  (
                    title: '备用镜像最新',
                    morePath: '/albums.html',
                    items: [(id: 731, title: '备用镜像可见作品')],
                  ),
                ]),
              );
            }
            return _htmlResponse(
              _homePageHtml([
                (
                  title: '最新上传',
                  morePath: '/albums.html',
                  items: [
                    (id: 721, title: '实时更新标签隐藏'),
                    (id: 722, title: '实时更新保留作品'),
                    (id: 723, title: '广告测试作品'),
                  ],
                ),
              ]),
            );
          }),
        );

        await tester.pumpWidget(const MaterialApp(home: HomeScreen()));
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 160));
        });
        await tester.pumpAndSettle();

        expect(networkCalls, 1);
        expect(find.byKey(feedExclusionStatusStripKey), findsNothing);
        expect(find.text('实时更新标签隐藏'), findsOneWidget);
        expect(find.text('广告测试作品'), findsOneWidget);

        // 1. Add excluded tag in Reading Preferences -> Home hides 721 with zero refetch.
        await tester.runAsync(() async {
          await recommend.applyImportedTags(
            orderedTags: const <String>['纯爱'],
            excludedTags: const <String>['猎奇'],
          );
          await Future<void>.delayed(const Duration(milliseconds: 80));
        });
        await tester.pumpAndSettle();

        expect(networkCalls, 1);
        expect(find.text('已隐藏 1 项'), findsOneWidget);
        expect(find.text('实时更新标签隐藏'), findsNothing);
        expect(find.text('广告测试作品'), findsOneWidget);

        // 2. Enable Discover feed exclusions -> rank rule also hides 723 with zero refetch.
        await tester.runAsync(() async {
          discoverFeedExclusionsOptIn.value = true;
          await Future<void>.delayed(const Duration(milliseconds: 80));
        });
        await tester.pumpAndSettle();

        expect(networkCalls, 1);
        expect(find.text('已隐藏 2 项'), findsOneWidget);
        expect(find.text('广告测试作品'), findsNothing);

        // 3. Toggle temporary show-all on, then switch host -> show-all resets cleanly.
        await tester.tap(find.byKey(feedExclusionShowAllButtonKey));
        await tester.pumpAndSettle();
        expect(find.text('恢复过滤'), findsOneWidget);

        host_config.host = _testOriginAlt;
        host_config.hostEvent.value++;
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while (DateTime.now().isBefore(deadline) &&
            find.text('备用镜像可见作品').evaluate().isEmpty) {
          await tester.pump();
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)),
          );
          await tester.pump(const Duration(milliseconds: 25));
        }

        expect(networkCalls, 2);
        expect(find.text('备用镜像可见作品'), findsOneWidget);
        expect(find.byKey(feedExclusionStatusStripKey), findsNothing);
        expect(find.text('恢复过滤'), findsNothing);
      },
    );
  });
}
