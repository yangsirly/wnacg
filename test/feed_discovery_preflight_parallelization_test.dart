import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/home.dart' as home_backend;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/lab/discover/discover_access.dart';
import 'package:wnacg/lab/discover/discover_filter.dart';
import 'package:wnacg/lab/discover/discover_matcher.dart';
import 'package:wnacg/lab/discover/discover_models.dart';
import 'package:wnacg/lab/discover/discover_store.dart';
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
import 'package:wnacg/lab/share/reading_list_codec.dart';
import 'package:wnacg/lab/share/reading_list_store.dart';
import 'package:wnacg/screens/components/feed_exclusion_controller.dart';

const String _testOrigin = 'https://parallel-test.example.test';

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
  @override
  Future<RecommendLocalDataset> loadTaggedLocalData({
    int historyLimit = defaultRecommendHistoryLimit,
  }) async => RecommendLocalDataset.empty;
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

class _GatedComicTagCache extends ComicTagCache {
  Completer<Map<int, ComicTagCacheEntry>>? gate;
  int lookupCalls = 0;

  @override
  Future<Map<int, ComicTagCacheEntry>> lookupEntryBatchAsync(
    String origin,
    Iterable<int> comicIds, {
    bool allowExpiredNonEmpty = false,
    int? nowMs,
    Duration? ttlOverride,
  }) {
    lookupCalls++;
    final currentGate = gate;
    if (currentGate != null) {
      return currentGate.future;
    }
    return Future<Map<int, ComicTagCacheEntry>>.value(
      const <int, ComicTagCacheEntry>{},
    );
  }
}

class _GatedRuleRepository extends DiscoverRuleRepository {
  final Future<DiscoverRuleSet> Function(DiscoverSource source) _onLoad;

  _GatedRuleRepository(this._onLoad)
    : super(readProperty: (_) async => '', writeProperty: (_, _) async {});

  @override
  Future<DiscoverRuleSet> load(DiscoverSource source) => _onLoad(source);
}

class _CountingMatcherProvider extends DiscoverMatcherProvider {
  int ensureLoadedCalls = 0;

  @override
  Future<DiscoverTextMatcher> ensureLoaded() async {
    ensureLoadedCalls++;
    return const DiscoverTextMatcher();
  }
}

ComicSimple _comic(int id, String title) =>
    ComicSimple(id: id, cover: '/cover/$id.webp', title: title, favouriteId: 0);

DiscoverLoadedItem _loadedItem(int id, String title) => DiscoverLoadedItem(
  origin: _testOrigin,
  source: DiscoverSource.updates,
  channelKey: 'all',
  channelLabel: 'all',
  page: 1,
  comic: _comic(id, title),
);

home_backend.HomePageResult _homePage(List<ComicSimple> comics) {
  return home_backend.HomePageResult(
    sections: <home_backend.HomeSection>[
      home_backend.HomeSection(
        id: 'sec1',
        title: 'Latest',
        morePath: null,
        cateId: null,
        items: <home_backend.HomeComicItem>[
          for (final comic in comics) home_backend.HomeComicItem(comic: comic),
        ],
      ),
    ],
    sourceUri: Uri.parse('$_testOrigin/'),
  );
}

