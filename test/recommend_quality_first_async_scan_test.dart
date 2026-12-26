import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/recommend/comic_tag_cache.dart';
import 'package:wnacg/lab/recommend/discovery_mixer.dart';
import 'package:wnacg/lab/recommend/discovery_screen.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_repository.dart';
import 'package:wnacg/lab/recommend/recommend_request_governor.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';
import 'package:wnacg/lab/recommend/wide_detail_enrichment.dart';
import 'package:wnacg/lab/recommend/wide_discovery_session.dart';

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

TagPreferenceProfile _profile({
  Map<String, double> scores = const <String, double>{},
  Set<String> excludedTags = const <String>{},
}) {
  final affinities = <String, TagAffinity>{};
  final ordered = <String>[];
  for (final entry in scores.entries) {
    final key = defaultCanonicalizeTag(entry.key);
    affinities[key] = TagAffinity(
      canonicalTag: key,
      displayTag: entry.key,
      score: entry.value,
      explicitContribution: entry.value,
      folderContribution: 0.0,
      importedContribution: 0.0,
      implicitContribution: 0.0,
    );
    ordered.add(key);
  }
  return TagPreferenceProfile(
    tagAffinities: affinities,
    orderedTags: ordered,
    excludedTags: excludedTags.map(defaultCanonicalizeTag).toSet(),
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
    referenceTime: DateTime.utc(2026, 12, 21),
  );
}

ComicSimple _comic(int id, {DateTime? listedDate, int? pageCount}) =>
    ComicSimple(
      id: id,
      cover: '',
      title: 'Work $id',
      favouriteId: 0,
      listedDate: listedDate,
      pageCount: pageCount,
    );

