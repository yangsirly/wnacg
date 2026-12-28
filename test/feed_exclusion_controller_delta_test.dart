import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/convert.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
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
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/screens/components/feed_exclusion_controller.dart';

const String _origin = 'https://delta-test.example.test';
const String _originAlt = 'https://delta-alt.example.test';

class _MemoryRecommendKv implements RecommendKvStore {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String> read(String key) async => values[key] ?? '';

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }
}

class _GateTagCache extends ComicTagCache {
  final Map<String, Completer<void>> gatesByScopeTag =
      <String, Completer<void>>{};
  final List<List<int>> startedBatches = <List<int>>[];
  int activeCount = 0;
  int maxConcurrentCount = 0;

  @override
  Future<Map<int, ComicTagCacheEntry>> lookupEntryBatchAsync(
    String origin,
    Iterable<int> comicIds, {
    bool allowExpiredNonEmpty = false,
    int? nowMs,
    Duration? ttlOverride,
  }) async {
    final ids = comicIds.toList(growable: false);
    startedBatches.add(ids);
    activeCount++;
    if (activeCount > maxConcurrentCount) {
      maxConcurrentCount = activeCount;
    }
    try {
      for (final gate in gatesByScopeTag.values) {
        if (!gate.isCompleted) {
          await gate.future;
          break;
        }
      }
      return await super.lookupEntryBatchAsync(
        origin,
        ids,
        allowExpiredNonEmpty: allowExpiredNonEmpty,
        nowMs: nowMs,
        ttlOverride: ttlOverride,
      );
    } finally {
      activeCount--;
    }
  }
}

ComicSimple _comic(int id, String title) =>
    ComicSimple(id: id, cover: '/cover/$id.webp', title: title, favouriteId: 0);

