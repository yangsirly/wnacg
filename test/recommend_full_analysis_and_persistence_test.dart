import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/login_state.dart' as login_config;
import 'package:wnacg/lab/recommend/comic_tag_cache.dart';
import 'package:wnacg/lab/recommend/discover_exclusion_bridge.dart';
import 'package:wnacg/lab/recommend/discovery_mixer.dart';
import 'package:wnacg/lab/recommend/discovery_screen.dart';
import 'package:wnacg/lab/recommend/discovery_session_controller.dart';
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

ComicSimple _comic(int id, {String? title}) =>
    ComicSimple(id: id, cover: '', title: title ?? 'Work $id', favouriteId: 0);

DiscoveryPick _pick(int id) => DiscoveryPick(
  comic: _comic(id),
  matchedTags: const <String>['Alpha'],
  score: 1.0,
);

DiscoverExclusionBridge _disabledExclusionBridge() => DiscoverExclusionBridge(
  discoverEnabledReader: () => false,
  ensureDiscoverEnabledLoaded: () async {},
);

Future<TagRecommendController> _buildController() async {
  final fixedTime = DateTime(2026, 12, 24, 12);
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
    orderedTags: const <String>['Alpha', 'Beta', 'Gamma'],
    excludedTags: const <String>['Blocked'],
  );
  return controller;
}

Widget _wrapScreen(Widget child) => MaterialApp(home: child);

