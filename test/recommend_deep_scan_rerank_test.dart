import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/recommend/comic_tag_cache.dart';
import 'package:wnacg/lab/recommend/discovery_mixer.dart';
import 'package:wnacg/lab/recommend/discovery_screen.dart';
import 'package:wnacg/lab/recommend/discovery_session.dart';
import 'package:wnacg/lab/recommend/discovery_state_store.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_repository.dart';
import 'package:wnacg/lab/recommend/recommend_request_governor.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';
import 'package:wnacg/lab/recommend/wide_detail_enrichment.dart';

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

ComicSimple _comic(int id, {DateTime? listedDate}) => ComicSimple(
  id: id,
  cover: '',
  title: 'Work $id',
  favouriteId: 0,
  listedDate: listedDate,
);

Future<TagRecommendController> _buildController({
  List<String> orderedTags = const <String>['Alpha', 'Beta', 'Gamma'],
  List<String> excludedTags = const <String>['Blocked'],
}) async {
  final fixedTime = DateTime(2026, 12, 21, 12);
  final controller = TagRecommendController(
    store: RecommendStore(
      kv: _MemoryKv(),
      nowMs: () => fixedTime.millisecondsSinceEpoch,
    ),
    localDataSource: _LocalSource(),
    folderSource: _DummyFolderSource(),
    engine: const TagRecommendationEngine(
      config: TagEngineConfig(maxOrderedTags: 20),
    ),
    now: () => fixedTime,
  );
  await controller.setEnabled(true);
  await controller.applyImportedTags(
    orderedTags: orderedTags,
    excludedTags: excludedTags,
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

String _bannerText(WidgetTester tester, Key key) {
  final banner = find.byKey(key);
  expect(banner, findsOneWidget);
  return tester
      .widgetList<Text>(
        find.descendant(of: banner, matching: find.byType(Text)),
      )
      .map((t) => t.data ?? '')
      .join(' ');
}

void main() {
  testWidgets(
    'deep scan chains into automatic detail rerank and transitions stage labels',
    (tester) async {
      _useTallSurface(tester);
      final controller = await _buildController();
      final tagGate = Completer<void>();
      final detailGate = Completer<void>();
      final detailCalls = <int>[];
      var tagCalls = 0;

      await tester.pumpWidget(
        _wrapScreen(
          RecommendDiscoveryScreen(
            controller: controller,
            currentSiteOriginForTest: () => 'https://example.invalid',
            stateStoreForTest: DiscoveryStateStore(kv: _MemoryKv()),
            tagCacheForTest: ComicTagCache(kv: _MemoryKv()),
            autoFirstStageEnrichForTest: true,
            detailEnrichDelayForTest: Duration.zero,
            tagPageLoaderForTest: (tag, page) async {
              tagCalls++;
              await tagGate.future;
              return FetchComicResult(
                comics: <ComicSimple>[_comic(101), _comic(102)],
                currentPage: 1,
                maxPage: 1,
              );
            },
            comicTagLoaderForTest: (id) async {
              detailCalls.add(id);
              await detailGate.future;
              if (id == 101) {
                return const <String>['Alpha', 'Beta', 'UnrelatedOfficial'];
              }
              return const <String>['Alpha'];
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(discoveryModeWideChipKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(wideDiscoveryQualityScanButtonKey));
      await tester.pump();

      // Phase 1: deep recall in progress, detail rerank not started yet.
      final scanProgressText = tester
          .widget<Text>(find.byKey(wideDiscoveryScanProgressKey))
          .data!;
      expect(scanProgressText, contains('深度查找'));
      expect(detailCalls, isEmpty);

      // While deep recall is running, scan button is replaced by stop button so
      // duplicate clicks cannot start another concurrent scan.
      expect(find.byKey(wideDiscoveryQualityScanButtonKey), findsNothing);
      expect(find.byKey(wideDiscoveryStopScanButtonKey), findsOneWidget);
      expect(tagCalls, 1);

      // Complete deep recall -> automatically chains into detail enrichment.
      tagGate.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.byKey(wideDiscoveryEnrichProgressKey), findsOneWidget);
      expect(find.textContaining('正在精选详情标签'), findsOneWidget);
      expect(detailCalls, isNotEmpty);

      // Finish detail enrichment.
      detailGate.complete();
      await tester.pumpAndSettle();

      expect(find.byKey(wideDiscoveryEnrichStatusKey), findsOneWidget);
      expect(detailCalls.toSet(), equals(<int>{101, 102}));

      final reason101 = tester
          .widget<Text>(find.byKey(discoveryReasonKey(101)))
          .data!;
      expect(reason101, contains('Alpha'));
      expect(reason101, contains('Beta'));
      expect(reason101, isNot(contains('UnrelatedOfficial')));
      expect(reason101, isNot(contains('Gamma')));

      final reason102 = tester
          .widget<Text>(find.byKey(discoveryReasonKey(102)))
          .data!;
      expect(reason102, contains('命中偏好标签：Alpha'));
    },
  );

  testWidgets('tag page scan failure does not start detail rerank', (
    tester,
  ) async {
    _useTallSurface(tester);
    final controller = await _buildController();
    var detailCalls = 0;

    await tester.pumpWidget(
      _wrapScreen(
        RecommendDiscoveryScreen(
          controller: controller,
          currentSiteOriginForTest: () => 'https://example.invalid',
          stateStoreForTest: DiscoveryStateStore(kv: _MemoryKv()),
          tagCacheForTest: ComicTagCache(kv: _MemoryKv()),
          autoFirstStageEnrichForTest: true,
          detailEnrichDelayForTest: Duration.zero,
          tagPageLoaderForTest: (tag, page) async {
            throw Exception('network down');
          },
          comicTagLoaderForTest: (id) async {
            detailCalls++;
            return const <String>['Alpha'];
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(discoveryModeWideChipKey));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(wideDiscoveryQualityScanButtonKey));
    await tester.pumpAndSettle();

    expect(detailCalls, 0);
    expect(find.byKey(wideDiscoveryEnrichProgressKey), findsNothing);
    expect(find.byKey(wideDiscoveryEnrichStatusKey), findsNothing);
  });

  testWidgets('HTTP 429 during tag page scan does not start detail rerank', (
    tester,
  ) async {
    _useTallSurface(tester);
    final controller = await _buildController();
    var detailCalls = 0;

    await tester.pumpWidget(
      _wrapScreen(
        RecommendDiscoveryScreen(
          controller: controller,
          currentSiteOriginForTest: () => 'https://example.invalid',
          stateStoreForTest: DiscoveryStateStore(kv: _MemoryKv()),
          tagCacheForTest: ComicTagCache(kv: _MemoryKv()),
          autoFirstStageEnrichForTest: true,
          detailEnrichDelayForTest: Duration.zero,
          tagPageLoaderForTest: (tag, page) async =>
              throw const site.SiteHttpException(
                'Too Many Requests',
                statusCode: 429,
                retryAfter: Duration(seconds: 12),
              ),
          comicTagLoaderForTest: (id) async {
            detailCalls++;
            return const <String>['Alpha'];
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(discoveryModeWideChipKey));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(wideDiscoveryQualityScanButtonKey));
    await tester.pumpAndSettle();

    expect(detailCalls, 0);
    expect(find.byKey(wideDiscoveryNoticeBannerKey), findsOneWidget);
    expect(find.textContaining('HTTP 429'), findsOneWidget);
  });

  testWidgets(
    'site challenge during chained detail rerank stops further detail requests',
    (tester) async {
      _useTallSurface(tester);
      final controller = await _buildController();
      final detailCalls = <int>[];

      await tester.pumpWidget(
        _wrapScreen(
          RecommendDiscoveryScreen(
            controller: controller,
            currentSiteOriginForTest: () => 'https://example.invalid',
            stateStoreForTest: DiscoveryStateStore(kv: _MemoryKv()),
            tagCacheForTest: ComicTagCache(kv: _MemoryKv()),
            autoFirstStageEnrichForTest: true,
            detailEnrichDelayForTest: Duration.zero,
            tagPageLoaderForTest: (tag, page) async => FetchComicResult(
              comics: <ComicSimple>[for (var i = 201; i <= 206; i++) _comic(i)],
              currentPage: 1,
              maxPage: 1,
            ),
            comicTagLoaderForTest: (id) async {
              detailCalls.add(id);
              if (detailCalls.length == 2) {
                throw const site.SiteChallengeException('challenge');
              }
              return const <String>['Alpha'];
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(discoveryModeWideChipKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(wideDiscoveryQualityScanButtonKey));
      await tester.pumpAndSettle();

      expect(detailCalls.length, 2);
      expect(_bannerText(tester, wideDiscoveryEnrichStatusKey), contains('验证'));
    },
  );

  testWidgets(
    'zero positive preference match after rerank shows neutral copy without dumping official tags',
    (tester) async {
      _useTallSurface(tester);
      final controller = await _buildController(
        orderedTags: const <String>['Alpha'],
        excludedTags: const <String>[],
      );

      await tester.pumpWidget(
        _wrapScreen(
          RecommendDiscoveryScreen(
            controller: controller,
            currentSiteOriginForTest: () => 'https://example.invalid',
            stateStoreForTest: DiscoveryStateStore(kv: _MemoryKv()),
            tagCacheForTest: ComicTagCache(kv: _MemoryKv()),
            autoFirstStageEnrichForTest: true,
            detailEnrichDelayForTest: Duration.zero,
            tagPageLoaderForTest: (tag, page) async => FetchComicResult(
              comics: <ComicSimple>[_comic(301), _comic(302)],
              currentPage: 1,
              maxPage: 1,
            ),
            comicTagLoaderForTest: (id) async {
              if (id == 301) {
                return const <String>['Alpha', 'RandomOfficial1'];
              }
              return const <String>['UnmatchedOfficialA', 'UnmatchedOfficialB'];
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(discoveryModeWideChipKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(wideDiscoveryQualityScanButtonKey));
      await tester.pumpAndSettle();

      final reason301 = tester
          .widget<Text>(find.byKey(discoveryReasonKey(301)))
          .data!;
      expect(reason301, contains('命中偏好标签：Alpha'));
      expect(reason301, isNot(contains('RandomOfficial1')));

      // Under the strict quality gate, neutral (score == 0.0) candidates with
      // zero positive preference match are filtered out rather than backfilled.
      expect(find.byKey(discoveryReasonKey(302)), findsNothing);
      expect(find.textContaining('UnmatchedOfficialA'), findsNothing);
      expect(find.textContaining('UnmatchedOfficialB'), findsNothing);
    },
  );

  testWidgets(
    'low-score filtered work is not backfilled after deep scan rerank',
    (tester) async {
      _useTallSurface(tester);
      final controller = await _buildController(
        orderedTags: const <String>['Alpha', 'Beta', 'Gamma', 'Delta'],
        excludedTags: const <String>['Blocked'],
      );

      await tester.pumpWidget(
        _wrapScreen(
          RecommendDiscoveryScreen(
            controller: controller,
            currentSiteOriginForTest: () => 'https://example.invalid',
            stateStoreForTest: DiscoveryStateStore(kv: _MemoryKv()),
            tagCacheForTest: ComicTagCache(kv: _MemoryKv()),
            autoFirstStageEnrichForTest: true,
            detailEnrichDelayForTest: Duration.zero,
            tagPageLoaderForTest: (tag, page) async {
              if (tag == 'Alpha') {
                return FetchComicResult(
                  comics: <ComicSimple>[_comic(501), _comic(502)],
                  currentPage: page,
                  maxPage: 1,
                );
              }
              if (tag == 'Beta') {
                return FetchComicResult(
                  comics: <ComicSimple>[_comic(503), _comic(504)],
                  currentPage: page,
                  maxPage: 1,
                );
              }
              return FetchComicResult(
                comics: <ComicSimple>[_comic(505)],
                currentPage: page,
                maxPage: 1,
              );
            },
            comicTagLoaderForTest: (id) async {
              if (id <= 504) {
                return const <String>['Alpha', 'Beta', 'Gamma', 'Delta'];
              }
              return const <String>[
                'Delta',
              ]; // lowest relative score -> filtered
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(discoveryModeWideChipKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(wideDiscoveryQualityScanButtonKey));
      await tester.pumpAndSettle();

      expect(find.byKey(discoveryItemKey(501)), findsOneWidget);
      expect(find.byKey(discoveryItemKey(505)), findsNothing);
      expect(
        _bannerText(tester, wideDiscoveryEnrichStatusKey),
        contains('已过滤不太符合的 1 本'),
      );
    },
  );

  test(
    'formatDiscoveryMatchReason uses neutral copy when enriched with no match',
    () {
      expect(
        formatDiscoveryMatchReason(const <String>[], detailEnriched: true),
        '详情已核验（暂无正向偏好命中）',
      );
      expect(
        formatDiscoveryMatchReason(const <String>[], detailEnriched: false),
        '来自所选标签页',
      );
      expect(
        formatDiscoveryMatchReason(const <String>[
          'Alpha',
        ], detailEnriched: true),
        '命中偏好标签：Alpha',
      );
    },
  );

  test(
    'enriched pick with only unrelated official tags gets empty matchedTags',
    () async {
      final now = DateTime.utc(2026, 12, 21);
      final profile = TagPreferenceProfile(
        tagAffinities: <String, TagAffinity>{
          defaultCanonicalizeTag('Alpha'): TagAffinity(
            canonicalTag: defaultCanonicalizeTag('Alpha'),
            displayTag: 'Alpha',
            score: 2.0,
            explicitContribution: 2.0,
            folderContribution: 0.0,
            importedContribution: 0.0,
            implicitContribution: 0.0,
          ),
        },
        orderedTags: <String>[defaultCanonicalizeTag('Alpha')],
        excludedTags: const <String>{},
        resolvedWorkSources: const <int, TagSignalSource>{},
        channelStats: const TagChannelStats(
          explicitWorkCount: 1,
          folderWorkCount: 0,
          implicitWorkCount: 0,
          importedTagCount: 0,
          ignoredUntaggedWorkCount: 0,
          ignoredInvalidWorkCount: 0,
          ignoredFutureEventCount: 0,
          supersededFolderWorkCount: 0,
          supersededImplicitWorkCount: 0,
          explicitReliability: 1.0,
          folderReliability: 0.0,
          implicitReliability: 0.0,
        ),
        referenceTime: now,
      );
      final result = await enrichAndRerankDiscoveryPicks(
        profile: profile,
        coarsePicks: <DiscoveryPick>[
          DiscoveryPick(
            comic: _comic(401, listedDate: now),
            matchedTags: const <String>['Alpha'],
            score: 1.0,
          ),
        ],
        siteOrigin: 'https://example.invalid',
        tagLoader: (_) async => const <String>['OfficialX', 'OfficialY'],
        cache: ComicTagCache(kv: _MemoryKv()),
        isCurrent: () => true,
        maxUncachedRequests: 5,
        maxBudget: 5,
        requestDelay: Duration.zero,
        allowShortDelayForTest: true,
        filterLowScore: false,
      );
      expect(result.picks, hasLength(1));
      expect(result.picks.first.matchedTags, isEmpty);
    },
  );

  testWidgets(
    'Deep Scan shares one 12-request tap budget across scan and auto-enrichment with a real governor',
    (WidgetTester tester) async {
      final controller = await _buildController(
        orderedTags: const <String>['Alpha', 'Beta', 'Gamma'],
      );
      var clock = DateTime.utc(2026, 12, 23, 12);
      final governor = RecommendRequestGovernor(
        minInterval: Duration.zero,
        now: () => clock,
        sleep: (d) async {
          clock = clock.add(d);
        },
      );
      var tagPageCalls = 0;
      var detailCalls = 0;
      var nextId = 1000;

      await tester.pumpWidget(
        MaterialApp(
          home: RecommendDiscoveryScreen(
            controller: controller,
            currentSiteOriginForTest: () => 'https://example.invalid',
            tagCacheForTest: ComicTagCache(kv: _MemoryKv()),
            stateStoreForTest: DiscoveryStateStore(kv: _MemoryKv()),
            modePreferenceStoreForTest: DiscoveryModePreferenceStore(
              kv: _MemoryKv(),
            ),
            autoFirstStageEnrichForTest: true,
            requestGovernorForTest: governor,
            tagPageLoaderForTest: (tag, page) async {
              tagPageCalls++;
              return FetchComicResult(
                comics: <ComicSimple>[
                  for (var i = 0; i < 6; i++)
                    _comic(nextId++, listedDate: clock),
                ],
                currentPage: page,
                maxPage: 3,
              );
            },
            comicTagLoaderForTest: (workId) async {
              detailCalls++;
              return const <String>['Alpha', 'Beta'];
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(wideDiscoveryQualityScanButtonKey));
      await tester.pumpAndSettle();

      expect(tagPageCalls, greaterThan(0));
      expect(
        tagPageCalls + detailCalls,
        lessThanOrEqualTo(defaultAutoWideTapRequestBudget),
      );
    },
  );

  testWidgets(
    '_isEnrichCircuitOpen recovers after governor cooldown expires and resumes auto-enrichment',
    (WidgetTester tester) async {
      final controller = await _buildController(
        orderedTags: const <String>['Alpha', 'Beta', 'Gamma'],
      );
      var clock = DateTime.utc(2026, 12, 23, 12);
      final governor = RecommendRequestGovernor(
        minInterval: Duration.zero,
        defaultCooldown: const Duration(seconds: 60),
        now: () => clock,
        sleep: (d) async {
          clock = clock.add(d);
        },
      );
      var failWith429 = true;
      var detailCalls = 0;
      var nextId = 2000;

      await tester.pumpWidget(
        MaterialApp(
          home: RecommendDiscoveryScreen(
            controller: controller,
            currentSiteOriginForTest: () => 'https://example.invalid',
            tagCacheForTest: ComicTagCache(kv: _MemoryKv()),
            stateStoreForTest: DiscoveryStateStore(kv: _MemoryKv()),
            modePreferenceStoreForTest: DiscoveryModePreferenceStore(
              kv: _MemoryKv(),
            ),
            autoFirstStageEnrichForTest: true,
            requestGovernorForTest: governor,
            tagPageLoaderForTest: (tag, page) async {
              return FetchComicResult(
                comics: <ComicSimple>[
                  for (var i = 0; i < 4; i++)
                    _comic(nextId++, listedDate: clock),
                ],
                currentPage: page,
                maxPage: 5,
              );
            },
            comicTagLoaderForTest: (workId) async {
              detailCalls++;
              if (failWith429) {
                throw const site.SiteHttpException(
                  'HTTP 429 Too Many Requests',
                  statusCode: 429,
                );
              }
              return const <String>['Alpha'];
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // First load triggers auto-enrichment which hits HTTP 429 and opens circuit.
      await tester.tap(find.byKey(wideDiscoverySearchButtonKey));
      await tester.pumpAndSettle();

      expect(detailCalls, 1);
      expect(governor.isCircuitOpen('https://example.invalid'), isTrue);

      // Advance governor clock past the 60s cooldown so the circuit closes.
      failWith429 = false;
      clock = clock.add(const Duration(seconds: 61));
      expect(governor.isCircuitOpen('https://example.invalid'), isFalse);

      // Next eligible load must resume auto-enrichment without a session reset.
      await tester.tap(find.byKey(wideDiscoveryNextButtonKey));
      await tester.pumpAndSettle();

      expect(detailCalls, greaterThan(1));
    },
  );
}
