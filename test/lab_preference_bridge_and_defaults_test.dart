import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/convert.dart';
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
import 'package:wnacg/lab/lab_screen.dart';
import 'package:wnacg/lab/recommend/discovery_screen.dart';
import 'package:wnacg/lab/recommend/discovery_state_store.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_repository.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';
import 'package:wnacg/lab/share/reading_list_store.dart';

const String _origin = 'https://bridge.example.test';

class _RejectHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Direct network calls disabled in test');
  }
}

class _MemoryRecommendKv implements RecommendKvStore {
  final Map<String, String> values = <String, String>{};
  int writeCount = 0;

  @override
  Future<String> read(String key) async => values[key] ?? '';

  @override
  Future<void> write(String key, String value) async {
    writeCount++;
    values[key] = value;
  }
}

class _StaticLocalDataSource implements RecommendLocalDataSource {
  final RecommendLocalDataset dataset;

  _StaticLocalDataSource(this.dataset);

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

DiscoverLoadedItem _loadedItem(
  int id,
  String title, {
  DiscoverSource source = DiscoverSource.updates,
}) => DiscoverLoadedItem(
  origin: _origin,
  source: source,
  channelKey: 'all',
  channelLabel: '全部更新',
  page: 1,
  comic: _comic(id, title),
);

ReadingListStore _emptyReadingListStore() {
  final kv = <String, String>{};
  return ReadingListStore(
    read: (key) async => kv[key],
    write: (key, value) async {
      kv[key] = value;
    },
  );
}

Future<TagRecommendController> _buildRecommendController({
  required _MemoryRecommendKv kv,
  List<String> orderedTags = const <String>[],
  List<String> excludedTags = const <String>[],
  Map<int, ({TagFeedbackVote vote, List<String> tags})> feedback =
      const <int, ({TagFeedbackVote vote, List<String> tags})>{},
  bool enabled = true,
}) async {
  final fixedTime = DateTime(2026, 12, 23, 12);
  final store = RecommendStore(
    kv: kv,
    nowMs: () => fixedTime.millisecondsSinceEpoch,
  );
  final controller = TagRecommendController(
    store: store,
    localDataSource: _StaticLocalDataSource(RecommendLocalDataset.empty),
    folderSource: _DummyFolderSource(),
    now: () => fixedTime,
  );
  if (enabled) {
    await controller.setEnabled(true);
    if (orderedTags.isNotEmpty || excludedTags.isNotEmpty) {
      await controller.applyImportedTags(
        orderedTags: orderedTags,
        excludedTags: excludedTags,
      );
    }
    for (final entry in feedback.entries) {
      await controller.setFeedback(
        workId: entry.key,
        vote: entry.value.vote,
        tags: entry.value.tags,
      );
    }
  }
  return controller;
}

void main() {
  HttpOverrides? previousOverrides;

  setUpAll(() {
    previousOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectHttpOverrides();
  });

  tearDownAll(() {
    HttpOverrides.global = previousOverrides;
  });

  setUp(() {
    host_config.host = _origin;
    resetDiscoverAccessForTest();
    resetDiscoverFeedExclusionsForTest();
    resetDiscoverForTest();
    discoverFilterMetadata.clear();
    resetRecommendPreferenceBridgeForTest();
    resetDiscoveryModePreferenceForTest();
  });

  tearDown(() {
    resetDiscoverAccessForTest();
    resetDiscoverFeedExclusionsForTest();
    resetDiscoverForTest();
    discoverFilterMetadata.clear();
    resetRecommendPreferenceBridgeForTest();
    resetDiscoveryModePreferenceForTest();
  });

  group('RecommendDiscoveryScreen Wide mode default & persistence', () {
    testWidgets(
      'defaults to Wide mode with active profile without auto-fetching and persists Manual/Wide switches across restarts',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 1920);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final recKv = _MemoryRecommendKv();
        final modeKv = _MemoryRecommendKv();
        final stateKv = _MemoryRecommendKv();
        final controller = await _buildRecommendController(
          kv: recKv,
          orderedTags: const <String>['Fantasy', 'SciFi', 'Action', 'Comedy'],
        );
        var networkCalls = 0;

        Widget buildScreen(DiscoveryModePreferenceStore modeStore) {
          return MaterialApp(
            home: RecommendDiscoveryScreen(
              controller: controller,
              stateStoreForTest: DiscoveryStateStore(kv: stateKv),
              modePreferenceStoreForTest: modeStore,
              readingListStoreForTest: _emptyReadingListStore(),
              currentSiteOriginForTest: () => _origin,
              tagPageLoaderForTest: (tag, page) async {
                networkCalls++;
                return FetchComicResult(
                  comics: <ComicSimple>[_comic(1, 'Result $tag')],
                  currentPage: page,
                  maxPage: 1,
                );
              },
            ),
          );
        }

        // 1. First visit with unset preference defaults to Wide mode, zero network calls.
        final firstStore = DiscoveryModePreferenceStore(kv: modeKv);
        await tester.pumpWidget(buildScreen(firstStore));
        await tester.pumpAndSettle();

        expect(networkCalls, 0);
        expect(find.byKey(wideDiscoveryControlCardKey), findsOneWidget);
        expect(find.byKey(discoveryScreenControlCardKey), findsNothing);
        expect(
          tester.widget<ChoiceChip>(find.byKey(discoveryModeWideChipKey)).selected,
          isTrue,
        );
        expect(
          tester.widget<ChoiceChip>(find.byKey(discoveryModeManualChipKey)).selected,
          isFalse,
        );

        // 2. User switches to Manual mode -> persists 'manual' without network calls.
        await tester.tap(find.byKey(discoveryModeManualChipKey));
        await tester.pumpAndSettle();
        expect(networkCalls, 0);
        expect(find.byKey(discoveryScreenControlCardKey), findsOneWidget);
        expect(modeKv.values[labDiscoveryWideModePropertyKey], 'manual');

        // 3. Simulate closing screen & app restart (fresh store instance, same KV).
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();

        final restartedManualStore = DiscoveryModePreferenceStore(kv: modeKv);
        await tester.pumpWidget(buildScreen(restartedManualStore));
        await tester.pumpAndSettle();

        expect(networkCalls, 0);
        expect(find.byKey(discoveryScreenControlCardKey), findsOneWidget);
        expect(find.byKey(wideDiscoveryControlCardKey), findsNothing);
        expect(
          tester.widget<ChoiceChip>(find.byKey(discoveryModeManualChipKey)).selected,
          isTrue,
        );

        // 4. Switch back to Wide mode -> persists 'wide' across restart.
        await tester.tap(find.byKey(discoveryModeWideChipKey));
        await tester.pumpAndSettle();
        expect(modeKv.values[labDiscoveryWideModePropertyKey], 'wide');
        expect(networkCalls, 0);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();

        final restartedWideStore = DiscoveryModePreferenceStore(kv: modeKv);
        await tester.pumpWidget(buildScreen(restartedWideStore));
        await tester.pumpAndSettle();

        expect(networkCalls, 0);
        expect(find.byKey(wideDiscoveryControlCardKey), findsOneWidget);
        expect(
          tester.widget<ChoiceChip>(find.byKey(discoveryModeWideChipKey)).selected,
          isTrue,
        );
      },
    );
  });

  group('Persisted discoverFeedExclusionsEnabled & discoverEnabled coupling', () {
    test('defaults off, persists across restarts, and deactivates when discoverEnabled turns off without deleting rules', () async {
      final kv = <String, String>{};
      final store = DiscoverFeedStore();
      final ruleRepo = DiscoverRuleRepository(
        readProperty: (key) async => kv[key] ?? '',
        writeProperty: (key, value) async {
          kv[key] = value;
        },
      );

      void simulateRestart() {
        configureDiscoverAccessForTest(
          readProperty: (key) async => kv[key] ?? '',
          writeProperty: (key, value) async {
            kv[key] = value;
          },
          store: store,
        );
        configureDiscoverFeedExclusionsForTest(
          readProperty: (key) async => kv[key] ?? '',
          writeProperty: (key, value) async {
            kv[key] = value;
          },
        );
      }

      simulateRestart();
      expect(discoverEnabled.value, isFalse);
      expect(discoverFeedExclusionsOptIn.value, isFalse);
      expect(discoverFeedExclusionsEnabled, isFalse);

      // Save Discover rules and enable both Discover and feed exclusions.
      final savedRules = DiscoverRuleSet(const <DiscoverRule>[
        DiscoverRule(
          id: 'ex-1',
          kind: DiscoverRuleKind.exclude,
          keyword: '生肉',
        ),
      ]);
      await ruleRepo.save(DiscoverSource.updates, savedRules);
      expect(await setDiscoverEnabled(true), isTrue);
      expect(await setDiscoverFeedExclusionsEnabled(true), isTrue);
      expect(discoverFeedExclusionsEnabled, isTrue);
      expect(kv[discoverFeedExclusionsEnabledPropertyKey], 'true');

      // Cold restart restores both Discover enabled and feed exclusions enabled.
      simulateRestart();
      expect(discoverFeedExclusionsEnabled, isFalse);
      await loadDiscoverEnabled();
      await loadDiscoverFeedExclusionsEnabled();
      expect(discoverEnabled.value, isTrue);
      expect(discoverFeedExclusionsOptIn.value, isTrue);
      expect(discoverFeedExclusionsEnabled, isTrue);

      // Turning off discoverEnabled immediately deactivates feed exclusion
      // filtering while preserving saved Discover rules.
      expect(await setDiscoverEnabled(false), isTrue);
      expect(discoverEnabled.value, isFalse);
      expect(discoverFeedExclusionsEnabled, isFalse);
      expect(await ruleRepo.load(DiscoverSource.updates), savedRules);
    });

    testWidgets('turning off discoverEnabled in LabScreen deactivates feed exclusions immediately', (tester) async {
      final kv = <String, String>{
        discoverEnabledPropertyKey: 'true',
        discoverFeedExclusionsEnabledPropertyKey: 'true',
      };
      configureDiscoverAccessForTest(
        readProperty: (key) async => kv[key] ?? '',
        writeProperty: (key, value) async {
          kv[key] = value;
        },
        store: DiscoverFeedStore(),
      );
      configureDiscoverFeedExclusionsForTest(
        readProperty: (key) async => kv[key] ?? '',
        writeProperty: (key, value) async {
          kv[key] = value;
        },
      );
      await loadDiscoverEnabled();
      await loadDiscoverFeedExclusionsEnabled();
      expect(discoverFeedExclusionsEnabled, isTrue);

      await tester.pumpWidget(const MaterialApp(home: LabScreen()));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(labDiscoverSwitchKey));
      await tester.pumpAndSettle();

      expect(discoverEnabled.value, isFalse);
      expect(discoverFeedExclusionsEnabled, isFalse);
    });
  });

  group('RecommendPreferenceBridge read-only & privacy boundaries', () {
    test('exposes excluded tags, active style tag weights, and dismissed IDs without mutating storage', () async {
      final recKv = _MemoryRecommendKv();
      final stateKv = _MemoryRecommendKv();
      final controller = await _buildRecommendController(
        kv: recKv,
        orderedTags: const <String>['FullColor', 'Fantasy'],
        excludedTags: const <String>['Gore', 'NTR'],
        feedback: <int, ({TagFeedbackVote vote, List<String> tags})>{
          10: (vote: TagFeedbackVote.like, tags: const <String>['FullColor']),
          11: (vote: TagFeedbackVote.dislike, tags: const <String>['Horror']),
        },
      );
      final discoveryState = DiscoveryStateStore(kv: stateKv);
      await discoveryState.dismiss(const <int>[501, 502]);

      final recWritesBefore = recKv.writeCount;
      final stateWritesBefore = stateKv.writeCount;

      final bridge = RecommendPreferenceBridge(
        controller: controller,
        discoveryStateStore: discoveryState,
        sessionReader: () => const BridgeSessionSnapshot(
          origin: _origin,
          isLoggedIn: true,
          loginSessionVersion: 1,
        ),
        subscribeGlobalEvents: false,
      );
      addTearDown(bridge.dispose);

      final rankingBridge = await bridge.loadForRanking();
      expect(rankingBridge.active, isTrue);
      expect(rankingBridge.excludedTags, containsAll(<String>['Gore', 'NTR']));
      expect(rankingBridge.dismissedWorkIds, equals(<int>{501, 502}));
      expect(rankingBridge.tagWeights['FullColor'], greaterThan(0.0));
      expect(rankingBridge.tagWeights['Horror'], lessThan(0.0));
      // Excluded tags must not leak into positive weights.
      expect(rankingBridge.tagWeights.containsKey('Gore'), isFalse);

      // Strictly read-only: zero writes occurred.
      expect(recKv.writeCount, recWritesBefore);
      expect(stateKv.writeCount, stateWritesBefore);
    });

    test('disables bridged signals when Recommend is turned off, reset, or switched across account sessions', () async {
      final recKv = _MemoryRecommendKv();
      final stateKv = _MemoryRecommendKv();
      final controller = await _buildRecommendController(
        kv: recKv,
        orderedTags: const <String>['Fantasy'],
        excludedTags: const <String>['Gore'],
      );
      final discoveryState = DiscoveryStateStore(kv: stateKv);
      await discoveryState.dismiss(const <int>[888]);

      var session = const BridgeSessionSnapshot(
        origin: _origin,
        isLoggedIn: false,
        loginSessionVersion: 0,
      );
      final bridge = RecommendPreferenceBridge(
        controller: controller,
        discoveryStateStore: discoveryState,
        sessionReader: () => session,
        subscribeGlobalEvents: false,
      );
      addTearDown(bridge.dispose);

      // Active initially while logged out.
      expect((await bridge.loadForRanking()).active, isTrue);

      // Cold-start login hydration (noLogin -> success on same origin) stays active.
      session = const BridgeSessionSnapshot(
        origin: _origin,
        isLoggedIn: true,
        loginSessionVersion: 1,
      );
      expect((await bridge.loadForRanking()).active, isTrue);

      // Account switch (loginSessionVersion 1 -> 2) immediately disables bridge.
      session = const BridgeSessionSnapshot(
        origin: _origin,
        isLoggedIn: true,
        loginSessionVersion: 2,
      );
      final afterSwitch = await bridge.loadForRanking();
      expect(afterSwitch.active, isFalse);
      expect(afterSwitch.excludedTags, isEmpty);
      expect(afterSwitch.tagWeights, isEmpty);
      expect(afterSwitch.dismissedWorkIds, isEmpty);

      // Turning Recommend off disables bridge cleanly.
      final bridge2 = RecommendPreferenceBridge(
        controller: controller,
        discoveryStateStore: discoveryState,
        sessionReader: () => session,
        subscribeGlobalEvents: false,
      );
      addTearDown(bridge2.dispose);
      expect((await bridge2.loadForFiltering()).active, isTrue);

      await controller.setEnabled(false);
      final afterDisable = await bridge2.loadForRanking();
      expect(afterDisable.active, isFalse);

      // Re-enable then reset (clearAndDisable) disables bridge cleanly.
      await controller.setEnabled(true);
      await controller.applyImportedTags(
        orderedTags: const <String>['Fantasy'],
        excludedTags: const <String>['Gore'],
      );
      expect((await bridge2.loadForFiltering()).active, isTrue);

      await controller.clearAndDisable();
      final afterReset = await bridge2.loadForRanking();
      expect(afterReset.active, isFalse);
    });

    test('disables bridged signals on logout and site origin switch', () async {
      final recKv = _MemoryRecommendKv();
      final stateKv = _MemoryRecommendKv();
      final controller = await _buildRecommendController(
        kv: recKv,
        orderedTags: const <String>['Fantasy'],
        excludedTags: const <String>['Gore'],
      );
      final discoveryState = DiscoveryStateStore(kv: stateKv);

      // Logout test
      var logoutSession = const BridgeSessionSnapshot(
        origin: _origin,
        isLoggedIn: true,
        loginSessionVersion: 3,
      );
      final logoutBridge = RecommendPreferenceBridge(
        controller: controller,
        discoveryStateStore: discoveryState,
        sessionReader: () => logoutSession,
        subscribeGlobalEvents: false,
      );
      addTearDown(logoutBridge.dispose);

      expect((await logoutBridge.loadForFiltering()).active, isTrue);
      logoutSession = const BridgeSessionSnapshot(
        origin: _origin,
        isLoggedIn: false,
        loginSessionVersion: 4,
      );
      expect((await logoutBridge.loadForFiltering()).active, isFalse);

      // Origin switch test
      var originSession = const BridgeSessionSnapshot(
        origin: 'https://mirror-a.example.test',
        isLoggedIn: false,
        loginSessionVersion: 0,
      );
      final originBridge = RecommendPreferenceBridge(
        controller: controller,
        discoveryStateStore: discoveryState,
        sessionReader: () => originSession,
        subscribeGlobalEvents: false,
      );
      addTearDown(originBridge.dispose);

      expect((await originBridge.loadForFiltering()).active, isTrue);
      originSession = const BridgeSessionSnapshot(
        origin: 'https://mirror-b.example.test',
        isLoggedIn: false,
        loginSessionVersion: 0,
      );
      expect((await originBridge.loadForFiltering()).active, isFalse);
    });
  });

  group('Bridged exclusions in Updates & Rank feed filtering', () {
    test('filters bridged excluded tags and dismissed IDs while honoring keep-exceptions and keeping unknown metadata', () async {
      final metadataIndex = DiscoverFilterMetadataIndex();
      metadataIndex.setBridgedNeedsMetadata(true);
      metadataIndex.recordFetchedDetail(
        enabled: true,
        origin: _origin,
        comicId: 1,
        metadata: const DiscoverDetailMetadata(tags: <String>['剧透', '校园']),
      );
      metadataIndex.recordFetchedDetail(
        enabled: true,
        origin: _origin,
        comicId: 2,
        metadata: const DiscoverDetailMetadata(tags: <String>['剧透', '精选']),
      );
      // Comic 3 has NO local metadata (unknown) -> must be kept!
      // Comic 4 is dismissed in Recommend -> must be hidden!
      // Comic 5 is dismissed in Recommend, but matches Discover keep-exception -> must be kept!

      final bridged = BridgedRecommendPreferences(
        excludedTags: const <String>['劇透'], // Traditional Chinese
        dismissedWorkIds: const <int>[4, 5],
      );
      final converter = ZhConverter.fromDictionaries(
        phrasesText: '劇透\t剧透\n',
        charactersText: '劇\t剧\n透\t透\n',
      );
      final matcher = DiscoverTextMatcher(t2sConverter: converter);

      final rules = DiscoverRuleSet(const <DiscoverRule>[
        DiscoverRule(
          id: 'keep-special',
          kind: DiscoverRuleKind.keepException,
          keyword: '精选',
        ),
      ]);

      final feed = <ComicSimple>[
        _comic(1, '普通作品一'),
        _comic(2, '精选作品二'),
        _comic(3, '未知标签作品三'),
        _comic(4, '已被忽略作品四'),
        _comic(5, '精选但曾忽略作品五'),
      ];

      for (final source in DiscoverSource.values) {
        final visible = await filterLoadedFeed(
          enabled: true,
          origin: _origin,
          source: source,
          comics: feed,
          rules: rules,
          matcher: matcher,
          bridgedPreferences: bridged,
          metadataIndex: metadataIndex,
        );
        expect(
          visible.map((c) => c.id),
          <int>[2, 3, 5],
          reason: 'Failed for source ${source.id}',
        );
      }
    });
  });

  group('DiscoverRecommendationMatcher with bridged Recommend tag weights', () {
    test('ranks loaded items using active Recommend tag weights over local metadata and folded titles without altering default order', () {
      final converter = ZhConverter.fromDictionaries(
        phrasesText: '全彩\t全彩\n奇幻\t奇幻\n長篇\t长篇\n',
        charactersText: '長\t长\n篇\t篇\n',
      );
      final textMatcher = DiscoverTextMatcher(t2sConverter: converter);
      final recMatcher = DiscoverRecommendationMatcher(textMatcher: textMatcher);

      final items = <DiscoverLoadedItem>[
        _loadedItem(1, '普通路人作品'),
        _loadedItem(2, '長篇冒险故事'), // matches title folded '长篇' (+0.6 * 0.75)
        _loadedItem(3, '无关键字标题'), // matches metadata tag '全彩' (+0.9)
        _loadedItem(4, '负面标签作品'), // matches metadata tag '猎奇' (-0.8)
        _loadedItem(5, '已忽略作品'), // dismissed -> excluded
        _loadedItem(6, '排除标签作品'), // excluded tag in metadata -> excluded
      ];
      final metadata = <String, DiscoverDetailMetadata>{
        items[2].stableKey: const DiscoverDetailMetadata(tags: <String>['全彩']),
        items[3].stableKey: const DiscoverDetailMetadata(tags: <String>['猎奇']),
        items[5].stableKey: const DiscoverDetailMetadata(tags: <String>['剧透']),
      };
      final bridged = BridgedRecommendPreferences(
        excludedTags: const <String>['剧透'],
        dismissedWorkIds: const <int>[5],
        tagWeights: const <String, double>{
          '全彩': 0.9,
          '长篇': 0.6,
          '猎奇': -0.8,
        },
      );

      // Default evaluate() order is completely unchanged.
      final defaultEval = textMatcher.evaluateWithMetadata(
        items: items,
        rules: DiscoverRuleSet.empty,
        metadata: metadata,
      );
      expect(defaultEval.visibleFilteredItems.map((e) => e.item.comic.id), [
        1,
        2,
        3,
        4,
        5,
        6,
      ]);

      // Opt-in recommend() applies bridged exclusions & tag weights.
      final ranked = recMatcher.recommend(
        items: items,
        rules: DiscoverRuleSet.empty,
        metadata: metadata,
        bridgedPreferences: bridged,
      );
      expect(ranked.map((r) => r.item.comic.id), <int>[3, 2, 1, 4]);
      expect(ranked[0].preferenceScore, closeTo(0.9, 1e-6));
      expect(ranked[1].preferenceScore, closeTo(0.45, 1e-6));
      expect(ranked[2].preferenceScore, 0.0);
      expect(ranked[3].preferenceScore, closeTo(-0.8, 1e-6));

      // When Recommend is disabled, degrades cleanly to Discover-only behavior.
      final discoverOnly = recMatcher.recommend(
        items: items,
        rules: DiscoverRuleSet.empty,
        metadata: metadata,
        bridgedPreferences: BridgedRecommendPreferences.empty,
      );
      expect(discoverOnly.map((r) => r.item.comic.id).toSet(), {1, 2, 3, 4, 5, 6});
      expect(discoverOnly.every((r) => r.preferenceScore == 0.0), isTrue);
    });

    test('stays bounded to 300 loaded items even with bridged Recommend weights', () {
      const recMatcher = DiscoverRecommendationMatcher();
      final items = <DiscoverLoadedItem>[
        for (var id = 1; id <= 350; id++)
          _loadedItem(id, id > 300 ? '全彩 超出上限 $id' : '普通作品 $id'),
      ];
      final bridged = BridgedRecommendPreferences(
        tagWeights: const <String, double>{'全彩': 1.0},
      );

      final ranked = recMatcher.recommend(
        items: items,
        rules: DiscoverRuleSet.empty,
        limit: 500,
        bridgedPreferences: bridged,
      );
      expect(ranked, hasLength(300));
      expect(
        ranked.map((r) => r.item.comic.id),
        everyElement(inInclusiveRange(1, 300)),
      );
    });

    testWidgets('DiscoverScreen opt-in recommendations use bridged Recommend weights with zero network calls', (tester) async {
      final recKv = _MemoryRecommendKv();
      final stateKv = _MemoryRecommendKv();
      final recController = await _buildRecommendController(
        kv: recKv,
        orderedTags: const <String>['FullColor'],
        excludedTags: const <String>['Gore'],
      );
      final stateStore = DiscoveryStateStore(kv: stateKv);
      await stateStore.dismiss(const <int>[99]);

      final bridge = RecommendPreferenceBridge(
        controller: recController,
        discoveryStateStore: stateStore,
        sessionReader: () => const BridgeSessionSnapshot(
          origin: _origin,
          isLoggedIn: false,
          loginSessionVersion: 0,
        ),
        subscribeGlobalEvents: false,
      );
      configureRecommendPreferenceBridgeForTest(bridge);

      final discoverKv = <String, String>{};
      discoverRuleRepository = DiscoverRuleRepository(
        readProperty: (key) async => discoverKv[key] ?? '',
        writeProperty: (key, value) async {
          discoverKv[key] = value;
        },
      );
      configureDiscoverFeedExclusionsForTest(
        readProperty: (key) async => discoverKv[key] ?? '',
        writeProperty: (key, value) async {
          discoverKv[key] = value;
        },
      );

      discoverStore.recordLoadedPage(
        origin: _origin,
        source: DiscoverSource.updates,
        channelKey: 'all',
        channelLabel: '全部更新',
        page: 1,
        result: FetchComicResult(
          comics: <ComicSimple>[
            _comic(1, 'Ordinary First'),
            _comic(2, 'FullColor Preferred Second'),
            _comic(99, 'Dismissed Work'),
          ],
          currentPage: 1,
          maxPage: 1,
        ),
      );

      await tester.pumpWidget(const MaterialApp(home: DiscoverScreen()));
      await tester.pumpAndSettle();

      // Dismissed work 99 is hidden by bridged exclusion; 1 and 2 remain visible.
      expect(find.text('Dismissed Work'), findsNothing);
      expect(find.text('Ordinary First'), findsOneWidget);
      expect(find.text('FullColor Preferred Second'), findsOneWidget);

      // Before tapping recommendations, original feed order puts 1 above 2.
      final y1Before = tester.getTopLeft(find.text('Ordinary First')).dy;
      final y2Before =
          tester.getTopLeft(find.text('FullColor Preferred Second')).dy;
      expect(y1Before, lessThan(y2Before));

      // Tap opt-in recommendations toggle -> 2 ranks above 1 via Recommend weight.
      await tester.tap(find.byKey(const Key('DISCOVER_RECOMMENDATIONS_TOGGLE')));
      await tester.pumpAndSettle();

      final y1After = tester.getTopLeft(find.text('Ordinary First')).dy;
      final y2After =
          tester.getTopLeft(find.text('FullColor Preferred Second')).dy;
      expect(y2After, lessThan(y1After));
    });
  });

  group('Existing storage payload compatibility without migration', () {
    test('loads existing lab_tag_recommend_v1, lab_discovery_state_v1, and lab_discover_rules_v1 payloads unchanged', () async {
      final rawRecommendV1 = jsonEncode(<String, Object?>{
        'v': 1,
        'enabled': true,
        'imported': <String, Object?>{
          'ord': <String>['FullColor', 'Fantasy'],
          'exc': <String>['Gore'],
          'at': 1700000000000,
        },
        'at': 1700000000000,
      });
      final rawDiscoveryState = jsonEncode(<String, Object?>{
        'v': 1,
        'seen': <int>[10, 20],
        'dismissed': <int>[30, 40],
      });
      final rawDiscoverRules = jsonEncode(<String, Object?>{
        'v': 1,
        'rules': <Map<String, Object?>>[
          <String, Object?>{
            'id': 'sub-1',
            'kind': 'subscribe',
            'keyword': 'Fantasy',
          },
          <String, Object?>{
            'id': 'keep-1',
            'kind': 'keep_exception',
            'keyword': 'Special',
          },
        ],
      });

      final kv = _MemoryRecommendKv()
        ..values[labTagRecommendPropertyKey] = rawRecommendV1
        ..values[labDiscoveryStatePropertyKey] = rawDiscoveryState
        ..values[DiscoverRuleRepository.storageKeyFor(DiscoverSource.updates)] =
            rawDiscoverRules;

      final recStore = RecommendStore(kv: kv);
      final recState = await recStore.loadState();
      expect(recState.enabled, isTrue);
      expect(recState.importedTags.orderedTags, <String>['FullColor', 'Fantasy']);
      expect(recState.importedTags.excludedTags, <String>['Gore']);

      final discStateStore = DiscoveryStateStore(kv: kv);
      final discState = await discStateStore.load();
      expect(discState.seenIds, <int>{10, 20});
      expect(discState.dismissedIds, <int>{30, 40});

      final ruleRepo = DiscoverRuleRepository(
        readProperty: kv.read,
        writeProperty: kv.write,
      );
      final loadedRules = await ruleRepo.load(DiscoverSource.updates);
      expect(loadedRules.subscriptions.map((r) => r.keyword), <String>['Fantasy']);
      expect(loadedRules.keepExceptions.map((r) => r.keyword), <String>['Special']);

      // Zero migrations or rewrites happened on load.
      expect(kv.writeCount, 0);
      expect(kv.values[labTagRecommendPropertyKey], rawRecommendV1);
      expect(kv.values[labDiscoveryStatePropertyKey], rawDiscoveryState);
      expect(
        kv.values[DiscoverRuleRepository.storageKeyFor(DiscoverSource.updates)],
        rawDiscoverRules,
      );
    });
  });
}
