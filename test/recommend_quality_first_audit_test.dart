import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/recommend/comic_tag_cache.dart';
import 'package:wnacg/lab/recommend/discovery_screen.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_repository.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';

class _MemoryKv implements RecommendKvStore {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String> read(String key) async => values[key] ?? '';

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }
}

class _LocalSource implements RecommendLocalDataSource {
  @override
  Future<RecommendLocalDataset> loadTaggedLocalData({
    int historyLimit = defaultRecommendHistoryLimit,
  }) async => RecommendLocalDataset(
    taggedWorks: const <RecommendLocalWork>[],
    untaggedLocalCount: 0,
    taggedHistoryCount: 0,
    untaggedHistoryCount: 0,
  );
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

ComicSimple _comic(int id, {String title = ''}) => ComicSimple(
  id: id,
  title: title.isEmpty ? 'Work $id' : title,
  cover: '',
  favouriteId: 0,
);

Future<TagRecommendController> _buildController() async {
  final fixedTime = DateTime(2026, 12, 20, 12);
  final store = RecommendStore(
    kv: _MemoryKv(),
    nowMs: () => fixedTime.millisecondsSinceEpoch,
  );
  final controller = TagRecommendController(
    store: store,
    localDataSource: _LocalSource(),
    folderSource: _DummyFolderSource(),
    engine: const TagRecommendationEngine(
      config: TagEngineConfig(maxOrderedTags: 20),
    ),
    now: () => fixedTime,
  );
  await controller.setEnabled(true);
  await controller.applyImportedTags(
    orderedTags: const <String>['Alpha', 'Beta', 'Gamma', 'Delta'],
    excludedTags: const <String>['Blocked'],
  );
  return controller;
}

Widget _wrapScreen(Widget child) => MaterialApp(home: Scaffold(body: child));

void _useTallSurface(WidgetTester tester) {
  tester.view.physicalSize = const Size(1080, 2600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

String _enrichBannerText(WidgetTester tester) {
  final banner = find.byKey(wideDiscoveryEnrichStatusKey);
  expect(banner, findsOneWidget);
  final texts = tester
      .widgetList<Text>(
        find.descendant(of: banner, matching: find.byType(Text)),
      )
      .map((t) => t.data ?? '')
      .join(' ');
  return texts;
}

void main() {
  testWidgets(
    'auto-enrich filtered low-weight works are not resurrected from session.picks',
    (tester) async {
      _useTallSurface(tester);
      final controller = await _buildController();

      await tester.pumpWidget(
        _wrapScreen(
          RecommendDiscoveryScreen(
            controller: controller,
            currentSiteOriginForTest: () => 'https://www.wnacg.buzz',
            tagCacheForTest: ComicTagCache(kv: _MemoryKv()),
            autoFirstStageEnrichForTest: true,
            detailEnrichDelayForTest: Duration.zero,
            tagPageLoaderForTest: (tag, page) async {
              if (tag == 'Alpha') {
                return FetchComicResult(
                  comics: <ComicSimple>[_comic(1), _comic(2)],
                  currentPage: page,
                  maxPage: 1,
                );
              }
              if (tag == 'Beta') {
                return FetchComicResult(
                  comics: <ComicSimple>[_comic(3), _comic(4)],
                  currentPage: page,
                  maxPage: 1,
                );
              }
              return FetchComicResult(
                comics: <ComicSimple>[_comic(5), _comic(6)],
                currentPage: page,
                maxPage: 1,
              );
            },
            comicTagLoaderForTest: (id) async {
              if (id <= 4) {
                return const <String>['Alpha', 'Beta', 'Gamma', 'Delta'];
              }
              if (id == 5) {
                return const <String>['Delta']; // lowest positive -> filtered
              }
              return const <String>['Blocked']; // excluded
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(discoveryModeWideChipKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(wideDiscoverySearchButtonKey));
      await tester.pumpAndSettle();

      final status = _enrichBannerText(tester);
      expect(status, contains('排除含屏蔽标签 1 本'));
      expect(status, contains('已过滤不太符合的 1 本'));
      expect(find.byKey(discoveryItemKey(6)), findsNothing);
      expect(find.byKey(discoveryItemKey(5)), findsNothing);
      expect(find.byKey(discoveryItemKey(1)), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  for (final scenario in <({String name, Object error, String expectedText})>[
    (
      name: 'rateLimited (429)',
      error: const site.SiteHttpException('too many', statusCode: 429),
      expectedText: '站点请求较忙',
    ),
    (
      name: 'siteBlocked (challenge)',
      error: const site.SiteChallengeException('challenge'),
      expectedText: '站点',
    ),
  ]) {
    testWidgets(
      'appending a batch does not auto-enrich after ${scenario.name}',
      (tester) async {
        _useTallSurface(tester);
        final controller = await _buildController();
        var detailCalls = 0;

        await tester.pumpWidget(
          _wrapScreen(
            RecommendDiscoveryScreen(
              controller: controller,
              currentSiteOriginForTest: () => 'https://www.wnacg.buzz',
              tagCacheForTest: ComicTagCache(kv: _MemoryKv()),
              autoFirstStageEnrichForTest: true,
              detailEnrichDelayForTest: Duration.zero,
              tagPageLoaderForTest: (tag, page) async {
                final base = tag == 'Alpha'
                    ? 100
                    : tag == 'Beta'
                    ? 200
                    : tag == 'Gamma'
                    ? 300
                    : 400;
                return FetchComicResult(
                  comics: <ComicSimple>[_comic(base + page)],
                  currentPage: page,
                  maxPage: 3,
                );
              },
              comicTagLoaderForTest: (id) async {
                detailCalls++;
                throw scenario.error;
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(discoveryModeWideChipKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(wideDiscoverySearchButtonKey));
        await tester.pumpAndSettle();

        expect(detailCalls, 1);
        expect(_enrichBannerText(tester), contains(scenario.expectedText));

        await tester.ensureVisible(find.byKey(wideDiscoveryNextButtonKey));
        await tester.tap(find.byKey(wideDiscoveryNextButtonKey));
        await tester.pumpAndSettle();

        expect(
          detailCalls,
          1,
          reason: 'circuit breaker must block auto-enrich',
        );
        final statusAfterAppend = _enrichBannerText(tester);
        expect(statusAfterAppend, contains('尚未精准重排'));
        expect(statusAfterAppend, contains(scenario.expectedText));
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'appended unenriched count is preserved when manual enrich throws or cancels before finishing first item',
    (tester) async {
      _useTallSurface(tester);
      final controller = await _buildController();
      var detailCalls = 0;

      await tester.pumpWidget(
        _wrapScreen(
          RecommendDiscoveryScreen(
            controller: controller,
            currentSiteOriginForTest: () => 'https://www.wnacg.buzz',
            tagCacheForTest: ComicTagCache(kv: _MemoryKv()),
            autoFirstStageEnrichForTest: true,
            detailEnrichDelayForTest: Duration.zero,
            tagPageLoaderForTest: (tag, page) async {
              final base = tag == 'Alpha'
                  ? 10
                  : tag == 'Beta'
                  ? 20
                  : tag == 'Gamma'
                  ? 30
                  : 40;
              return FetchComicResult(
                comics: <ComicSimple>[_comic(base + page)],
                currentPage: page,
                maxPage: 3,
              );
            },
            comicTagLoaderForTest: (id) async {
              detailCalls++;
              if (detailCalls <= 3) {
                return const <String>['Alpha'];
              }
              throw StateError('transient failure');
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(discoveryModeWideChipKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(wideDiscoverySearchButtonKey));
      await tester.pumpAndSettle();
      expect(detailCalls, 3);

      // Append a new batch; auto-enrich runs and fails on all new items.
      await tester.ensureVisible(find.byKey(wideDiscoveryNextButtonKey));
      await tester.tap(find.byKey(wideDiscoveryNextButtonKey));
      await tester.pumpAndSettle();

      // Notice should still remind the user about unenriched appended works.
      expect(_enrichBannerText(tester), contains('尚未精准重排'));
      expect(tester.takeException(), isNull);
    },
  );
}