void _useTallSurface(WidgetTester tester) {
  tester.view.physicalSize = const Size(1080, 2600);
  tester.view.devicePixelRatio = 2.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

void main() {
  test(
    'enrichAllCandidates analyzes every uncached candidate beyond 48 and skips cache hits',
    () async {
      final controller = await _buildController();
      final profile = controller.snapshot.ranking!.profile;
      final cache = ComicTagCache(kv: _MemoryKv());
      const origin = 'https://example.invalid';
      final coarsePicks = List<DiscoveryPick>.generate(
        60,
        (index) => _pick(1000 + index),
      );
      // Pre-cache 5 works so they must be skipped without hitting tagLoader.
      await cache.putMetadataBatch(
        origin,
        <int, ({List<String> tags, int? pageCount, int? favoriteCount})>{
          1000: (
            tags: const <String>['Alpha', 'Beta'],
            pageCount: null,
            favoriteCount: null,
          ),
          1001: (
            tags: const <String>['Alpha'],
            pageCount: null,
            favoriteCount: null,
          ),
          1002: (
            tags: const <String>['Alpha'],
            pageCount: null,
            favoriteCount: null,
          ),
          1003: (
            tags: const <String>['Alpha'],
            pageCount: null,
            favoriteCount: null,
          ),
          1004: (
            tags: const <String>['Alpha'],
            pageCount: null,
            favoriteCount: null,
          ),
        },
      );

      final fetchedIds = <int>[];
      final result = await enrichAndRerankDiscoveryPicks(
        profile: profile,
        coarsePicks: coarsePicks,
        siteOrigin: origin,
        cache: cache,
        enrichAllCandidates: true,
        allowShortDelayForTest: true,
        requestDelay: Duration.zero,
        isCurrent: () => true,
        tagLoader: (id) async {
          fetchedIds.add(id);
          return const <String>['Alpha', 'Beta'];
        },
      );

      expect(result.stopReason, DetailEnrichStopReason.completed);
      expect(result.analyzeAll, isTrue);
      expect(result.cacheHits, 5);
      expect(result.fetchedCount, 55);
      expect(fetchedIds.length, 55);
      expect(
        fetchedIds.toSet().intersection(<int>{1000, 1001, 1002, 1003, 1004}),
        isEmpty,
      );
      expect(result.totalTargets, 55);
      expect(result.budget, 55);
    },
  );

  test(
    'retryOnRateLimit backs off on HTTP 429 with countdown progress and retries successfully',
    () async {
      final controller = await _buildController();
      final profile = controller.snapshot.ranking!.profile;
      final attempts = <int>[];
      final seenWaitingPhases = <DetailEnrichProgress>[];
      final governor = RecommendRequestGovernor(
        minInterval: Duration.zero,
        defaultCooldown: const Duration(milliseconds: 200),
      );
      final result = await enrichAndRerankDiscoveryPicks(
        profile: profile,
        coarsePicks: <DiscoveryPick>[_pick(201), _pick(202)],
        siteOrigin: 'https://example.invalid',
        enrichAllCandidates: true,
        retryOnRateLimit: true,
        maxRateLimitRetries: 2,
        maxRateLimitBackoff: const Duration(milliseconds: 250),
        allowShortDelayForTest: true,
        requestDelay: Duration.zero,
        governor: governor,
        isCurrent: () => true,
        tagLoader: (id) async {
          attempts.add(id);
          if (id == 201 && attempts.where((e) => e == 201).length == 1) {
            throw const site.SiteHttpException(
              'rate limited',
              statusCode: 429,
              retryAfter: Duration(milliseconds: 150),
            );
          }
          return const <String>['Alpha'];
        },
        onProgress: (progress) {
          if (progress.phase == DetailEnrichPhase.waitingRateLimit) {
            seenWaitingPhases.add(progress);
          }
        },
      );

      expect(result.stopReason, DetailEnrichStopReason.completed);
      expect(result.fetchedCount, 2);
      expect(result.failedCount, 0);
      expect(attempts.where((e) => e == 201).length, 2);
      expect(seenWaitingPhases, isNotEmpty);
      expect(seenWaitingPhases.first.retryAttempt, 1);
      expect(seenWaitingPhases.first.retryCountdownSeconds, greaterThan(0));
    },
  );

  testWidgets(
    'leaving and reopening DiscoveryScreen keeps search results and in-flight full analysis alive',
    (tester) async {
      _useTallSurface(tester);
      final controller = await _buildController();
      final sessionController = RecommendDiscoverySessionController();
      final tagCache = ComicTagCache(kv: _MemoryKv());
      final stateStore = DiscoveryStateStore(kv: _MemoryKv());
      final gate = Completer<void>();
      final detailCalls = <int>[];

      Widget buildScreen() => _wrapScreen(
        RecommendDiscoveryScreen(
          controller: controller,
          sessionControllerForTest: sessionController,
          accountScopeForTest: () => 'account-a',
          currentSiteOriginForTest: () => 'https://example.invalid',
          stateStoreForTest: stateStore,
          tagCacheForTest: tagCache,
          autoFirstStageEnrichForTest: false,
          detailEnrichDelayForTest: Duration.zero,
          discoverExclusionBridgeForTest: _disabledExclusionBridge(),
          tagPageLoaderForTest: (tag, page) async => FetchComicResult(
            comics: <ComicSimple>[_comic(301), _comic(302), _comic(303)],
            currentPage: page,
            maxPage: 1,
          ),
          comicTagLoaderForTest: (id) async {
            detailCalls.add(id);
            await gate.future;
            return const <String>['Alpha', 'Beta'];
          },
        ),
      );

      await tester.pumpWidget(buildScreen());
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(discoveryModeWideChipKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(wideDiscoverySearchButtonKey));
      await tester.pumpAndSettle();

      expect(find.byKey(discoveryItemKey(301)), findsOneWidget);
      expect(find.byKey(wideDiscoveryMoreActionsButtonKey), findsOneWidget);

      // Start one-click full analysis via overflow menu.
      await tester.tap(find.byKey(wideDiscoveryMoreActionsButtonKey));
      await tester.pumpAndSettle();
      expect(find.byKey(wideDiscoveryEnrichAllButtonKey), findsOneWidget);
      await tester.tap(find.byKey(wideDiscoveryEnrichAllButtonKey));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.byKey(wideDiscoveryEnrichProgressKey), findsOneWidget);
      expect(find.textContaining('全量分析进行中'), findsOneWidget);
      expect(detailCalls, isNotEmpty);

      // Leave the screen (simulate opening a comic or switching tabs).
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: Text('Away'))),
      );
      await tester.pump();

      // Complete the pending enrichment while DiscoveryScreen is disposed.
      gate.complete();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));

      // Re-open DiscoveryScreen and verify results + enriched status resumed.
      await tester.pumpWidget(buildScreen());
      await tester.pumpAndSettle();

      expect(find.byKey(discoveryItemKey(301)), findsOneWidget);
      expect(find.byKey(wideDiscoveryEnrichStatusKey), findsOneWidget);
      expect(detailCalls.toSet(), equals(<int>{301, 302, 303}));
    },
  );

  testWidgets(
    'manual clear-and-reset button cancels running enrichment and wipes results',
    (tester) async {
      _useTallSurface(tester);
      final controller = await _buildController();
      final sessionController = RecommendDiscoverySessionController();
      final gate = Completer<void>();

      await tester.pumpWidget(
        _wrapScreen(
          RecommendDiscoveryScreen(
            controller: controller,
            sessionControllerForTest: sessionController,
            accountScopeForTest: () => 'account-clear',
            currentSiteOriginForTest: () => 'https://example.invalid',
            stateStoreForTest: DiscoveryStateStore(kv: _MemoryKv()),
            tagCacheForTest: ComicTagCache(kv: _MemoryKv()),
            autoFirstStageEnrichForTest: false,
            detailEnrichDelayForTest: Duration.zero,
            discoverExclusionBridgeForTest: _disabledExclusionBridge(),
            tagPageLoaderForTest: (tag, page) async => FetchComicResult(
              comics: <ComicSimple>[_comic(401), _comic(402)],
              currentPage: page,
              maxPage: 1,
            ),
            comicTagLoaderForTest: (id) async {
              await gate.future;
              return const <String>['Alpha'];
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(discoveryModeWideChipKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(wideDiscoverySearchButtonKey));
      await tester.pumpAndSettle();
      expect(find.byKey(discoveryItemKey(401)), findsOneWidget);

      await tester.tap(find.byKey(wideDiscoveryMoreActionsButtonKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(wideDiscoveryEnrichAllButtonKey));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byKey(wideDiscoveryEnrichProgressKey), findsOneWidget);

      // Tap explicit clear-and-reset button in AppBar and confirm in dialog.
      await tester.tap(find.byKey(discoveryClearAndResetButtonKey));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.byKey(discoveryClearResetDialogKey), findsOneWidget);
      await tester.tap(find.byKey(discoveryClearResetConfirmButtonKey));
      gate.complete();
      await tester.pumpAndSettle();

      expect(find.byKey(discoveryItemKey(401)), findsNothing);
      expect(find.byKey(wideDiscoveryEnrichProgressKey), findsNothing);
      expect(find.byKey(wideDiscoverySearchButtonKey), findsOneWidget);
      final stored = sessionController.existingStateForScope(
        recommendAccountScopeId('account-clear'),
      );
      expect(stored?.wideEnriching ?? false, isFalse);
      expect(stored?.wideSession, isNull);
    },
  );

  testWidgets(
    'account switching strictly isolates persistent discovery sessions',
    (tester) async {
      _useTallSurface(tester);
      final controller = await _buildController();
      final sessionController = RecommendDiscoverySessionController();
      var activeScope = 'account-1';

      await tester.pumpWidget(
        _wrapScreen(
          RecommendDiscoveryScreen(
            controller: controller,
            sessionControllerForTest: sessionController,
            accountScopeForTest: () => activeScope,
            currentSiteOriginForTest: () => 'https://example.invalid',
            stateStoreForTest: DiscoveryStateStore(kv: _MemoryKv()),
            tagCacheForTest: ComicTagCache(kv: _MemoryKv()),
            autoFirstStageEnrichForTest: false,
            detailEnrichDelayForTest: Duration.zero,
            discoverExclusionBridgeForTest: _disabledExclusionBridge(),
            tagPageLoaderForTest: (tag, page) async => FetchComicResult(
              comics: <ComicSimple>[
                _comic(activeScope == 'account-1' ? 501 : 601),
              ],
              currentPage: page,
              maxPage: 1,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(discoveryModeWideChipKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(wideDiscoverySearchButtonKey));
      await tester.pumpAndSettle();
      expect(find.byKey(discoveryItemKey(501)), findsOneWidget);

      // Switch to account-2: must not leak account-1's picks.
      activeScope = 'account-2';
      login_config.loginEvent.value++;
      await tester.pumpAndSettle();
      expect(find.byKey(discoveryItemKey(501)), findsNothing);
      expect(find.byKey(wideDiscoverySearchButtonKey), findsOneWidget);

      // Switch back to account-1: account-1's own picks are restored intact.
      activeScope = 'account-1';
      login_config.loginEvent.value++;
      await tester.pumpAndSettle();
      expect(find.byKey(discoveryItemKey(501)), findsOneWidget);
    },
  );
}