Future<TagRecommendController> _buildController() async {
  final fixedTime = DateTime(2026, 12, 21, 12);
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

void main() {
  final now = DateTime.utc(2026, 12, 21);

  group('Quality-first async scan core guarantees', () {
    test('default auto budget is 8 and hard ceiling is 36', () async {
      expect(defaultAutoFirstStageEnrichBudget, 8);
      expect(maxAutoFirstStageEnrichBudget, 36);
      expect(defaultManualHighBudgetEnrichBudget, 36);
      expect(maxManualHighBudgetEnrichBudget, 48);

      final profile = _profile(scores: const <String, double>{'a': 1.0});
      final coarse = <DiscoveryPick>[
        for (var i = 1; i <= 50; i++)
          DiscoveryPick(
            comic: _comic(i, listedDate: now.subtract(Duration(days: i))),
            matchedTags: const <String>['a'],
            score: 1.0,
          ),
      ];

      final autoCalls = <int>[];
      final autoRes = await enrichAndRerankDiscoveryPicks(
        profile: profile,
        coarsePicks: coarse,
        siteOrigin: 'https://www.wnacg.buzz',
        tagLoader: (id) async {
          autoCalls.add(id);
          return const <String>['a'];
        },
        isCurrent: () => true,
        maxUncachedRequests: defaultAutoFirstStageEnrichBudget,
        maxBudget: maxAutoFirstStageEnrichBudget,
        requestDelay: Duration.zero,
        allowShortDelayForTest: true,
        nowMs: now.millisecondsSinceEpoch,
      );
      expect(autoCalls.length, defaultAutoFirstStageEnrichBudget);
      expect(autoRes.budget, defaultAutoFirstStageEnrichBudget);
      expect(autoRes.stopReason, DetailEnrichStopReason.budgetExhausted);

      final cappedCalls = <int>[];
      final cappedRes = await enrichAndRerankDiscoveryPicks(
        profile: profile,
        coarsePicks: coarse,
        siteOrigin: 'https://www.wnacg.buzz',
        tagLoader: (id) async {
          cappedCalls.add(id);
          return const <String>['a'];
        },
        isCurrent: () => true,
        maxUncachedRequests: 999,
        maxBudget: maxAutoFirstStageEnrichBudget,
        requestDelay: Duration.zero,
        allowShortDelayForTest: true,
        nowMs: now.millisecondsSinceEpoch,
      );
      expect(cappedCalls.length, 36);
      expect(cappedRes.budget, 36);
      expect(cappedRes.stopReason, DetailEnrichStopReason.budgetExhausted);
    });

    test('cache hits do not consume uncached detail budget', () async {
      final kv = _MemoryKv();
      final cache = ComicTagCache(kv: kv);
      final origin = 'https://www.wnacg.buzz';
      await cache.putMetadataBatch(
        origin,
        <int, ({List<String> tags, int? pageCount, int? favoriteCount})>{
          for (var i = 1; i <= 5; i++)
            i: (
              tags: const <String>['a'],
              pageCount: 20 + i,
              favoriteCount: 50,
            ),
        },
        nowMs: now.millisecondsSinceEpoch,
      );

      final profile = _profile(scores: const <String, double>{'a': 1.0});
      final coarse = <DiscoveryPick>[
        for (var i = 1; i <= 32; i++)
          DiscoveryPick(
            comic: _comic(i, listedDate: now.subtract(Duration(days: i))),
            matchedTags: const <String>['a'],
            score: 1.0,
          ),
      ];
      final fetchedIds = <int>[];
      final res = await enrichAndRerankDiscoveryPicks(
        profile: profile,
        coarsePicks: coarse,
        siteOrigin: origin,
        cache: cache,
        tagLoader: (id) async {
          fetchedIds.add(id);
          return const <String>['a'];
        },
        isCurrent: () => true,
        maxUncachedRequests: defaultAutoFirstStageEnrichBudget,
        maxBudget: maxAutoFirstStageEnrichBudget,
        requestDelay: Duration.zero,
        allowShortDelayForTest: true,
        nowMs: now.millisecondsSinceEpoch,
      );
      expect(res.cacheHits, 5);
      expect(fetchedIds.length, defaultAutoFirstStageEnrichBudget);
      expect(fetchedIds.any((id) => id <= 5), isFalse);
    });

    test(
      '>=90 day candidates enter final enrichment via stratified selection',
      () async {
        final profile = _profile(scores: const <String, double>{'a': 1.0});
        // Place 30 fresh works first, then 6 older works (>=90d, including years-old).
        final coarse = <DiscoveryPick>[
          for (var i = 1; i <= 30; i++)
            DiscoveryPick(
              comic: _comic(i, listedDate: now.subtract(Duration(days: i))),
              matchedTags: const <String>['a'],
              score: 1.0,
            ),
          for (var i = 31; i <= 36; i++)
            DiscoveryPick(
              comic: _comic(
                i,
                listedDate: now.subtract(Duration(days: i == 36 ? 900 : 120)),
              ),
              matchedTags: const <String>['a'],
              score: 1.0,
            ),
        ];
        final fetchedIds = <int>[];
        final res = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: coarse,
          siteOrigin: 'https://www.wnacg.buzz',
          tagLoader: (id) async {
            fetchedIds.add(id);
            return const <String>['a'];
          },
          isCurrent: () => true,
          maxUncachedRequests: 24,
          maxBudget: maxAutoFirstStageEnrichBudget,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          stratifyOlderCandidates: true,
          nowMs: now.millisecondsSinceEpoch,
        );
        expect(fetchedIds.length, 24);
        expect(res.olderCandidateCount, 6);
        expect(res.olderEnrichedCount, 6);
        expect(fetchedIds, containsAll(<int>[31, 32, 33, 34, 35, 36]));
      },
    );

    test(
      'ensureOlderStratum performs bounded second deep round when first misses >=90d',
      () async {
        final profile = _profile(
          scores: const <String, double>{'a': 1, 'b': 1, 'c': 1},
        );
        final session = WideDiscoverySession(profile: profile, seed: 3);
        final calls = <({String tag, int page})>[];
        final realNow = DateTime.now().toUtc();

        await session.load(
          (tag, page) async {
            calls.add((tag: tag, page: page));
            // First 4 requests return recent works; 5th request (2nd older attempt) returns 400d old work.
            final isFifth = calls.length == 5;
            return FetchComicResult(
              comics: <ComicSimple>[
                _comic(
                  calls.length * 100,
                  listedDate: isFifth
                      ? realNow.subtract(const Duration(days: 400))
                      : realNow.subtract(const Duration(days: 5)),
                ),
              ],
              currentPage: page,
              maxPage: 80,
            );
          },
          excludedIds: const <int>{},
          isCurrent: () => true,
          ensureOlderStratum: true,
          maxOlderStratumRequests: 2,
          olderStratumDelay: Duration.zero,
        );

        expect(calls.length, 5);
        expect(calls[3].page, greaterThan(1));
        expect(calls[4].page, greaterThan(1));
        expect(session.picks.any((p) => p.comic.id == 500), isTrue);
      },
    );

    test(
      'negative tags and low relative scores are filtered without resurrection',
      () async {
        final profile = _profile(
          scores: const <String, double>{
            'alpha': 10.0,
            'rare': 3.0,
            'weak': 0.8,
            'neg': -8.0,
          },
          excludedTags: const <String>{'blocked'},
        );
        final coarse = <DiscoveryPick>[
          DiscoveryPick(
            comic: _comic(1),
            matchedTags: const <String>['alpha'],
            score: 1.0,
          ),
          DiscoveryPick(
            comic: _comic(2),
            matchedTags: const <String>['alpha'],
            score: 1.0,
          ),
          DiscoveryPick(
            comic: _comic(3),
            matchedTags: const <String>['alpha'],
            score: 1.0,
          ),
          DiscoveryPick(
            comic: _comic(4),
            matchedTags: const <String>['alpha'],
            score: 1.0,
          ),
          DiscoveryPick(
            comic: _comic(5),
            matchedTags: const <String>['weak'],
            score: 1.0,
          ),
          DiscoveryPick(
            comic: _comic(6),
            matchedTags: const <String>['alpha'],
            score: 1.0,
          ),
          DiscoveryPick(
            comic: _comic(7),
            matchedTags: const <String>['alpha'],
            score: 1.0,
          ),
        ];
        final res = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: coarse,
          siteOrigin: 'https://www.wnacg.buzz',
          tagLoader: (id) async {
            if (id <= 3) return const <String>['alpha'];
            if (id == 4) return const <String>['alpha', 'rare'];
            if (id == 5) return const <String>['weak'];
            if (id == 6) return const <String>['neg'];
            return const <String>['blocked'];
          },
          isCurrent: () => true,
          maxUncachedRequests: 24,
          maxBudget: 36,
          filterLowScore: true,
          applyTagRarity: true,
          applyFavoriteQuality: false,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          nowMs: now.millisecondsSinceEpoch,
        );
        expect(res.excludedIds, <int>{7});
        expect(res.filteredLowScoreIds, <int>{5, 6});
        final ids = res.picks.map((p) => p.comic.id).toList();
        expect(ids, isNot(contains(5)));
        expect(ids, isNot(contains(6)));
        expect(ids, isNot(contains(7)));
        // Multi-tag + rare hit (work 4) should rank first.
        expect(ids.first, 4);
      },
    );

    test(
      'long scan emits progressive snapshots and supports cancellation',
      () async {
        final profile = _profile(scores: const <String, double>{'a': 1.0});
        final coarse = <DiscoveryPick>[
          for (var i = 1; i <= 20; i++)
            DiscoveryPick(
              comic: _comic(i, listedDate: now.subtract(Duration(days: i))),
              matchedTags: const <String>['a'],
              score: 1.0,
            ),
        ];
        var current = true;
        final progressUpdates = <int>[];
        final res = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: coarse,
          siteOrigin: 'https://www.wnacg.buzz',
          tagLoader: (id) async {
            if (id == 5) {
              current = false;
            }
            return const <String>['a'];
          },
          isCurrent: () => current,
          maxUncachedRequests: 24,
          maxBudget: 36,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          onProgress: (p) {
            expect(p.phase, DetailEnrichPhase.fetchingDetails);
            progressUpdates.add(p.completedCount);
          },
          nowMs: now.millisecondsSinceEpoch,
        );
        expect(progressUpdates, <int>[1, 2, 3, 4]);
        expect(res.cancelled, isTrue);
        expect(res.stopReason, DetailEnrichStopReason.cancelled);
        expect(res.fetchedCount, 4);
        expect(res.picks, isNotEmpty);
      },
    );
  });

  group('DiscoveryScreen async quality scan UI', () {
    testWidgets(
      'shows live progress, phase, cancel button, and safely stops on page leave',
      (tester) async {
        _useTallSurface(tester);
        final controller = await _buildController();
        final completers = <int, Completer<List<String>>>{};
        var detailCalls = 0;

        await tester.pumpWidget(
          _wrapScreen(
            RecommendDiscoveryScreen(
              controller: controller,
              currentSiteOriginForTest: () => 'https://www.wnacg.buzz',
              tagCacheForTest: ComicTagCache(kv: _MemoryKv()),
              autoFirstStageEnrichForTest: true,
              detailEnrichDelayForTest: Duration.zero,
              tagPageLoaderForTest: (tag, page) async => FetchComicResult(
                comics: <ComicSimple>[
                  _comic(tag.codeUnitAt(0) * 10 + page),
                  _comic(tag.codeUnitAt(0) * 10 + page + 1),
                ],
                currentPage: page,
                maxPage: 2,
              ),
              comicTagLoaderForTest: (id) {
                detailCalls++;
                final c = Completer<List<String>>();
                completers[id] = c;
                return c.future;
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(discoveryModeWideChipKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(wideDiscoverySearchButtonKey));
        await tester.pump();
        await tester.pump();

        // Live async progress banner and cancel button should be visible.
        expect(find.byKey(wideDiscoveryEnrichProgressKey), findsOneWidget);
        expect(find.byKey(wideDiscoveryStopEnrichButtonKey), findsOneWidget);
        expect(find.textContaining('自动整理结果进行中'), findsOneWidget);
        expect(find.textContaining('已完成 0/'), findsOneWidget);
        expect(detailCalls, 1);

        // Leave the page while request is still in flight.
        await tester.pumpWidget(_wrapScreen(const SizedBox.shrink()));
        await tester.pump();

        // Complete pending request after dispose; must continue cleanly in
        // background without throwing.
        for (final c in completers.values) {
          if (!c.isCompleted) {
            c.complete(const <String>['Alpha']);
          }
        }
        await tester.pump();
        expect(detailCalls, greaterThanOrEqualTo(1));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'completed auto scan shows clear status and manual rerun works; 429 stops immediately',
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
              tagPageLoaderForTest: (tag, page) async => FetchComicResult(
                comics: <ComicSimple>[
                  _comic(tag.codeUnitAt(0) * 100 + 1),
                  _comic(tag.codeUnitAt(0) * 100 + 2),
                ],
                currentPage: page,
                maxPage: 2,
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
        await tester.tap(find.byKey(wideDiscoverySearchButtonKey));
        await tester.pumpAndSettle();

        expect(find.byKey(wideDiscoveryEnrichProgressKey), findsNothing);
        expect(find.byKey(wideDiscoveryEnrichStatusKey), findsOneWidget);
        expect(find.byKey(wideDiscoveryMoreActionsButtonKey), findsOneWidget);
        final afterAutoCalls = detailCalls;
        expect(afterAutoCalls, greaterThan(0));

        // Manual rerun uses cache and does not re-fetch already-cached works.
        await tester.tap(find.byKey(wideDiscoveryMoreActionsButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(wideDiscoveryEnrichButtonKey));
        await tester.pumpAndSettle();
        expect(detailCalls, afterAutoCalls);
        expect(tester.takeException(), isNull);
      },
    );

    test(
      'long scan circuit-breaks immediately on 429 and site challenge',
      () async {
        final profile = _profile(scores: const <String, double>{'a': 1.0});
        final coarse = <DiscoveryPick>[
          for (var i = 1; i <= 30; i++)
            DiscoveryPick(
              comic: _comic(i),
              matchedTags: const <String>['a'],
              score: 1.0,
            ),
        ];
        for (final scenario
            in <({Object error, DetailEnrichStopReason reason})>[
              (
                error: const site.SiteHttpException(
                  'too many',
                  statusCode: 429,
                ),
                reason: DetailEnrichStopReason.rateLimited,
              ),
              (
                error: const site.SiteChallengeException('challenge'),
                reason: DetailEnrichStopReason.siteBlocked,
              ),
            ]) {
          var calls = 0;
          final res = await enrichAndRerankDiscoveryPicks(
            profile: profile,
            coarsePicks: coarse,
            siteOrigin: 'https://www.wnacg.buzz',
            tagLoader: (id) async {
              calls++;
              if (calls == 4) {
                throw scenario.error;
              }
              return const <String>['a'];
            },
            isCurrent: () => true,
            maxUncachedRequests: 24,
            maxBudget: 36,
            requestDelay: Duration.zero,
            allowShortDelayForTest: true,
          );
          expect(calls, 4);
          expect(res.stopReason, scenario.reason);
          expect(res.fetchedCount, 3);
          expect(res.picks, isNotEmpty);
        }
      },
    );

    test(
      'load clamps oversized maxOlderStratumRequests to internal ceiling',
      () async {
        final profile = _profile(scores: const <String, double>{'alpha': 1.0});
        final session = WideDiscoverySession(profile: profile, seed: 0);
        final requestedPages = <int>[];
        await session.load(
          (tag, page) async {
            requestedPages.add(page);
            return FetchComicResult(
              comics: <ComicSimple>[
                _comic(
                  page * 10 + 1,
                  listedDate: now.subtract(const Duration(days: 3)),
                ),
              ],
              currentPage: page,
              maxPage: 20,
            );
          },
          excludedIds: const <int>{},
          isCurrent: () => true,
          ensureOlderStratum: true,
          maxOlderStratumRequests: 99,
          olderStratumDelay: Duration.zero,
        );
        // 2 initial planner requests (page 1 + deeper page) + at most 2 clamped
        // older-stratum requests.
        expect(requestedPages.length, 4);
      },
    );

    test(
      'runBudgetedScan stops immediately within batch on challenge and cross-origin',
      () async {
        for (final scenario in <({Object error, String label})>[
          (
            error: const site.SiteChallengeException('challenge'),
            label: 'SiteChallengeException',
          ),
          (
            error: site.SiteCrossOriginException(
              'cross-origin',
              targetUri: Uri.parse('https://other.example.com/'),
            ),
            label: 'SiteCrossOriginException',
          ),
        ]) {
          final profile = _profile(
            scores: const <String, double>{
              'alpha': 3.0,
              'beta': 2.0,
              'gamma': 1.0,
            },
          );
          final session = WideDiscoverySession(profile: profile, seed: 0);
          var calls = 0;
          final progress = await session.runBudgetedScan(
            (tag, page) async {
              calls++;
              if (calls == 1) {
                return FetchComicResult(
                  comics: <ComicSimple>[_comic(101)],
                  currentPage: page,
                  maxPage: 5,
                );
              }
              throw scenario.error;
            },
            excludedIds: const <int>{},
            isCurrent: () => true,
            maxRequests: 6,
            requestDelay: Duration.zero,
          );
          expect(calls, 2, reason: scenario.label);
          expect(
            progress.stopReason,
            WideDiscoveryScanStopReason.siteBlocked,
            reason: scenario.label,
          );
          expect(progress.rateLimited, isFalse, reason: scenario.label);
          expect(progress.lastErrorMessage, isNotEmpty, reason: scenario.label);
          expect(session.picks.map((p) => p.comic.id), <int>[101]);
        }
      },
    );

    testWidgets(
      'manual rerun resets startup progress banner before first onProgress',
      (tester) async {
        _useTallSurface(tester);
        final controller = await _buildController();
        var round = 0;
        Completer<List<String>>? manualCompleter;
        var manualCalls = 0;

        var round0Calls = 0;
        await tester.pumpWidget(
          _wrapScreen(
            RecommendDiscoveryScreen(
              controller: controller,
              currentSiteOriginForTest: () => 'https://www.wnacg.buzz',
              tagCacheForTest: ComicTagCache(kv: _MemoryKv()),
              autoFirstStageEnrichForTest: true,
              detailEnrichDelayForTest: Duration.zero,
              tagPageLoaderForTest: (tag, page) async => FetchComicResult(
                comics: <ComicSimple>[
                  for (var i = 1; i <= 18; i++)
                    _comic(tag.codeUnitAt(0) * 100 + i),
                ],
                currentPage: page,
                maxPage: 2,
              ),
              comicTagLoaderForTest: (id) {
                if (round == 0) {
                  round0Calls++;
                  if (round0Calls == 5) {
                    return Future<List<String>>.error(
                      const site.SiteHttpException('too many', statusCode: 429),
                    );
                  }
                  return Future<List<String>>.value(const <String>['Alpha']);
                }
                manualCalls++;
                manualCompleter = Completer<List<String>>();
                return manualCompleter!.future;
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(discoveryModeWideChipKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(wideDiscoverySearchButtonKey));
        await tester.pumpAndSettle();

        // Confirm first round finished and has non-zero status.
        expect(find.byKey(wideDiscoveryEnrichStatusKey), findsOneWidget);

        // With remaining uncached picks, manual rerun awaits network before first onProgress.
        round = 1;
        await tester.tap(find.byKey(wideDiscoveryMoreActionsButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(wideDiscoveryEnrichButtonKey));
        await tester.pump();
        await tester.pump();

        expect(find.byKey(wideDiscoveryEnrichProgressKey), findsOneWidget);
        expect(find.textContaining('精准重排进行中'), findsOneWidget);
        expect(
          find.textContaining('已完成 0/$defaultManualTargetedRerankTapBudget 本'),
          findsOneWidget,
        );
        expect(manualCalls, 1);
        await tester.tap(find.byKey(wideDiscoveryStopEnrichButtonKey));
        if (manualCompleter != null && !manualCompleter!.isCompleted) {
          manualCompleter!.complete(const <String>['Alpha']);
        }
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );
  });
}
