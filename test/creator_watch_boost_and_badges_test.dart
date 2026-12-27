import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/convert.dart';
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
import 'package:wnacg/lab/recommend/comic_tag_cache.dart';
import 'package:wnacg/lab/recommend/discover_exclusion_bridge.dart';
import 'package:wnacg/lab/recommend/discovery_mixer.dart';
import 'package:wnacg/lab/recommend/discovery_screen.dart';
import 'package:wnacg/lab/recommend/discovery_session.dart';
import 'package:wnacg/lab/recommend/discovery_state_store.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_repository.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';
import 'package:wnacg/lab/recommend/wide_detail_enrichment.dart';
import 'package:wnacg/lab/recommend/wide_discovery_rank.dart';
import 'package:wnacg/lab/share/reading_list_store.dart';
import 'package:wnacg/lab/shelf/shelf_models.dart';

const String _origin = 'https://creator-watch.example.test';

class _CountingZhConverter implements ZhConverter {
  final ZhConverter _inner;
  final Map<String, int> callsByInput = <String, int>{};
  int totalCalls = 0;

  _CountingZhConverter(this._inner);

  @override
  int get cacheLimit => _inner.cacheLimit;

  @override
  int get cacheLength => _inner.cacheLength;

  @override
  void clearCache() => _inner.clearCache();

  @override
  String convert(String input) {
    totalCalls++;
    callsByInput.update(input, (count) => count + 1, ifAbsent: () => 1);
    return _inner.convert(input);
  }
}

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