({int hiddenCount, bool Function(ComicSimple comic) isExcluded})
_evaluateReferenceExclusions({
  required String origin,
  required DiscoverSource source,
  required List<ComicSimple> comics,
  required DiscoverRuleSet exclusions,
  required DiscoverTextMatcher matcher,
  required Map<String, DiscoverDetailMetadata> metadata,
}) {
  if (comics.isEmpty || !exclusions.hasExcludes) {
    return (hiddenCount: 0, isExcluded: (_) => false);
  }
  final items = <DiscoverLoadedItem>[
    for (final comic in comics)
      DiscoverLoadedItem(
        origin: origin,
        source: source,
        channelKey: '',
        channelLabel: '',
        page: 1,
        comic: comic,
      ),
  ];
  final evaluation = matcher.evaluateWithMetadata(
    items: items,
    rules: exclusions,
    metadata: metadata,
  );
  final excludedIds = <int>{
    for (final entry in evaluation.allItems)
      if (entry.isExcluded && entry.item.comic.id > 0) entry.item.comic.id,
  };
  final excludedUnknownIdComics = <ComicSimple>{
    for (final entry in evaluation.allItems)
      if (entry.isExcluded && entry.item.comic.id <= 0) entry.item.comic,
  };
  bool isExcluded(ComicSimple comic) => comic.id > 0
      ? excludedIds.contains(comic.id)
      : excludedUnknownIdComics.contains(comic);

  var hiddenCount = 0;
  for (final comic in comics) {
    if (isExcluded(comic)) {
      hiddenCount++;
    }
  }
  return (hiddenCount: hiddenCount, isExcluded: isExcluded);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late TagRecommendController recommendController;
  late DiscoverFilterMetadataIndex metadataIndex;
  late ComicTagCache tagCache;
  Directory? tempDir;

  Future<void> setupRules({
    List<String> excludedTags = const <String>[],
    List<DiscoverRule> discoverRules = const <DiscoverRule>[],
  }) async {
    recommendController = TagRecommendController();
    await recommendController.setEnabled(true);
    await recommendController.applyImportedTags(
      orderedTags: const <String>['纯爱'],
      excludedTags: excludedTags,
    );
    configureRecommendPreferenceBridgeForTest(
      RecommendPreferenceBridge(
        controller: recommendController,
        discoveryStateStore: DiscoveryStateStore(kv: _MemoryRecommendKv()),
        sessionReader: () => const BridgeSessionSnapshot(
          origin: _origin,
          isLoggedIn: false,
          loginSessionVersion: 0,
        ),
        subscribeGlobalEvents: false,
      ),
    );
    if (discoverRules.isNotEmpty) {
      configureDiscoverAccessForTest(initialEnabled: true, markLoaded: true);
      configureDiscoverFeedExclusionsForTest(
        initialOptIn: true,
        markLoaded: true,
      );
      await discoverRuleRepository.save(
        DiscoverSource.updates,
        DiscoverRuleSet(discoverRules),
      );
      discoverFeedRuleCache.clear();
    }
  }

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('wnacg_delta_test_');
    await initStorage(root: tempDir!.path);
    metadataIndex = DiscoverFilterMetadataIndex();
    tagCache = ComicTagCache();
    discoverFilterMetadata.clear();
    configureDiscoverAccessForTest(initialEnabled: false, markLoaded: true);
    configureDiscoverFeedExclusionsForTest(
      initialOptIn: false,
      markLoaded: true,
    );
    resetDiscoverForTest(resetMatcher: false);
    discoverMatcherProvider.resetForTest(
      converter: ZhConverter.fromDictionaries(
        phrasesText: '獵奇\t猎奇\n純愛\t纯爱\n',
        charactersText: '體\t体\n簡\t简\n',
      ),
    );
    discoverFeedRuleCache.clear();
  });

  tearDown(() async {
    resetRecommendPreferenceBridgeForTest();
    resetDiscoverAccessForTest();
    resetDiscoverFeedExclusionsForTest();
    resetDiscoverForTest();
    discoverFeedRuleCache.clear();
    discoverFilterMetadata.clear();
    await tagCache.clear();
    await closeStorage();
    if (tempDir != null && await tempDir!.exists()) {
      await tempDir!.delete(recursive: true);
    }
    tempDir = null;
  });

  test(
    'append-only 20-page pagination evaluates each comic once, matches full evaluation, and preserves closure identity when no new item is excluded',
    () async {
      final rules = <DiscoverRule>[
        for (var i = 0; i < 12; i++)
          DiscoverRule(
            id: 'ex_title_$i',
            kind: DiscoverRuleKind.exclude,
            target: DiscoverRuleTarget.title,
            keyword: '屏蔽词$i',
          ),
        const DiscoverRule(
          id: 'ex_t2s',
          kind: DiscoverRuleKind.exclude,
          target: DiscoverRuleTarget.title,
          keyword: '猎奇',
        ),
        const DiscoverRule(
          id: 'ex_work',
          kind: DiscoverRuleKind.exclude,
          target: DiscoverRuleTarget.workDislike,
          keyword: '250',
        ),
        const DiscoverRule(
          id: 'keep_exc',
          kind: DiscoverRuleKind.keepException,
          target: DiscoverRuleTarget.title,
          keyword: '保留特例',
        ),
      ];
      await setupRules(
        excludedTags: const <String>['猎奇', '重口'],
        discoverRules: rules,
      );

      final controller = FeedExclusionController(
        source: DiscoverSource.updates,
        recommendController: recommendController,
        metadataIndex: metadataIndex,
        tagCache: tagCache,
      );
      addTearDown(controller.dispose);

      await controller.refreshExclusions();
      controller.debugResetEvaluationCountersForTest();

      final activeExclusions = buildFeedExclusionRuleSet(
        rules: DiscoverRuleSet(rules),
        bridgedPreferences: await recommendPreferenceBridge.loadForFiltering(),
      );
      final matcher = discoverMatcherProvider.current;

      final cumulative = <ComicSimple>[];
      final allMetadata = <String, DiscoverDetailMetadata>{};
      var listenerCalls = 0;
      controller.addListener(() => listenerCalls++);

      for (var page = 1; page <= 20; page++) {
        final pageComics = <ComicSimple>[];
        for (var slot = 0; slot < 24; slot++) {
          final id = (page - 1) * 24 + slot + 1;
          // Make even pages have zero exclusions to verify closure stability.
          final String title;
          if (page.isEven) {
            title = '正常作品 $id';
          } else if (slot == 0) {
            title = '含獵奇作品 $id'; // triggers OpenCC t2s folding
          } else if (slot == 1) {
            title = '含屏蔽词3且保留特例 $id'; // rescued by keepException
          } else if (slot == 2) {
            title = '含屏蔽词5作品 $id';
          } else {
            title = '普通作品 $id';
          }
          pageComics.add(_comic(id, title));
          if (page.isOdd && slot == 3) {
            await tagCache.putMetadataBatch(_origin, {
              id: (tags: <String>['重口'], pageCount: null, favoriteCount: null),
            });
            allMetadata['$_origin#$id'] = const DiscoverDetailMetadata(
              tags: <String>['重口'],
            );
          }
        }

        await controller.preparePage(
          origin: _origin,
          scopeKey: 'updates',
          comics: pageComics,
          page: page,
        );

        final filterBefore = controller.itemFilterFor('updates');
        final listenersBefore = listenerCalls;
        cumulative.addAll(pageComics);

        controller.syncLoadedItems(
          'updates',
          List<ComicSimple>.unmodifiable(cumulative),
          origin: _origin,
        );

        final reference = _evaluateReferenceExclusions(
          origin: _origin,
          source: DiscoverSource.updates,
          comics: cumulative,
          exclusions: activeExclusions,
          matcher: matcher,
          metadata: allMetadata,
        );
        expect(controller.hiddenCountFor('updates'), reference.hiddenCount);

        final filterAfter = controller.itemFilterFor('updates')!;
        for (final comic in cumulative) {
          expect(
            filterAfter(comic),
            !reference.isExcluded(comic),
            reason: 'Mismatch on page $page for comic ${comic.id}',
          );
        }

        if (page > 1 && page.isEven) {
          // No new excluded items on even pages -> filter closure stays identical.
          expect(identical(filterBefore, filterAfter), isTrue);
          expect(listenerCalls, listenersBefore);
        } else if (page > 1) {
          // Odd pages add excluded items -> filter revision bumps.
          expect(identical(filterBefore, filterAfter), isFalse);
          expect(listenerCalls, greaterThan(listenersBefore));
        }
      }

      // Each of the 480 comics across 20 pages was evaluated exactly once.
      expect(controller.debugEvaluatedComicCount, 480);
      // Only page 1 ran a full scope evaluation; pages 2..20 used delta eval.
      expect(controller.debugScopeEvaluationCount, 1);
    },
  );

  test(
    'preserves first-seen comic ID deduplication across pages and handles unknown-ID comics',
    () async {
      await setupRules(
        discoverRules: const <DiscoverRule>[
          DiscoverRule(
            id: 'ex_bad',
            kind: DiscoverRuleKind.exclude,
            target: DiscoverRuleTarget.title,
            keyword: '屏蔽',
          ),
        ],
      );

      final controller = FeedExclusionController(
        source: DiscoverSource.updates,
        recommendController: recommendController,
        metadataIndex: metadataIndex,
        tagCache: tagCache,
      );
      addTearDown(controller.dispose);
      await controller.refreshExclusions();
      controller.debugResetEvaluationCountersForTest();

      final c1Visible = _comic(10, '安全作品');
      final c2Excluded = _comic(20, '屏蔽作品');
      final cUnknownExcluded = _comic(0, '屏蔽未知ID');

      controller.syncLoadedItems('updates', <ComicSimple>[
        c1Visible,
        c2Excluded,
        cUnknownExcluded,
      ], origin: _origin);
      expect(controller.hiddenCountFor('updates'), 2);
      expect(controller.debugEvaluatedComicCount, 3);

      // Page 2 appends duplicate id=10 (now with excluded title, must stay
      // visible because id=10 was first seen as visible) and duplicate id=20
      // (must increment hiddenCount without re-evaluating id=20).
      final c1Dup = _comic(10, '屏蔽重复ID');
      final c2Dup = _comic(20, '安全重复ID');
      controller.syncLoadedItems('updates', <ComicSimple>[
        c1Visible,
        c2Excluded,
        cUnknownExcluded,
        c1Dup,
        c2Dup,
      ], origin: _origin);

      expect(controller.hiddenCountFor('updates'), 3);
      expect(
        controller.debugEvaluatedComicCount,
        3,
      ); // duplicates not re-evaluated
      final filter = controller.itemFilterFor('updates')!;
      expect(filter(c1Visible), isTrue);
      expect(filter(c1Dup), isTrue);
      expect(filter(c2Excluded), isFalse);
      expect(filter(cUnknownExcluded), isFalse);
    },
  );

  test(
    'falls back to full re-evaluation on replacement, truncation, clear, and scope metadata change',
    () async {
      await setupRules(
        discoverRules: const <DiscoverRule>[
          DiscoverRule(
            id: 'ex_bad',
            kind: DiscoverRuleKind.exclude,
            target: DiscoverRuleTarget.title,
            keyword: '屏蔽',
          ),
        ],
      );

      final controller = FeedExclusionController(
        source: DiscoverSource.updates,
        recommendController: recommendController,
        metadataIndex: metadataIndex,
        tagCache: tagCache,
      );
      addTearDown(controller.dispose);
      await controller.refreshExclusions();
      controller.debugResetEvaluationCountersForTest();

      final page1 = <ComicSimple>[_comic(1, '屏蔽A'), _comic(2, '正常B')];
      controller.syncLoadedItems('updates', page1, origin: _origin);
      expect(controller.debugScopeEvaluationCount, 1);
      expect(controller.hiddenCountFor('updates'), 1);

      // Pull-to-refresh / replacement with same length -> full re-eval.
      final refreshed = <ComicSimple>[_comic(3, '正常C'), _comic(4, '正常D')];
      controller.syncLoadedItems('updates', refreshed, origin: _origin);
      expect(controller.debugScopeEvaluationCount, 2);
      expect(controller.hiddenCountFor('updates'), 0);

      // Append -> delta eval (no full scope eval).
      final expanded = <ComicSimple>[...refreshed, _comic(5, '屏蔽E')];
      controller.syncLoadedItems('updates', expanded, origin: _origin);
      expect(controller.debugScopeEvaluationCount, 2);
      expect(controller.hiddenCountFor('updates'), 1);

      // Truncation (shrink) -> full re-eval.
      controller.syncLoadedItems(
        'updates',
        expanded.sublist(0, 2),
        origin: _origin,
      );
      expect(controller.debugScopeEvaluationCount, 3);
      expect(controller.hiddenCountFor('updates'), 0);

      // Scope metadata change (origin changes) -> full re-eval.
      controller.syncLoadedItems('updates', <ComicSimple>[
        ...expanded.sublist(0, 2),
        _comic(6, '屏蔽F'),
      ], origin: _originAlt);
      expect(controller.debugScopeEvaluationCount, 4);
      expect(controller.hiddenCountFor('updates'), 1);

      // Clear -> full re-eval.
      controller.syncLoadedItems(
        'updates',
        const <ComicSimple>[],
        origin: _originAlt,
      );
      expect(controller.debugScopeEvaluationCount, 5);
      expect(controller.hiddenCountFor('updates'), 0);
    },
  );

  test(
    'refreshExclusions hydrates multiple scopes concurrently and evaluates each scope once per refresh',
    () async {
      await setupRules(excludedTags: const <String>['猎奇']);
      final gateCache = _GateTagCache();
      await gateCache.putMetadataBatch(_origin, {
        101: (tags: <String>['猎奇'], pageCount: null, favoriteCount: null),
        201: (tags: <String>['猎奇'], pageCount: null, favoriteCount: null),
      });

      final controller = FeedExclusionController(
        source: DiscoverSource.rank,
        recommendController: recommendController,
        metadataIndex: metadataIndex,
        tagCache: gateCache,
      );
      addTearDown(controller.dispose);

      // Populate two loaded scopes (day + week) before refresh.
      controller.syncLoadedItems(
        'day',
        <ComicSimple>[_comic(101, '日榜A'), _comic(102, '日榜B')],
        origin: _origin,
        channelKey: 'day',
        channelLabel: '日榜',
      );
      controller.syncLoadedItems(
        'week',
        <ComicSimple>[_comic(201, '周榜A'), _comic(202, '周榜B')],
        origin: _origin,
        channelKey: 'week',
        channelLabel: '周榜',
      );

      controller.debugResetEvaluationCountersForTest();
      final gate = Completer<void>();
      gateCache.gatesByScopeTag['shared'] = gate;

      final refreshFuture = controller.refreshExclusions();
      // Wait for async rule loading & Future.wait dispatch to reach both scopes.
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(gateCache.startedBatches.length, 2);
      expect(gateCache.maxConcurrentCount, 2);

      gate.complete();
      await refreshFuture;

      // Exactly 1 full scope evaluation per loaded scope (2 scopes total), not 2x.
      expect(controller.debugScopeEvaluationCount, 2);
      expect(controller.hiddenCountFor('day'), 1);
      expect(controller.hiddenCountFor('week'), 1);
    },
  );
}