Future<TagRecommendController> _createEnabledController() async {
  final kv = _MemoryRecommendKv();
  final controller = TagRecommendController(
    store: RecommendStore(kv: kv),
    localDataSource: _StubLocalDataSource(),
    folderSource: _DummyFolderSource(),
  );
  await controller.setEnabled(true);
  await controller.applyImportedTags(
    orderedTags: const <String>['纯爱'],
    excludedTags: const <String>[],
  );
  await controller.loadView();
  return controller;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('FeedPersonalizationCoordinator parallelization', () {
    test(
      'loads all DiscoverSource rule sets and bridged preferences concurrently with per-source error isolation',
      () async {
        final sourceGates = <DiscoverSource, Completer<DiscoverRuleSet>>{
          for (final source in DiscoverSource.values)
            source: Completer<DiscoverRuleSet>(),
        };
        final bridgedGate = Completer<BridgedRecommendPreferences>();
        final startedSources = <DiscoverSource>{};
        var bridgedStarted = false;

        final coordinator = FeedPersonalizationCoordinator(
          observeCreators: (_) async {},
          discoverFeedExclusionsEnabledReader: () => true,
          loadSourceRules: (source) {
            startedSources.add(source);
            return sourceGates[source]!.future;
          },
          loadBridgedPreferences: () {
            bridgedStarted = true;
            return bridgedGate.future;
          },
          ensureMatcherLoaded: () async => const DiscoverTextMatcher(),
          metadataIndex: DiscoverFilterMetadataIndex(),
          tagCache: _GatedComicTagCache(),
          hostReader: () => _testOrigin,
          accountScopeReader: () => 'scope-a',
        );

        final page = _homePage(<ComicSimple>[
          _comic(1, 'Keep this work'),
          _comic(2, 'Blocked by source rule'),
          _comic(3, 'Dismissed by bridged prefs'),
        ]);

        final future = coordinator.personalizeHomePage(
          origin: _testOrigin,
          pageResult: page,
          isStillCurrent: () => true,
        );

        await Future<void>.delayed(Duration.zero);

        // Every source and bridged preferences must have started before any completes.
        expect(startedSources, equals(DiscoverSource.values.toSet()));
        expect(bridgedStarted, isTrue);

        // Fail the first source to verify per-source error isolation.
        sourceGates[DiscoverSource.values.first]!.completeError(
          StateError('corrupt source'),
        );
        for (var i = 1; i < DiscoverSource.values.length; i++) {
          final source = DiscoverSource.values[i];
          sourceGates[source]!.complete(
            i == 1
                ? DiscoverRuleSet(const <DiscoverRule>[
                    DiscoverRule(
                      id: 'r_block',
                      kind: DiscoverRuleKind.exclude,
                      target: DiscoverRuleTarget.title,
                      keyword: 'Blocked by source rule',
                    ),
                  ])
                : DiscoverRuleSet.empty,
          );
        }
        bridgedGate.complete(
          BridgedRecommendPreferences(
            excludedTags: const <String>[],
            dismissedWorkIds: const <int>{3},
          ),
        );

        final result = await future;
        final visibleIds = result.sections.single.items
            .map((item) => item.comic.id)
            .toList();
        expect(visibleIds, <int>[1]);
      },
    );

    test(
      'runs _ensureMatcherLoaded and loadDiscoverFilterMetadata concurrently after exclusions are confirmed',
      () async {
        final matcherGate = Completer<DiscoverTextMatcher>();
        final tagCache = _GatedComicTagCache()
          ..gate = Completer<Map<int, ComicTagCacheEntry>>();
        var matcherStarted = false;

        final coordinator = FeedPersonalizationCoordinator(
          observeCreators: (_) async {},
          discoverFeedExclusionsEnabledReader: () => true,
          loadSourceRules: (source) async => source == DiscoverSource.updates
              ? DiscoverRuleSet(const <DiscoverRule>[
                  DiscoverRule(
                    id: 'r_tag',
                    kind: DiscoverRuleKind.exclude,
                    target: DiscoverRuleTarget.tag,
                    keyword: 'forbidden-tag',
                  ),
                ])
              : DiscoverRuleSet.empty,
          loadBridgedPreferences: () async => BridgedRecommendPreferences.empty,
          ensureMatcherLoaded: () {
            matcherStarted = true;
            return matcherGate.future;
          },
          metadataIndex: DiscoverFilterMetadataIndex(),
          tagCache: tagCache,
          hostReader: () => _testOrigin,
          accountScopeReader: () => 'scope-a',
        );

        final page = _homePage(<ComicSimple>[
          _comic(10, 'Visible work'),
          _comic(11, 'Tagged hidden work'),
        ]);

        final future = coordinator.personalizeHomePage(
          origin: _testOrigin,
          pageResult: page,
          isStillCurrent: () => true,
        );

        await Future<void>.delayed(Duration.zero);

        expect(matcherStarted, isTrue);
        expect(tagCache.lookupCalls, 1);

        tagCache.gate!.complete(<int, ComicTagCacheEntry>{
          11: ComicTagCacheEntry(
            tags: const <String>['forbidden-tag'],
            pageCount: 20,
            fetchedAtMs: 1,
          ),
        });
        matcherGate.complete(const DiscoverTextMatcher());

        final result = await future;
        final visibleIds = result.sections.single.items
            .map((item) => item.comic.id)
            .toList();
        expect(visibleIds, <int>[10]);
      },
    );

    test(
      'skips rule, matcher, and metadata loads when exclusions are disabled and aborts on stale scope',
      () async {
        var ruleCalls = 0;
        var matcherCalls = 0;
        final tagCache = _GatedComicTagCache();

        final disabledCoordinator = FeedPersonalizationCoordinator(
          observeCreators: (_) async {},
          discoverFeedExclusionsEnabledReader: () => false,
          loadSourceRules: (_) async {
            ruleCalls++;
            return DiscoverRuleSet.empty;
          },
          loadBridgedPreferences: () async => BridgedRecommendPreferences.empty,
          ensureMatcherLoaded: () async {
            matcherCalls++;
            return const DiscoverTextMatcher();
          },
          metadataIndex: DiscoverFilterMetadataIndex(),
          tagCache: tagCache,
          hostReader: () => _testOrigin,
          accountScopeReader: () => 'scope-a',
        );

        final page = _homePage(<ComicSimple>[_comic(1, 'Work 1')]);
        final disabledResult = await disabledCoordinator.personalizeHomePage(
          origin: _testOrigin,
          pageResult: page,
          isStillCurrent: () => true,
        );
        expect(identical(disabledResult, page), isTrue);
        expect(ruleCalls, 0);
        expect(matcherCalls, 0);
        expect(tagCache.lookupCalls, 0);

        // Stale scope during concurrent matcher + metadata load returns original page.
        var currentHost = _testOrigin;
        final matcherGate = Completer<DiscoverTextMatcher>();
        final staleTagCache = _GatedComicTagCache()
          ..gate = Completer<Map<int, ComicTagCacheEntry>>();
        final staleCoordinator = FeedPersonalizationCoordinator(
          observeCreators: (_) async {},
          discoverFeedExclusionsEnabledReader: () => true,
          loadSourceRules: (_) async => DiscoverRuleSet(const <DiscoverRule>[
            DiscoverRule(
              id: 'r_tag',
              kind: DiscoverRuleKind.exclude,
              target: DiscoverRuleTarget.tag,
              keyword: 'blocked',
            ),
          ]),
          loadBridgedPreferences: () async => BridgedRecommendPreferences.empty,
          ensureMatcherLoaded: () => matcherGate.future,
          metadataIndex: DiscoverFilterMetadataIndex(),
          tagCache: staleTagCache,
          hostReader: () => currentHost,
          accountScopeReader: () => 'scope-a',
        );

        final staleFuture = staleCoordinator.personalizeHomePage(
          origin: _testOrigin,
          pageResult: page,
          isStillCurrent: () => true,
        );
        await Future<void>.delayed(Duration.zero);
        currentHost = 'https://other-host.example.test';
        staleTagCache.gate!.complete(<int, ComicTagCacheEntry>{
          1: ComicTagCacheEntry(
            tags: const <String>['blocked'],
            fetchedAtMs: 1,
          ),
        });
        matcherGate.complete(const DiscoverTextMatcher());

        final staleResult = await staleFuture;
        expect(identical(staleResult, page), isTrue);
      },
    );
  });

  group('FeedExclusionController parallelization', () {
    test(
      'preparePage loads all sources + bridged prefs concurrently with error isolation, then overlaps matcher + metadata',
      () async {
        final recommendController = await _createEnabledController();
        final sourceGates = <DiscoverSource, Completer<DiscoverRuleSet>>{
          for (final source in DiscoverSource.values)
            source: Completer<DiscoverRuleSet>(),
        };
        final bridgedGate = Completer<BridgedRecommendPreferences>();
        final matcherGate = Completer<DiscoverTextMatcher>();
        final tagCache = _GatedComicTagCache()
          ..gate = Completer<Map<int, ComicTagCacheEntry>>();

        final startedSources = <DiscoverSource>{};
        var bridgedStarted = false;
        var matcherStarted = false;

        final controller = FeedExclusionController(
          source: DiscoverSource.updates,
          sources: DiscoverSource.values,
          recommendController: recommendController,
          metadataIndex: DiscoverFilterMetadataIndex(),
          tagCache: tagCache,
          discoverFeedExclusionsEnabledReader: () => true,
          loadSourceRules: (source) {
            startedSources.add(source);
            return sourceGates[source]!.future;
          },
          loadBridgedPreferences: () {
            bridgedStarted = true;
            return bridgedGate.future;
          },
          ensureMatcherLoaded: () {
            matcherStarted = true;
            return matcherGate.future;
          },
        );
        addTearDown(controller.dispose);

        final comics = <ComicSimple>[
          _comic(1, 'Keep'),
          _comic(2, 'Hide by tag'),
        ];
        final prepareFuture = controller.preparePage(
          origin: _testOrigin,
          scopeKey: 'updates',
          comics: comics,
        );

        await Future<void>.delayed(Duration.zero);

        // Phase 1: all sources and bridged preferences started concurrently.
        expect(startedSources, equals(DiscoverSource.values.toSet()));
        expect(bridgedStarted, isTrue);
        expect(matcherStarted, isFalse);
        expect(tagCache.lookupCalls, 0);

        // Fail first source; second source provides a tag exclusion rule.
        sourceGates[DiscoverSource.values.first]!.completeError(
          StateError('source read error'),
        );
        for (var i = 1; i < DiscoverSource.values.length; i++) {
          final source = DiscoverSource.values[i];
          sourceGates[source]!.complete(
            i == 1
                ? DiscoverRuleSet(const <DiscoverRule>[
                    DiscoverRule(
                      id: 'r_tag',
                      kind: DiscoverRuleKind.exclude,
                      target: DiscoverRuleTarget.tag,
                      keyword: 'secret-bad',
                    ),
                  ])
                : DiscoverRuleSet.empty,
          );
        }
        bridgedGate.complete(BridgedRecommendPreferences.empty);

        await Future<void>.delayed(Duration.zero);

        // Phase 2: matcher and metadata hydration started concurrently.
        expect(matcherStarted, isTrue);
        expect(tagCache.lookupCalls, 1);

        tagCache.gate!.complete(<int, ComicTagCacheEntry>{
          2: ComicTagCacheEntry(
            tags: const <String>['secret-bad'],
            fetchedAtMs: 1,
          ),
        });
        matcherGate.complete(const DiscoverTextMatcher());

        await prepareFuture;

        controller.syncLoadedItems('updates', comics, origin: _testOrigin);
        expect(controller.hiddenCountFor('updates'), 1);
        final filter = controller.itemFilterFor('updates')!;
        expect(filter(comics[0]), isTrue);
        expect(filter(comics[1]), isFalse);
      },
    );

    test(
      'refreshExclusions overlaps matcher loading and scoped metadata hydration concurrently',
      () async {
        final recommendController = await _createEnabledController();
        final matcherGate = Completer<DiscoverTextMatcher>();
        final tagCache = _GatedComicTagCache()
          ..gate = Completer<Map<int, ComicTagCacheEntry>>();
        var matcherStarted = false;

        final controller = FeedExclusionController(
          source: DiscoverSource.updates,
          recommendController: recommendController,
          metadataIndex: DiscoverFilterMetadataIndex(),
          tagCache: tagCache,
          discoverFeedExclusionsEnabledReader: () => true,
          loadSourceRules: (_) async => DiscoverRuleSet(const <DiscoverRule>[
            DiscoverRule(
              id: 'r_tag',
              kind: DiscoverRuleKind.exclude,
              target: DiscoverRuleTarget.tag,
              keyword: 'bad-refresh-tag',
            ),
          ]),
          loadBridgedPreferences: () async => BridgedRecommendPreferences.empty,
          ensureMatcherLoaded: () {
            matcherStarted = true;
            return matcherGate.future;
          },
        );
        addTearDown(controller.dispose);

        final comics = <ComicSimple>[_comic(10, 'Good'), _comic(11, 'Bad')];
        controller.syncLoadedItems('updates', comics, origin: _testOrigin);

        final refreshFuture = controller.refreshExclusions();
        await Future<void>.delayed(Duration.zero);

        expect(matcherStarted, isTrue);
        expect(tagCache.lookupCalls, 1);

        tagCache.gate!.complete(<int, ComicTagCacheEntry>{
          11: ComicTagCacheEntry(
            tags: const <String>['bad-refresh-tag'],
            fetchedAtMs: 1,
          ),
        });
        matcherGate.complete(const DiscoverTextMatcher());

        await refreshFuture;
        expect(controller.hiddenCountFor('updates'), 1);
      },
    );
  });

  group('loadDiscoverFilterMetadata parallelization & error isolation', () {
    test(
      'starts readHistory and lookupEntryBatchAsync concurrently in the same event-loop turn',
      () async {
        final historyGate = Completer<Map<int, DiscoverReadingEvidence>>();
        final tagCache = _GatedComicTagCache()
          ..gate = Completer<Map<int, ComicTagCacheEntry>>();
        var historyStarted = false;

        final item = _loadedItem(42, 'Completed Work');
        final future = loadDiscoverFilterMetadata(
          enabled: true,
          origin: _testOrigin,
          items: <DiscoverLoadedItem>[item],
          rules: DiscoverRuleSet(const <DiscoverRule>[
            DiscoverRule(
              id: 'r_completed',
              kind: DiscoverRuleKind.exclude,
              target: DiscoverRuleTarget.completed,
              keyword: 'completed',
            ),
          ]),
          index: DiscoverFilterMetadataIndex(),
          readHistory: (origin, ids) {
            historyStarted = true;
            return historyGate.future;
          },
          tagCache: tagCache,
        );

        // Both must be started synchronously in the same event-loop turn.
        expect(historyStarted, isTrue);
        expect(tagCache.lookupCalls, 1);

        historyGate.complete(<int, DiscoverReadingEvidence>{
          42: const DiscoverReadingEvidence(9, title: 'Completed Work'),
        });
        tagCache.gate!.complete(<int, ComicTagCacheEntry>{
          42: ComicTagCacheEntry(
            tags: const <String>['cached-tag'],
            pageCount: 10,
            fetchedAtMs: 1,
          ),
        });

        final metadata = await future;
        expect(metadata[item.stableKey]?.completed, isTrue);
        expect(metadata[item.stableKey]?.tags, <String>['cached-tag']);
        expect(metadata[item.stableKey]?.totalPages, 10);
      },
    );

    test(
      'isolates errors independently when readHistory or lookupEntryBatchAsync fails',
      () async {
        final item = _loadedItem(7, 'Partial Failure Work');
        final rules = DiscoverRuleSet(const <DiscoverRule>[
          DiscoverRule(
            id: 'r_completed',
            kind: DiscoverRuleKind.exclude,
            target: DiscoverRuleTarget.completed,
            keyword: 'completed',
          ),
        ]);

        // Case 1: readHistory throws, tag cache succeeds.
        final okTagCache = _GatedComicTagCache()
          ..gate = (Completer<Map<int, ComicTagCacheEntry>>()
            ..complete(<int, ComicTagCacheEntry>{
              7: ComicTagCacheEntry(
                tags: const <String>['kept-tag'],
                pageCount: 12,
                fetchedAtMs: 1,
              ),
            }));
        final res1 = await loadDiscoverFilterMetadata(
          enabled: true,
          origin: _testOrigin,
          items: <DiscoverLoadedItem>[item],
          rules: rules,
          index: DiscoverFilterMetadataIndex(),
          readHistory: (_, _) async => throw StateError('history db error'),
          tagCache: okTagCache,
        );
        expect(res1[item.stableKey]?.completed, isNull);
        expect(res1[item.stableKey]?.tags, <String>['kept-tag']);
        expect(res1[item.stableKey]?.totalPages, 12);

        // Case 2: tag cache throws, readHistory succeeds.
        final failingTagCache = _GatedComicTagCache()
          ..gate = (Completer<Map<int, ComicTagCacheEntry>>()
            ..completeError(StateError('tag cache error')));
        final res2 = await loadDiscoverFilterMetadata(
          enabled: true,
          origin: _testOrigin,
          items: <DiscoverLoadedItem>[item],
          rules: rules,
          index: DiscoverFilterMetadataIndex(),
          readHistory: (_, _) async => <int, DiscoverReadingEvidence>{
            7: const DiscoverReadingEvidence(
              11,
              totalPages: 12,
              title: 'Partial Failure Work',
            ),
          },
          tagCache: failingTagCache,
        );
        expect(res2[item.stableKey]?.completed, isTrue);
        expect(res2[item.stableKey]?.tags, isEmpty);
      },
    );
  });

  group('DiscoverExclusionBridge.load parallelization', () {
    test(
      'fetches all DiscoverSource.values concurrently, preserves exact rule order, and degrades per-source errors',
      () async {
        final sourceGates = <DiscoverSource, Completer<DiscoverRuleSet>>{
          for (final source in DiscoverSource.values)
            source: Completer<DiscoverRuleSet>(),
        };
        final startedSources = <DiscoverSource>[];
        final matcherProvider = _CountingMatcherProvider();

        final bridge = DiscoverExclusionBridge(
          ruleRepository: _GatedRuleRepository((source) {
            startedSources.add(source);
            return sourceGates[source]!.future;
          }),
          discoverEnabledReader: () => true,
          ensureDiscoverEnabledLoaded: () async {},
          accountScopeReader: () => 'scope-1',
          originReader: () => _testOrigin,
          matcherProvider: matcherProvider,
          metadataIndex: DiscoverFilterMetadataIndex(),
        );

        final future = bridge.load();
        await Future<void>.delayed(Duration.zero);

        expect(startedSources, equals(DiscoverSource.values));
        expect(matcherProvider.ensureLoadedCalls, 0);

        // Complete in reverse order and fail the middle source (if >2) or second source.
        final sources = DiscoverSource.values;
        final failIndex = sources.length >= 3 ? 1 : -1;
        for (var i = sources.length - 1; i >= 0; i--) {
          final source = sources[i];
          if (i == failIndex) {
            sourceGates[source]!.completeError(StateError('corrupt source'));
          } else {
            sourceGates[source]!.complete(
              DiscoverRuleSet(<DiscoverRule>[
                DiscoverRule(
                  id: 'rule_${source.id}',
                  kind: DiscoverRuleKind.exclude,
                  target: DiscoverRuleTarget.title,
                  keyword: 'kw_${source.id}',
                ),
              ]),
            );
          }
        }

        final snapshot = await future;
        expect(snapshot.hasExclusions, isTrue);
        final expectedIds = <String>[
          for (var i = 0; i < sources.length; i++)
            if (i != failIndex) 'rule_${sources[i].id}',
        ];
        expect(
          snapshot.excludeRules.map((rule) => rule.id).toList(),
          equals(expectedIds),
        );
        expect(matcherProvider.ensureLoadedCalls, 1);
      },
    );

    test(
      'cancels cleanly without loading matcher when account scope changes mid-flight',
      () async {
        var currentScope = 'scope-1';
        final sourceGates = <DiscoverSource, Completer<DiscoverRuleSet>>{
          for (final source in DiscoverSource.values)
            source: Completer<DiscoverRuleSet>(),
        };
        final matcherProvider = _CountingMatcherProvider();

        final bridge = DiscoverExclusionBridge(
          ruleRepository: _GatedRuleRepository(
            (source) => sourceGates[source]!.future,
          ),
          discoverEnabledReader: () => true,
          ensureDiscoverEnabledLoaded: () async {},
          accountScopeReader: () => currentScope,
          originReader: () => _testOrigin,
          matcherProvider: matcherProvider,
          metadataIndex: DiscoverFilterMetadataIndex(),
        );

        final future = bridge.load();
        await Future<void>.delayed(Duration.zero);

        currentScope = 'scope-2';
        for (final source in DiscoverSource.values) {
          sourceGates[source]!.complete(
            DiscoverRuleSet(<DiscoverRule>[
              DiscoverRule(
                id: 'rule_${source.id}',
                kind: DiscoverRuleKind.exclude,
                target: DiscoverRuleTarget.title,
                keyword: 'kw_${source.id}',
              ),
            ]),
          );
        }

        final snapshot = await future;
        expect(snapshot.isEmpty, isTrue);
        expect(matcherProvider.ensureLoadedCalls, 0);
      },
    );
  });

  group('ReadingListStore.loadSavedWorkIds parallelization', () {
    test(
      'overlaps _readEntries and _readMetaSafe concurrently and isolates meta failures',
      () async {
        final entriesGate = Completer<String?>();
        final metaGate = Completer<String?>();
        final startedKeys = <String>[];

        final store = ReadingListStore(
          read: (key) {
            startedKeys.add(key);
            if (key == ReadingListStore.storageKey) {
              return entriesGate.future;
            }
            if (key == ReadingListStore.metaStorageKey) {
              return metaGate.future;
            }
            return Future<String?>.value(null);
          },
          write: (_, _) async {},
        );

        final future = store.loadSavedWorkIds(sourceHost: _testOrigin);
        await Future<void>.delayed(Duration.zero);

        expect(
          startedKeys,
          containsAll(<String>[
            ReadingListStore.storageKey,
            ReadingListStore.metaStorageKey,
          ]),
        );

        final encodedWorks = encodeReadingList(const <SharedWork>[
          SharedWork(id: 101, title: 'Work 101'),
          SharedWork(id: 102, title: 'Work 102'),
        ]);
        entriesGate.complete(
          jsonEncode(<String, Object>{
            'v': 1,
            'lists': <Map<String, String>>[
              <String, String>{
                'id': 'rl_1',
                'name': 'Saved',
                'works': encodedWorks,
              },
            ],
          }),
        );
        metaGate.complete(
          jsonEncode(<String, Object>{
            'v': 1,
            'lists': <String, Object>{
              'rl_1': <String, Object>{
                'works': <String, Object>{
                  '101': <String, Object>{'h': _testOrigin},
                  '102': <String, Object>{'h': 'https://other.example.test'},
                },
              },
            },
          }),
        );

        final snapshot = await future;
        expect(snapshot.ids, equals(<int>{101}));
        expect(snapshot.warning, isNull);
      },
    );

    test(
      'propagates primary FormatException and degrades safely on meta read error',
      () async {
        final encodedWorks = encodeReadingList(const <SharedWork>[
          SharedWork(id: 201, title: 'Work 201'),
        ]);
        final validPrimary = jsonEncode(<String, Object>{
          'v': 1,
          'lists': <Map<String, String>>[
            <String, String>{
              'id': 'rl_1',
              'name': 'Saved',
              'works': encodedWorks,
            },
          ],
        });

        final metaFailingStore = ReadingListStore(
          read: (key) async {
            if (key == ReadingListStore.storageKey) return validPrimary;
            throw StateError('meta read failed');
          },
          write: (_, _) async {},
        );
        final degraded = await metaFailingStore.loadSavedWorkIds();
        expect(degraded.ids, equals(<int>{201}));
        expect(degraded.warning, isNotNull);

        final corruptPrimaryStore = ReadingListStore(
          read: (key) async {
            if (key == ReadingListStore.storageKey) return '{corrupt';
            return null;
          },
          write: (_, _) async {},
        );
        await expectLater(
          corruptPrimaryStore.loadSavedWorkIds(),
          throwsA(isA<FormatException>()),
        );
      },
    );
  });

  group('RecommendDiscoveryScreen batch pre-flight parallelization', () {
    setUp(() {
      HttpOverrides.global = _RejectHttpOverrides();
      host_config.host = _testOrigin;
      configureDiscoverAccessForTest(initialEnabled: true, markLoaded: true);
    });

    tearDown(() {
      HttpOverrides.global = null;
      resetDiscoverAccessForTest();
    });

    testWidgets(
      'starts _loadSavedListIds and _loadDiscoverExclusions concurrently in _executeBatch',
      (WidgetTester tester) async {
        final controller = await _createEnabledController();

        Completer<String?>? readingListGate;
        Completer<DiscoverRuleSet>? bridgeGate;
        var readingListGatedStarted = false;
        var bridgeGatedStarted = false;
        var tagFetchCount = 0;

        final readingListStore = ReadingListStore(
          read: (key) {
            if (key == ReadingListStore.storageKey && readingListGate != null) {
              readingListGatedStarted = true;
              return readingListGate.future;
            }
            return Future<String?>.value(null);
          },
          write: (_, _) async {},
        );

        final bridge = DiscoverExclusionBridge(
          ruleRepository: _GatedRuleRepository((source) {
            if (source == DiscoverSource.updates && bridgeGate != null) {
              bridgeGatedStarted = true;
              return bridgeGate.future;
            }
            return Future<DiscoverRuleSet>.value(DiscoverRuleSet.empty);
          }),
          discoverEnabledReader: () => true,
          ensureDiscoverEnabledLoaded: () async {},
          accountScopeReader: () => 'scope-ui',
          originReader: () => _testOrigin,
          matcherProvider: _CountingMatcherProvider(),
          metadataIndex: DiscoverFilterMetadataIndex(),
        );

        final modeStore = DiscoveryModePreferenceStore(
          kv: _MemoryRecommendKv(),
        );
        await modeStore.save(false);

        await tester.pumpWidget(
          MaterialApp(
            home: RecommendDiscoveryScreen(
              controller: controller,
              currentSiteOriginForTest: () => _testOrigin,
              stateStoreForTest: DiscoveryStateStore(kv: _MemoryRecommendKv()),
              modePreferenceStoreForTest: modeStore,
              readingListStoreForTest: readingListStore,
              discoverExclusionBridgeForTest: bridge,
              discoverMetadataIndexForTest: DiscoverFilterMetadataIndex(),
              accountScopeForTest: () => 'scope-ui',
              autoFirstStageEnrichForTest: false,
              tagPageLoaderForTest: (tag, page) async {
                tagFetchCount++;
                return FetchComicResult(
                  comics: <ComicSimple>[_comic(501, 'Discovered Comic')],
                  currentPage: page,
                  maxPage: 1,
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Arm both gates before triggering _executeBatch via the search button.
        readingListGate = Completer<String?>();
        bridgeGate = Completer<DiscoverRuleSet>();

        final searchButton = find.byKey(discoverySearchButtonKey);
        expect(searchButton, findsOneWidget);
        await tester.tap(searchButton);
        await tester.pump();

        // Both pre-flight loads must be in-flight concurrently before either completes.
        expect(readingListGatedStarted, isTrue);
        expect(bridgeGatedStarted, isTrue);
        expect(tagFetchCount, 0);

        readingListGate.complete(null);
        bridgeGate.complete(DiscoverRuleSet.empty);
        await tester.pumpAndSettle();

        expect(tagFetchCount, greaterThan(0));
      },
    );

    testWidgets(
      'starts _loadSavedListIds and _loadDiscoverExclusions concurrently in _loadWide',
      (WidgetTester tester) async {
        final controller = await _createEnabledController();

        Completer<String?>? readingListGate;
        Completer<DiscoverRuleSet>? bridgeGate;
        var readingListGatedStarted = false;
        var bridgeGatedStarted = false;
        var tagFetchCount = 0;

        final readingListStore = ReadingListStore(
          read: (key) {
            if (key == ReadingListStore.storageKey && readingListGate != null) {
              readingListGatedStarted = true;
              return readingListGate.future;
            }
            return Future<String?>.value(null);
          },
          write: (_, _) async {},
        );

        final bridge = DiscoverExclusionBridge(
          ruleRepository: _GatedRuleRepository((source) {
            if (source == DiscoverSource.updates && bridgeGate != null) {
              bridgeGatedStarted = true;
              return bridgeGate.future;
            }
            return Future<DiscoverRuleSet>.value(DiscoverRuleSet.empty);
          }),
          discoverEnabledReader: () => true,
          ensureDiscoverEnabledLoaded: () async {},
          accountScopeReader: () => 'scope-ui-wide',
          originReader: () => _testOrigin,
          matcherProvider: _CountingMatcherProvider(),
          metadataIndex: DiscoverFilterMetadataIndex(),
        );

        final modeStore = DiscoveryModePreferenceStore(
          kv: _MemoryRecommendKv(),
        );
        await modeStore.save(true);

        await tester.pumpWidget(
          MaterialApp(
            home: RecommendDiscoveryScreen(
              controller: controller,
              currentSiteOriginForTest: () => _testOrigin,
              stateStoreForTest: DiscoveryStateStore(kv: _MemoryRecommendKv()),
              modePreferenceStoreForTest: modeStore,
              readingListStoreForTest: readingListStore,
              discoverExclusionBridgeForTest: bridge,
              discoverMetadataIndexForTest: DiscoverFilterMetadataIndex(),
              accountScopeForTest: () => 'scope-ui-wide',
              autoFirstStageEnrichForTest: false,
              tagPageLoaderForTest: (tag, page) async {
                tagFetchCount++;
                return FetchComicResult(
                  comics: <ComicSimple>[_comic(601, 'Wide Discovered Comic')],
                  currentPage: page,
                  maxPage: 1,
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        readingListGate = Completer<String?>();
        bridgeGate = Completer<DiscoverRuleSet>();

        final wideSearchButton = find.byKey(wideDiscoverySearchButtonKey);
        expect(wideSearchButton, findsOneWidget);
        await tester.tap(wideSearchButton);
        await tester.pump();

        expect(readingListGatedStarted, isTrue);
        expect(bridgeGatedStarted, isTrue);
        expect(tagFetchCount, 0);

        readingListGate.complete(null);
        bridgeGate.complete(DiscoverRuleSet.empty);
        await tester.pumpAndSettle();

        expect(tagFetchCount, greaterThan(0));
      },
    );
  });
}