class _StaticLocalDataSource implements RecommendLocalDataSource {
  final RecommendLocalDataset dataset;
  const _StaticLocalDataSource(this.dataset);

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

ComicSimple _comic(int id, String title) => ComicSimple(
  id: id,
  cover: '$_origin/cover/$id.jpg',
  title: title,
  favouriteId: 0,
);

DiscoverLoadedItem _item(int id, String title) => DiscoverLoadedItem(
  origin: _origin,
  source: DiscoverSource.updates,
  channelKey: 'all',
  channelLabel: '全部更新',
  page: 1,
  comic: _comic(id, title),
);

TagPreferenceProfile _simpleProfile(List<String> positiveTags) {
  final engine = TagRecommendationEngine();
  final feedback = <TagFeedbackRecord>[
    for (var i = 0; i < positiveTags.length; i++)
      TagFeedbackRecord(
        workId: 9000 + i,
        tags: <String>[positiveTags[i]],
        vote: TagFeedbackVote.like,
      ),
  ];
  return engine.buildProfile(feedback: feedback);
}

void main() {
  Directory? tempDir;
  HttpOverrides? originalOverrides;

  setUp(() {
    tempDir = null;
    originalOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectNetwork();
    host_config.host = _origin;
    discoverStore.clear();
    discoverFilterMetadata.clear();
    resetDiscoverAccessForTest();
    resetDiscoverFeedExclusionsForTest();
    resetDiscoverForTest();
    resetRecommendPreferenceBridgeForTest();
    resetDiscoveryModePreferenceForTest();
  });

  tearDown(() async {
    HttpOverrides.global = originalOverrides;
    discoverStore.clear();
    discoverFilterMetadata.clear();
    resetDiscoverAccessForTest();
    resetDiscoverFeedExclusionsForTest();
    resetDiscoverForTest();
    resetRecommendPreferenceBridgeForTest();
    resetDiscoveryModePreferenceForTest();
    await closeStorage();
    final dir = tempDir;
    if (dir != null && await dir.exists()) {
      await dir.delete(recursive: true);
    }
  });

  group('Structured bracket candidate parity in Discover and Wide Discovery', () {
    test(
      'bracketPrefix and parenAliasCandidate receive positive boosts and matchedCreators in DiscoverRecommendationMatcher',
      () {
        final watched = <WatchedArtist>[
          WatchedArtist(name: 'CircleAlpha'),
          WatchedArtist(name: 'AliasBeta'),
        ];
        final items = <DiscoverLoadedItem>[
          _item(1, '普通无匹配作品'),
          _item(2, '[CircleAlpha (OtherArtist)] 社团前缀命中作品'),
          _item(3, '[OtherCircle (AliasBeta)] 括号别名命中作品'),
        ];

        final recs =
            DiscoverRecommendationMatcher(
              textMatcher: const DiscoverTextMatcher(),
            ).recommend(
              items: items,
              rules: DiscoverRuleSet.empty,
              watchedArtists: watched,
            );

        final byId = <int, DiscoverRecommendation>{
          for (final r in recs) r.item.comic.id: r,
        };
        expect(byId[2]!.preferenceScore, greaterThan(0.0));
        expect(byId[2]!.matchedCreators, ['CircleAlpha']);
        expect(byId[3]!.preferenceScore, greaterThan(0.0));
        expect(byId[3]!.matchedCreators, ['AliasBeta']);
        expect(byId[1]!.preferenceScore, 0.0);
        expect(byId[1]!.matchedCreators, isEmpty);
        // Creator-boosted items rank ahead of neutral exploration item 1.
        expect(recs.first.item.comic.id, isIn(<int>[2, 3]));
        expect(recs.last.item.comic.id, 1);
      },
    );

    test(
      'bracketPrefix and parenAliasCandidate receive positive boosts and matchedCreators in rankWidePicks',
      () {
        final profile = _simpleProfile(const <String>['纯爱']);
        final watched = <WatchedArtist>[
          WatchedArtist(name: 'CircleAlpha'),
          WatchedArtist(name: 'AliasBeta'),
        ];
        final byTag = <String, List<ComicSimple>>{
          '纯爱': <ComicSimple>[
            _comic(10, '普通纯爱作品'),
            _comic(11, '[CircleAlpha (OtherArtist)] 社团前缀作品'),
            _comic(12, '[OtherCircle (AliasBeta)] 括号别名作品'),
          ],
        };

        final ranked = rankWidePicks(
          profile: profile,
          byTag: byTag,
          excludedIds: const <int>{},
          seenIds: const <int>{},
          deeperIds: const <int>{},
          watchedArtists: watched,
          limit: 10,
        );

        expect(ranked.length, 3);
        expect(ranked[0].comic.id, 12);
        expect(ranked[0].matchedCreators, ['AliasBeta']);
        expect(ranked[1].comic.id, 11);
        expect(ranked[1].matchedCreators, ['CircleAlpha']);
        expect(ranked[2].comic.id, 10);
        expect(ranked[2].matchedCreators, isEmpty);
      },
    );

    test(
      'bareBracket and cross-script Chinese artist names receive titleOnly/marker boosts in Discover, rankWidePicks, and scoreWatchedCreatorBoost',
      () {
        final zhConverter = ZhConverter.fromDictionaries(
          phrasesText: '畫師\t画师\n漢化組\t汉化组\n',
          charactersText: '畫\t画\n師\t师\n',
        );
        final watched = <WatchedArtist>[
          WatchedArtist(name: '山田'),
          WatchedArtist(name: '画师'),
        ];

        // DiscoverRecommendationMatcher uses textMatcher.t2sConverter.
        final discoverItems = <DiscoverLoadedItem>[
          _item(101, '普通作品'),
          _item(102, '[山田] 裸括号作品'),
          _item(103, '[畫師] 繁体裸括号作品'),
          _item(104, '[Circle (畫師)] 繁体标记作品'),
          _item(105, '[漢化組 (畫師)] 排除角色作品'),
        ];
        final recs =
            DiscoverRecommendationMatcher(
              textMatcher: DiscoverTextMatcher(t2sConverter: zhConverter),
            ).recommend(
              items: discoverItems,
              rules: DiscoverRuleSet.empty,
              watchedArtists: watched,
            );
        final byId = <int, DiscoverRecommendation>{
          for (final r in recs) r.item.comic.id: r,
        };
        expect(
          byId[102]!.preferenceScore,
          closeTo(creatorWatchTitleBoost, 1e-6),
        );
        expect(byId[102]!.matchedCreators, ['山田']);
        expect(
          byId[103]!.preferenceScore,
          closeTo(creatorWatchTitleBoost, 1e-6),
        );
        expect(byId[103]!.matchedCreators, ['画师']);
        expect(
          byId[104]!.preferenceScore,
          closeTo(creatorWatchMarkerBoost, 1e-6),
        );
        expect(byId[104]!.matchedCreators, ['画师']);
        expect(byId[105]!.preferenceScore, 0.0);
        expect(byId[105]!.matchedCreators, isEmpty);
        expect(recs.first.item.comic.id, 104);

        // scoreWatchedCreatorBoost and rankWidePicks with explicit zhConverter.
        expect(
          scoreWatchedCreatorBoost('[山田] 裸括号作品', watched).boost,
          closeTo(creatorWatchTitleBoost, 1e-6),
        );
        expect(
          scoreWatchedCreatorBoost(
            '[畫師] 繁体裸括号作品',
            watched,
            zhConverter: zhConverter,
          ).boost,
          closeTo(creatorWatchTitleBoost, 1e-6),
        );
        expect(
          scoreWatchedCreatorBoost(
            '[Circle (畫師)] 繁体标记作品',
            watched,
            zhConverter: zhConverter,
          ).boost,
          closeTo(creatorWatchMarkerBoost, 1e-6),
        );
        expect(
          scoreWatchedCreatorBoost(
            '[漢化組 (畫師)] 排除角色作品',
            watched,
            zhConverter: zhConverter,
          ).boost,
          0.0,
        );

        final profile = _simpleProfile(const <String>['纯爱']);
        final ranked = rankWidePicks(
          profile: profile,
          byTag: <String, List<ComicSimple>>{
            '纯爱': <ComicSimple>[
              _comic(201, '普通纯爱作品'),
              _comic(202, '[山田] 裸括号纯爱'),
              _comic(203, '[畫師] 繁体裸括号纯爱'),
              _comic(204, '[Circle (畫師)] 繁体标记纯爱'),
            ],
          },
          excludedIds: const <int>{},
          seenIds: const <int>{},
          deeperIds: const <int>{},
          watchedArtists: watched,
          zhConverter: zhConverter,
          limit: 10,
        );
        expect(ranked.map((p) => p.comic.id), [204, 202, 203, 201]);
        expect(ranked[0].matchedCreators, ['画师']);
        expect(ranked[1].matchedCreators, ['山田']);
        expect(ranked[2].matchedCreators, ['画师']);
        expect(ranked[3].matchedCreators, isEmpty);

        // Also verifies fallback to shared discoverMatcherProvider when zhConverter is omitted.
        discoverMatcherProvider.resetForTest(converter: zhConverter);
        addTearDown(() => discoverMatcherProvider.resetForTest());
        final rankedWithProviderFallback = rankWidePicks(
          profile: profile,
          byTag: <String, List<ComicSimple>>{
            '纯爱': <ComicSimple>[
              _comic(301, '普通纯爱作品'),
              _comic(302, '[畫師] 繁体裸括号作品'),
            ],
          },
          excludedIds: const <int>{},
          seenIds: const <int>{},
          deeperIds: const <int>{},
          watchedArtists: watched,
          limit: 10,
        );
        expect(rankedWithProviderFallback.map((p) => p.comic.id), [302, 301]);
        expect(rankedWithProviderFallback.first.matchedCreators, ['画师']);
      },
    );
  });

  group('DiscoveryPick equality and formatDiscoveryMatchReason', () {
    test('DiscoveryPick == and hashCode include matchedCreators', () {
      final comic = _comic(1, '[Circle (Artist)] Work');
      final a = DiscoveryPick(
        comic: comic,
        matchedTags: const <String>['纯爱'],
        matchedCreators: const <String>['Artist'],
        score: 1.5,
      );
      final b = DiscoveryPick(
        comic: comic,
        matchedTags: const <String>['纯爱'],
        matchedCreators: const <String>['Artist'],
        score: 1.5,
      );
      final c = DiscoveryPick(
        comic: comic,
        matchedTags: const <String>['纯爱'],
        matchedCreators: const <String>['Other'],
        score: 1.5,
      );

      expect(a, equals(b));
      expect(a.hashCode, equals(b.hashCode));
      expect(a, isNot(equals(c)));
    });

    test(
      'formatDiscoveryMatchReason renders matchedCreators alone and with tags',
      () {
        expect(
          formatDiscoveryMatchReason(
            const <String>[],
            matchedCreators: const <String>['ArtistA'],
          ),
          '关注画师：ArtistA',
        );
        expect(
          formatDiscoveryMatchReason(
            const <String>['纯爱'],
            matchedCreators: const <String>['ArtistA'],
          ),
          '关注画师：ArtistA · 来自标签：纯爱',
        );
        expect(
          formatDiscoveryMatchReason(
            const <String>['纯爱', '校园'],
            matchedCreators: const <String>['ArtistA', 'ArtistB', 'ArtistC'],
          ),
          '关注画师：ArtistA、ArtistB 等 · 同时命中 2 个标签：纯爱、校园',
        );
      },
    );
  });

  group('DiscoverScreen decoupled Creator Watch and explicit reason badge', () {
    testWidgets(
      'passes watchedArtists when Recommend is disabled and shows creator badge instead of generic label',
      (tester) async {
        await tester.runAsync(() async {
          tempDir = await Directory.systemTemp.createTemp('wnacg_cw_discover_');
          await initStorage(root: tempDir!.path);
          await creatorWatchController.load();
          for (final a in List<WatchedArtist>.of(
            creatorWatchController.state?.authors ?? const <WatchedArtist>[],
          )) {
            await creatorWatchController.deleteArtist(a.name);
          }
          await creatorWatchController.saveArtist(
            WatchedArtist(name: 'SoloCreator'),
          );
        });
        addTearDown(() async {
          for (final a in List<WatchedArtist>.of(
            creatorWatchController.state?.authors ?? const <WatchedArtist>[],
          )) {
            await creatorWatchController.deleteArtist(a.name);
          }
        });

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

        // Disabled Recommend -> _bridgedPreferences.active == false.
        final recKv = _MemoryRecommendKv();
        final recStore = RecommendStore(kv: recKv);
        await recStore.setEnabled(false);
        final recController = TagRecommendController(
          store: recStore,
          localDataSource: _StaticLocalDataSource(
            buildRecommendLocalDataset(const <ShelfItem>[]),
          ),
          folderSource: _DummyFolderSource(),
          engine: TagRecommendationEngine(),
        );
        final bridge = RecommendPreferenceBridge(
          controller: recController,
          discoveryStateStore: DiscoveryStateStore(kv: _MemoryRecommendKv()),
          sessionReader: () => const BridgeSessionSnapshot(
            origin: _origin,
            isLoggedIn: false,
            loginSessionVersion: 0,
          ),
          subscribeGlobalEvents: false,
        );
        configureRecommendPreferenceBridgeForTest(bridge);
        addTearDown(recController.dispose);

        discoverStore.recordLoadedPage(
          origin: _origin,
          source: DiscoverSource.updates,
          channelKey: 'all',
          channelLabel: '全部更新',
          page: 1,
          result: FetchComicResult(
            comics: <ComicSimple>[
              _comic(701, '普通作品'),
              _comic(702, '[SomeCircle (SoloCreator)] 关注画师新作'),
            ],
            currentPage: 1,
            maxPage: 1,
          ),
        );

        await tester.pumpWidget(const MaterialApp(home: DiscoverScreen()));
        await tester.pumpAndSettle();

        // Trigger Discover recommendations.
        await tester.tap(
          find.byKey(const Key('DISCOVER_RECOMMENDATIONS_TOGGLE')),
        );
        await tester.pumpAndSettle();

        expect(find.text('关注画师：SoloCreator'), findsOneWidget);
        expect(find.text('阅读偏好加权'), findsNothing);
      },
    );
  });

  group('RecommendDiscoveryScreen creator reason details & live watch updates', () {
    testWidgets(
      'displays matched creator in summary and reason details, and updates state on creatorWatchController edits without network calls or listener leaks',
      (tester) async {
        await tester.runAsync(() async {
          tempDir = await Directory.systemTemp.createTemp('wnacg_cw_wide_');
          await initStorage(root: tempDir!.path);
          await creatorWatchController.load();
          for (final a in List<WatchedArtist>.of(
            creatorWatchController.state?.authors ?? const <WatchedArtist>[],
          )) {
            await creatorWatchController.deleteArtist(a.name);
          }
          await creatorWatchController.saveArtist(
            WatchedArtist(name: 'WideArtist'),
          );
        });
        addTearDown(() async {
          for (final a in List<WatchedArtist>.of(
            creatorWatchController.state?.authors ?? const <WatchedArtist>[],
          )) {
            await creatorWatchController.deleteArtist(a.name);
          }
        });

        final recKv = _MemoryRecommendKv();
        final recStore = RecommendStore(kv: recKv);
        await recStore.setEnabled(true);
        await recStore.setFeedback(
          workId: 9001,
          vote: TagFeedbackVote.like,
          tags: const <String>['纯爱'],
        );
        final recController = TagRecommendController(
          store: recStore,
          localDataSource: _StaticLocalDataSource(
            buildRecommendLocalDataset(const <ShelfItem>[]),
          ),
          folderSource: _DummyFolderSource(),
          engine: TagRecommendationEngine(),
        );
        await recController.loadView();
        addTearDown(recController.dispose);

        var fetchCount = 0;
        final modeKv = _MemoryRecommendKv();
        final modeStore = DiscoveryModePreferenceStore(kv: modeKv);
        await modeStore.save(true);
        final stateStore = DiscoveryStateStore(kv: _MemoryRecommendKv());
        final listKv = <String, String>{};
        final listStore = ReadingListStore(
          read: (k) async => listKv[k],
          write: (k, v) async => listKv[k] = v,
        );

        await tester.pumpWidget(
          MaterialApp(
            home: RecommendDiscoveryScreen(
              controller: recController,
              tagPageLoaderForTest: (tag, page) async {
                fetchCount++;
                return FetchComicResult(
                  comics: <ComicSimple>[
                    _comic(801, '[Studio (WideArtist)] 宽发现命中作品'),
                    _comic(802, '宽发现普通作品'),
                  ],
                  currentPage: page,
                  maxPage: 1,
                );
              },
              stateStoreForTest: stateStore,
              modePreferenceStoreForTest: modeStore,
              tagCacheForTest: ComicTagCache(kv: _MemoryRecommendKv()),
              readingListStoreForTest: listStore,
              discoverExclusionBridgeForTest: DiscoverExclusionBridge(
                discoverEnabledReader: () => false,
                ensureDiscoverEnabledLoaded: () async {},
              ),
              autoFirstStageEnrichForTest: false,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Trigger explicit wide search.
        await tester.tap(find.byKey(wideDiscoverySearchButtonKey));
        await tester.pumpAndSettle();
        expect(fetchCount, greaterThan(0));
        final callsAfterSearch = fetchCount;

        // Summary reason line shows the watched creator.
        expect(find.textContaining('关注画师：WideArtist'), findsOneWidget);

        // Tap reason line to expand _DiscoveryPickCard._buildReasonDetails.
        await tester.tap(find.textContaining('关注画师：WideArtist'));
        await tester.pumpAndSettle();
        expect(find.byKey(discoveryReasonDetailKey(801)), findsOneWidget);
        expect(find.text('关注画师加权：WideArtist'), findsOneWidget);

        // Editing watched artists while mounted triggers stale rerank banner with zero network calls.
        await tester.runAsync(() async {
          await creatorWatchController.saveArtist(
            WatchedArtist(name: 'SecondArtist'),
          );
        });
        await tester.pumpAndSettle();
        expect(fetchCount, callsAfterSearch);
        expect(find.byKey(wideDiscoveryStaleBannerKey), findsOneWidget);
        expect(find.textContaining('关注画师已更新'), findsOneWidget);

        // Dispose screen and verify mutating creatorWatchController does not throw or leak.
        await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
        await tester.pumpAndSettle();
        await tester.runAsync(() async {
          await creatorWatchController.saveArtist(
            WatchedArtist(name: 'AfterDisposeArtist'),
          );
        });
        expect(fetchCount, callsAfterSearch);
      },
    );
  });

  group('PreparedCreatorWatchMatcher equivalence and batch folding', () {
    test(
      'matches expected outcomes across markers, unstructured text, brackets, mixed parens, aliases, script folding, and length limits',
      () {
        final zhConverter = ZhConverter.fromDictionaries(
          phrasesText: '畫師\t画师\n龍王\t龙王\n',
          charactersText: '畫\t画\n師\t师\n龍\t龙\n',
        );
        final artists = <WatchedArtist>[
          WatchedArtist(name: 'ArtistA', aliases: const <String>['畫師', '画师']),
          WatchedArtist(name: 'CircleB', aliases: const <String>['龍王']),
          WatchedArtist(name: 'BareC'),
          WatchedArtist(name: 'MixedParen'),
          WatchedArtist(name: 'artistA'), // duplicate case-insensitive name
        ];
        final overLimitTitle = '[Circle (ArtistA)] ${'a' * 1005}';
        final commonCases =
            <
              ({
                String title,
                String? artistName,
                String? alias,
                CreatorTitleEvidence? evidence,
                double boost,
                List<String> matchedCreators,
              })
            >[
              (
                title: '',
                artistName: null,
                alias: null,
                evidence: null,
                boost: 0.0,
                matchedCreators: const <String>[],
              ),
              (
                title: overLimitTitle,
                artistName: null,
                alias: null,
                evidence: null,
                boost: 0.0,
                matchedCreators: const <String>[],
              ),
              (
                title: '[SomeCircle (ArtistA)] Marker beats title',
                artistName: 'ArtistA',
                alias: 'ArtistA',
                evidence: CreatorTitleEvidence.artistMarker,
                boost: creatorWatchMarkerBoost,
                matchedCreators: const <String>['ArtistA'],
              ),
              (
                title:
                    '[SomeCircle (畫師)] Traditional alias keeps earliest term',
                artistName: 'ArtistA',
                alias: '畫師',
                evidence: CreatorTitleEvidence.artistMarker,
                boost: creatorWatchMarkerBoost,
                matchedCreators: const <String>['ArtistA'],
              ),
              (
                title: 'Story by 龍王 vol 2',
                artistName: 'CircleB',
                alias: '龍王',
                evidence: CreatorTitleEvidence.titleOnly,
                boost: creatorWatchTitleBoost,
                matchedCreators: const <String>['CircleB'],
              ),
              (
                title: '[CircleB (Other)] Structured bracket prefix fallback',
                artistName: 'CircleB',
                alias: 'CircleB',
                evidence: CreatorTitleEvidence.titleOnly,
                boost: creatorWatchTitleBoost,
                matchedCreators: const <String>['CircleB'],
              ),
              (
                title: '[Other (CircleB)] Structured paren fallback',
                artistName: 'CircleB',
                alias: 'CircleB',
                evidence: CreatorTitleEvidence.artistMarker,
                boost: creatorWatchMarkerBoost,
                matchedCreators: const <String>['CircleB'],
              ),
              (
                title: '[BareC] Bare bracket fallback',
                artistName: 'BareC',
                alias: 'BareC',
                evidence: CreatorTitleEvidence.titleOnly,
                boost: creatorWatchTitleBoost,
                matchedCreators: const <String>['BareC'],
              ),
              (
                title:
                    '[Circle (MixedParen）] Mixed fullwidth/halfwidth paren marker',
                artistName: 'MixedParen',
                alias: 'MixedParen',
                evidence: CreatorTitleEvidence.artistMarker,
                boost: creatorWatchMarkerBoost,
                matchedCreators: const <String>['MixedParen'],
              ),
              (
                title: '[Circle (MixedParen）] Circle fallback check',
                artistName: 'MixedParen',
                alias: 'MixedParen',
                evidence: CreatorTitleEvidence.artistMarker,
                boost: creatorWatchMarkerBoost,
                matchedCreators: const <String>['MixedParen'],
              ),
              (
                title: '[SomeCircle (ArtistA)] with BareC and 龍王 in title',
                artistName: 'ArtistA',
                alias: 'ArtistA',
                evidence: CreatorTitleEvidence.artistMarker,
                boost: creatorWatchMarkerBoost,
                matchedCreators: const <String>['ArtistA', 'CircleB', 'BareC'],
              ),
              (
                title: '[漢化組 (ArtistA)] Excluded role marker',
                artistName: null,
                alias: null,
                evidence: null,
                boost: 0.0,
                matchedCreators: const <String>[],
              ),
              (
                title: '[author: 畫師] Explicit author marker',
                artistName: 'ArtistA',
                alias: '畫師',
                evidence: CreatorTitleEvidence.artistMarker,
                boost: creatorWatchMarkerBoost,
                matchedCreators: const <String>['ArtistA'],
              ),
              (
                title: 'Unmatched ordinary title',
                artistName: null,
                alias: null,
                evidence: null,
                boost: 0.0,
                matchedCreators: const <String>[],
              ),
            ];

        for (final converter in <ZhConverter?>[null, zhConverter]) {
          final prepared = PreparedCreatorWatchMatcher(
            artists,
            zhConverter: converter,
          );
          for (final testCase in commonCases) {
            final actualFirst = prepared.matchFirst(testCase.title);
            expect(
              actualFirst?.artist.name,
              testCase.artistName,
              reason: testCase.title,
            );
            expect(
              actualFirst?.match.alias,
              testCase.alias,
              reason: testCase.title,
            );
            expect(
              actualFirst?.match.evidence,
              testCase.evidence,
              reason: testCase.title,
            );

            final actualBoost = prepared.scoreBoost(testCase.title);
            expect(
              actualBoost.boost,
              closeTo(testCase.boost, 1e-9),
              reason: testCase.title,
            );
            expect(
              actualBoost.matchedCreators,
              testCase.matchedCreators,
              reason: testCase.title,
            );
          }
        }

        // Cross-script folding only matches when zhConverter is supplied.
        final plain = PreparedCreatorWatchMatcher(artists);
        final folded = PreparedCreatorWatchMatcher(
          artists,
          zhConverter: zhConverter,
        );
        expect(plain.matchFirst('Story by 龙王 vol 2'), isNull);
        expect(plain.scoreBoost('Story by 龙王 vol 2').boost, 0.0);

        final foldedFirst = folded.matchFirst('Story by 龙王 vol 2');
        expect(foldedFirst?.artist.name, 'CircleB');
        expect(foldedFirst?.match.alias, '龍王');
        expect(foldedFirst?.match.evidence, CreatorTitleEvidence.titleOnly);
        final foldedBoost = folded.scoreBoost('Story by 龙王 vol 2');
        expect(foldedBoost.boost, closeTo(creatorWatchTitleBoost, 1e-9));
        expect(foldedBoost.matchedCreators, const <String>['CircleB']);
      },
    );

    test(
      'converts each watched artist term at most once per batch and parses each title once',
      () {
        final counting = _CountingZhConverter(
          ZhConverter.fromDictionaries(
            phrasesText: '畫師\t画师\n',
            charactersText: '畫\t画\n師\t师\n',
          ),
        );
        final artists = <WatchedArtist>[
          for (var i = 0; i < 15; i++)
            WatchedArtist(name: '畫師$i', aliases: <String>['別名$i']),
        ];
        final titles = <String>[
          for (var i = 0; i < 20; i++) '[社團$i (未知作者$i)] 作品標題$i',
        ];

        final matcher = PreparedCreatorWatchMatcher(
          artists,
          zhConverter: counting,
        );
        // 15 artists * 2 terms = 30 artist term conversions at prepare time.
        expect(counting.totalCalls, 30);
        for (var i = 0; i < 15; i++) {
          expect(counting.callsByInput['畫師$i'], 1);
          expect(counting.callsByInput['別名$i'], 1);
        }

        final callsAfterPrepare = counting.totalCalls;
        for (final title in titles) {
          final result = matcher.scoreBoost(title);
          expect(result.boost, 0.0);
        }
        // Artist terms were never re-converted during title scoring.
        for (var i = 0; i < 15; i++) {
          expect(counting.callsByInput['畫師$i'], 1);
          expect(counting.callsByInput['別名$i'], 1);
        }
        // Each title's parts are normalized once per title, not 15x per artist.
        final perTitleConversions = counting.totalCalls - callsAfterPrepare;
        expect(perTitleConversions, lessThanOrEqualTo(titles.length * 4));

        // Verify CreatorWatchState.observe also folds artist terms once per batch.
        final observeCounting = _CountingZhConverter(
          ZhConverter.fromDictionaries(
            phrasesText: '畫師\t画师\n',
            charactersText: '畫\t画\n師\t师\n',
          ),
        );
        final state = CreatorWatchState(authors: artists);
        final observed = state.observe(<ComicSimple>[
          for (var i = 0; i < 10; i++) _comic(500 + i, '[社團$i (畫師$i)] 命中作品$i'),
        ], zhConverter: observeCounting);
        expect(observed.hits.length, 10);
        for (var i = 0; i < 15; i++) {
          // Each artist term converts once during prepare; matched titles (i < 10)
          // also normalize the title marker once when scanning that comic.
          expect(observeCounting.callsByInput['畫師$i'], i < 10 ? 2 : 1);
          expect(observeCounting.callsByInput['別名$i'], 1);
        }
      },
    );
  });

  group('Stage-2 separated creator boost and matchedCreators refresh', () {
    test(
      'keeps DiscoveryPick.score unboosted, preserves filterLowWeightDiscoveryPicks cutoff, outranks tied non-creator works, and refreshes matchedCreators on watch-list edits',
      () async {
        final affinities = <String, TagAffinity>{
          for (final entry in const <String, double>{
            'core_a': 0.40,
            'core_b': 0.36,
            'core_c': 0.32,
            'mid_d': 0.14,
          }.entries)
            entry.key: TagAffinity(
              canonicalTag: entry.key,
              displayTag: entry.key,
              score: entry.value,
              explicitContribution: entry.value,
              folderContribution: 0.0,
              importedContribution: 0.0,
              implicitContribution: 0.0,
            ),
        };
        final profile = TagPreferenceProfile(
          tagAffinities: affinities,
          orderedTags: affinities.keys.toList(),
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
          referenceTime: DateTime.utc(2026, 12, 25),
        );

        final coarsePicks = <DiscoveryPick>[
          DiscoveryPick(
            comic: _comic(1, 'Unrelated Core A'),
            matchedTags: const <String>['core_a'],
            score: 0.40,
          ),
          DiscoveryPick(
            comic: _comic(2, '[Circle (WatchedCreator)] Watched Core A'),
            matchedTags: const <String>['core_a'],
            score: 0.40,
          ),
          DiscoveryPick(
            comic: _comic(3, 'Unrelated Core B'),
            matchedTags: const <String>['core_b'],
            score: 0.36,
          ),
          DiscoveryPick(
            comic: _comic(4, 'Unrelated Core C'),
            matchedTags: const <String>['core_c'],
            score: 0.32,
          ),
          // 0.14 >= 0.40 * 0.25 (0.10), whereas if +0.35 creator boost were
          // folded into score, maxScore would be 0.75 -> ratioFloor 0.1875
          // which would wrongly evict work 5!
          DiscoveryPick(
            comic: _comic(5, 'Unrelated Mid D'),
            matchedTags: const <String>['mid_d'],
            score: 0.14,
          ),
        ];

        final tagsById = const <int, List<String>>{
          1: <String>['core_a'],
          2: <String>['core_a'],
          3: <String>['core_b'],
          4: <String>['core_c'],
          5: <String>['mid_d'],
        };

        final withoutWatched = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: coarsePicks,
          siteOrigin: _origin,
          tagLoader: (id) async => tagsById[id] ?? const <String>[],
          isCurrent: () => true,
          maxUncachedRequests: 10,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          applyFavoriteQuality: false,
          applyTagRarity: false,
          filterLowScore: true,
          watchedArtists: const <WatchedArtist>[],
        );

        final withWatched = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: coarsePicks,
          siteOrigin: _origin,
          tagLoader: (id) async => tagsById[id] ?? const <String>[],
          isCurrent: () => true,
          maxUncachedRequests: 10,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          applyFavoriteQuality: false,
          applyTagRarity: false,
          filterLowScore: true,
          watchedArtists: <WatchedArtist>[
            WatchedArtist(name: 'WatchedCreator'),
          ],
        );

        // 1. Cutoff stability: work 5 is kept in both batches.
        expect(withoutWatched.picks.map((p) => p.comic.id), contains(5));
        expect(withWatched.picks.map((p) => p.comic.id), contains(5));
        expect(
          withWatched.filteredLowScoreCount,
          withoutWatched.filteredLowScoreCount,
        );

        // 2. Watched work 2 outranks tied non-creator work 1, while keeping its
        //    DiscoveryPick.score equal to the unboosted base score (0.40).
        expect(withWatched.picks.first.comic.id, 2);
        expect(withWatched.picks.first.score, closeTo(0.40, 1e-9));
        expect(withWatched.picks.first.matchedCreators, ['WatchedCreator']);

        // 3. Removing the artist and reranking clears matchedCreators.
        final afterRemoval = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: withWatched.picks,
          siteOrigin: _origin,
          tagLoader: (id) async => tagsById[id] ?? const <String>[],
          isCurrent: () => true,
          maxUncachedRequests: 10,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          applyFavoriteQuality: false,
          applyTagRarity: false,
          filterLowScore: true,
          watchedArtists: const <WatchedArtist>[],
        );
        final work2AfterRemoval = afterRemoval.picks.firstWhere(
          (p) => p.comic.id == 2,
        );
        expect(work2AfterRemoval.matchedCreators, isEmpty);
        expect(work2AfterRemoval.score, closeTo(0.40, 1e-9));
      },
    );
  });
}
