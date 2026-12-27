import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/cloud_sync/cloud_sync_store.dart';
import 'package:wnacg/backend/local_backup.dart';
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart' as storage;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/lab/discover/creator_watch.dart';
import 'package:wnacg/lab/discover/discover_matcher.dart';
import 'package:wnacg/lab/discover/discover_models.dart';
import 'package:wnacg/lab/discover/discover_store.dart';
import 'package:wnacg/lab/discover/recommend_preference_bridge.dart';
import 'package:wnacg/lab/recommend/comic_tag_cache.dart';
import 'package:wnacg/lab/recommend/discovery_mixer.dart';
import 'package:wnacg/lab/recommend/discovery_screen.dart';
import 'package:wnacg/lab/recommend/discovery_session.dart';
import 'package:wnacg/lab/recommend/discovery_session_controller.dart';
import 'package:wnacg/lab/recommend/discovery_state_store.dart';
import 'package:wnacg/lab/recommend/folder_analysis_task.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_repository.dart';
import 'package:wnacg/lab/recommend/recommend_request_governor.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';
import 'package:wnacg/lab/recommend/wide_discovery_plan.dart';
import 'package:wnacg/lab/recommend/wide_discovery_rank.dart';
import 'package:wnacg/lab/share/reading_list_store.dart';
import 'package:wnacg/lab/shelf/shelf_models.dart';

class _MemKv implements RecommendKvStore {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String> read(String key) async => values[key] ?? '';

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }
}

class _MemSessionStore implements account.AccountScopeSessionStore {
  final Map<String, String> cookies = <String, String>{};
  String? persistedScope;

  @override
  Future<String?> readCookie(String origin) async => cookies[origin];

  @override
  Future<void> writeCookie(String origin, String cookieHeader) async {
    cookies[origin] = cookieHeader;
  }

  @override
  Future<void> deleteCookie(String origin) async {
    cookies.remove(origin);
  }

  @override
  Future<String?> readAccountScope() async => persistedScope;

  @override
  Future<void> writeAccountScope(String scopeHash) async {
    persistedScope = scopeHash;
  }

  @override
  Future<void> deleteAccountScope() async {
    persistedScope = null;
  }
}

class _EmptyLocalSource implements RecommendLocalDataSource {
  final List<RecommendLocalWork> works;

  _EmptyLocalSource([this.works = const <RecommendLocalWork>[]]);

  @override
  Future<RecommendLocalDataset> loadTaggedLocalData({
    int historyLimit = defaultRecommendHistoryLimit,
  }) async => RecommendLocalDataset(
    taggedWorks: works,
    untaggedLocalCount: 0,
    taggedHistoryCount: works.length,
    untaggedHistoryCount: 0,
  );
}

class _DummyFolderSource implements OfficialFolderSource {
  @override
  bool get isLoggedIn => false;

  @override
  String get sessionScopeKey => 'guest';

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

class _FakeAccountOfficialFolderSource extends AccountOfficialFolderSource {
  final Future<List<FavoritesPartitionDto>> Function() onListFolders;
  final Future<FetchComicResult> Function(int folderId, int page) onFetchPage;
  final String? scopeHash;

  _FakeAccountOfficialFolderSource({
    required this.onListFolders,
    required this.onFetchPage,
    this.scopeHash,
  });

  @override
  bool get isLoggedIn => true;

  @override
  String get sessionScopeKey => 'session:${scopeHash ?? 'test'}';

  @override
  String? get verifiedFolderTagCheckpointScope => scopeHash;

  @override
  Future<List<FavoritesPartitionDto>> listFolders() => onListFolders();

  @override
  Future<FetchComicResult> fetchFolderPage(int folderId, int page) =>
      onFetchPage(folderId, page);
}

ComicSimple _comic(int id, {String? title}) =>
    ComicSimple(id: id, cover: '', title: title ?? 'Work $id', favouriteId: 0);

RecommendLocalWork _makeLocalWork({
  required int id,
  required String title,
  required List<String> tags,
}) {
  final history = ShelfHistoryRecord(
    comicId: id,
    title: title,
    cover: '',
    lastPage: 10,
    viewedAt: 1700000000000,
  );
  final marker = ShelfMarker(tags: tags, updatedAt: 1000);
  final cls = classifyShelfSignals(history: history, download: null);
  final shelfItem = ShelfItem(
    comicId: id,
    title: title,
    coverUrl: '',
    localCoverPath: '',
    hasLocalCover: false,
    history: history,
    download: null,
    marker: marker,
    readingState: cls.readingState,
    downloadState: cls.downloadState,
    classificationBasis: cls.basis,
  );
  return RecommendLocalWork(workId: id, shelfItem: shelfItem, tags: tags);
}

TagPreferenceProfile _buildProfile(
  Map<String, double> scores, {
  Set<String> excludedTags = const <String>{},
}) {
  final affinities = <String, TagAffinity>{};
  final ordered = <String>[];
  for (final entry in scores.entries) {
    final canon = defaultCanonicalizeTag(entry.key);
    affinities[canon] = TagAffinity(
      canonicalTag: canon,
      displayTag: entry.key,
      score: entry.value,
      explicitContribution: entry.value,
      folderContribution: 0,
      importedContribution: 0,
      implicitContribution: 0,
    );
    ordered.add(canon);
  }
  return TagPreferenceProfile(
    tagAffinities: affinities,
    orderedTags: ordered,
    excludedTags: excludedTags.map(defaultCanonicalizeTag).toSet(),
    resolvedWorkSources: const <int, TagSignalSource>{},
    channelStats: const TagChannelStats(
      explicitWorkCount: 1,
      folderWorkCount: 2,
      implicitWorkCount: 0,
      importedTagCount: 0,
      ignoredUntaggedWorkCount: 0,
      ignoredInvalidWorkCount: 0,
      ignoredFutureEventCount: 0,
      supersededFolderWorkCount: 0,
      supersededImplicitWorkCount: 0,
      explicitReliability: 1.0,
      folderReliability: 1.0,
      implicitReliability: 0.0,
    ),
    referenceTime: DateTime.utc(2026, 12, 22),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // ===========================================================================
  // Solution 1: Governor routing, 429 retry stop, circuit classification, rollback
  // ===========================================================================
  group('Solution 1: Governor routing & WideDiscoveryPlan rollback', () {
    test(
      'fetchDiscoveryTagBatch routes sequentially through governor and trips breaker on 429',
      () async {
        var nowMs = 10000;
        final slept = <Duration>[];
        final governor = RecommendRequestGovernor(
          minInterval: const Duration(milliseconds: 300),
          defaultCooldown: const Duration(seconds: 60),
          now: () => DateTime.fromMillisecondsSinceEpoch(nowMs),
          sleep: (d) async {
            slept.add(d);
            nowMs += d.inMilliseconds;
          },
        );
        const origin = 'https://mirror-a.example';
        var inFlight = 0;
        var maxConcurrent = 0;
        final order = <String>[];

        final outcomes = await fetchDiscoveryTagBatch(
          const <({String tag, int page})>[
            (tag: 'TagA', page: 1),
            (tag: 'TagB', page: 1),
            (tag: 'TagC', page: 1),
          ],
          (tag, page) async {
            inFlight++;
            if (inFlight > maxConcurrent) maxConcurrent = inFlight;
            order.add(tag);
            await Future<void>.delayed(Duration.zero);
            inFlight--;
            if (tag == 'TagB') {
              throw const site.SiteHttpException(
                'Too Many Requests',
                statusCode: 429,
                retryAfter: Duration(seconds: 30),
              );
            }
            return FetchComicResult(
              comics: <ComicSimple>[_comic(tag.hashCode & 0xfff)],
              currentPage: 1,
              maxPage: 1,
            );
          },
          governor: governor,
          origin: origin,
        );

        final results = <String, DiscoveryTagFetchOutcome>{
          for (final o in outcomes) o.tag: o,
        };
        expect(maxConcurrent, 1, reason: 'Must execute strictly sequentially');
        expect(order, <String>['TagA', 'TagB']);
        expect(outcomes, hasLength(2));
        expect(results['TagA']!.succeeded, isTrue);
        expect(results['TagB']!.succeeded, isFalse);
        expect(
          results['TagB']!.error,
          isA<RecommendGovernorCircuitOpenException>()
              .having((e) => e.isRateLimited, 'isRateLimited', isTrue)
              .having(
                (e) => e.retryAfter,
                'retryAfter',
                const Duration(seconds: 30),
              )
              .having((e) => e.cause, 'cause', isA<site.SiteHttpException>()),
        );
        expect(results.containsKey('TagC'), isFalse);
        expect(governor.isCircuitOpen(origin), isTrue);
        expect(slept, isNotEmpty);
      },
    );

    test(
      'fetchOfficialFolders and captureOfficialFolderBatch route through _requestGovernor',
      () async {
        host_config.host = 'https://mirror-a.example';
        var nowMs = 20000;
        final slept = <Duration>[];
        final governor = RecommendRequestGovernor(
          minInterval: const Duration(milliseconds: 300),
          defaultCooldown: const Duration(seconds: 60),
          now: () => DateTime.fromMillisecondsSinceEpoch(nowMs),
          sleep: (d) async {
            slept.add(d);
            nowMs += d.inMilliseconds;
          },
        );
        var listCalls = 0;
        final pageCalls = <int>[];
        final source = _FakeAccountOfficialFolderSource(
          scopeHash: 'a' * 64,
          onListFolders: () async {
            listCalls++;
            return const <FavoritesPartitionDto>[
              FavoritesPartitionDto(id: 7, name: 'Fave'),
            ];
          },
          onFetchPage: (folderId, page) async {
            pageCalls.add(page);
            return FetchComicResult(
              comics: <ComicSimple>[_comic(page * 10)],
              currentPage: page,
              maxPage: 2,
            );
          },
        );
        final kv = _MemKv();
        final controller = TagRecommendController(
          store: RecommendStore(kv: kv),
          localDataSource: _EmptyLocalSource(),
          folderSource: source,
          requestGovernor: governor,
        );
        await controller.setEnabled(true);

        final folders = await controller.fetchOfficialFolders();
        expect(folders.length, 1);
        expect(listCalls, 1);

        await controller.captureOfficialFolderBatch(
          folderId: 7,
          folderName: 'Fave',
          startPage: 1,
          appendToExisting: false,
          maxPages: 2,
        );
        expect(pageCalls, <int>[1, 2]);
        // listFolders + page 1 + page 2 = 3 governed calls => at least 2 pacing sleeps.
        expect(slept.length, greaterThanOrEqualTo(2));

        // Open circuit breaker blocks subsequent fetchOfficialFolders immediately.
        governor.recordError(
          'https://mirror-a.example',
          const site.SiteHttpException('429', statusCode: 429),
        );
        await expectLater(
          controller.fetchOfficialFolders(),
          throwsA(isA<RecommendGovernorCircuitOpenException>()),
        );
        expect(listCalls, 1);
      },
    );

    test(
      'folder analysis 429 stops retrying and circuit-open classifies as resumable network pause',
      () async {
        var nowMs = 30000;
        final governor = RecommendRequestGovernor(
          minInterval: const Duration(milliseconds: 300),
          defaultCooldown: const Duration(seconds: 45),
          now: () => DateTime.fromMillisecondsSinceEpoch(nowMs),
          sleep: (d) async => nowMs += d.inMilliseconds,
        );
        const origin = 'https://mirror-a.example';
        var attempts = 0;

        await expectLater(
          runWithFolderAnalysisRetry<String>(
            () => governor.run(
              origin: origin,
              action: () async {
                attempts++;
                throw const site.SiteHttpException(
                  'Too Many Requests',
                  statusCode: 429,
                  retryAfter: Duration(seconds: 45),
                );
              },
            ),
            isCancelled: () => false,
            shouldStopRetrying: () => governor.isCircuitOpen(origin),
            sleep: (_, _) async {},
          ),
          throwsA(
            isA<RecommendGovernorCircuitOpenException>()
                .having((e) => e.isRateLimited, 'isRateLimited', isTrue)
                .having(
                  (e) => e.retryAfter,
                  'retryAfter',
                  const Duration(seconds: 45),
                )
                .having((e) => e.cause, 'cause', isA<site.SiteHttpException>()),
          ),
        );
        expect(attempts, 1, reason: 'Must not retry 429 into open circuit');
        expect(governor.isCircuitOpen(origin), isTrue);

        final rateLimitClassified = classifyFolderAnalysisFailure(
          const RecommendGovernorCircuitOpenException(
            origin: origin,
            reason: RecommendCircuitTripReason.rateLimited,
            retryAfter: Duration(seconds: 45),
          ),
        );
        expect(rateLimitClassified.kind, FolderAnalysisFailureKind.network);
        expect(rateLimitClassified.reason, contains('45'));
        expect(rateLimitClassified.reason, contains('继续'));

        final challengeClassified = classifyFolderAnalysisFailure(
          const RecommendGovernorCircuitOpenException(
            origin: origin,
            reason: RecommendCircuitTripReason.siteBlocked,
            retryAfter: Duration(seconds: 90),
          ),
        );
        expect(challengeClassified.kind, FolderAnalysisFailureKind.network);
        expect(challengeClassified.reason, contains('验证'));
        expect(challengeClassified.reason, contains('90'));
      },
    );

    test(
      'WideDiscoveryPlan rolls back attemptedPages, attempts, and retryAttemptsUsed on cancel and budget exhaustion',
      () async {
        final plan = WideDiscoveryPlan(const <String>['TagA', 'TagB']);

        // 1) Governor cancellation rolls back TagA page 1.
        final cancelledOut = await plan.next((tag, page) async {
          throw const RecommendGovernorCancelledException();
        }, isCurrent: () => true);
        expect(cancelledOut, isEmpty);
        expect(plan.canLoadMore, isTrue);

        // 2) Governor budget exhaustion rolls back TagA page 1.
        final budgetOut = await plan.next((tag, page) async {
          throw const RecommendGovernorBudgetExhaustedException(
            used: 4,
            limit: 4,
          );
        }, isCurrent: () => true);
        expect(budgetOut, isEmpty);
        expect(plan.canLoadMore, isTrue);

        // 3) Next tap still fetches TagA page 1 cleanly!
        final seen = <({String tag, int page})>[];
        final okOut = await plan.next((tag, page) async {
          seen.add((tag: tag, page: page));
          return FetchComicResult(
            comics: <ComicSimple>[_comic(100 + page)],
            currentPage: page,
            maxPage: 1,
          );
        }, isCurrent: () => true);
        expect(seen, contains((tag: 'TagA', page: 1)));
        expect(okOut.where((o) => o.succeeded).length, 2);
      },
    );

    test(
      'RecommendRequestGovernor.run throws circuit-open with cause on trip and honors shorter Retry-After and rateLimitCooldownOverride',
      () async {
        var fakeNow = DateTime.utc(2026, 12, 27, 0, 0, 0);
        final governor = RecommendRequestGovernor(
          minInterval: Duration.zero,
          defaultCooldown: const Duration(seconds: 60),
          now: () => fakeNow,
          sleep: (_) async {},
        );

        // 1) Shorter positive Retry-After (12s < 60s defaultCooldown) is honored.
        const shortRetryOrigin = 'https://short-retry-after.example';
        await expectLater(
          governor.run(
            origin: shortRetryOrigin,
            action: () async => throw const site.SiteHttpException(
              'Too Many Requests',
              statusCode: 429,
              retryAfter: Duration(seconds: 12),
            ),
          ),
          throwsA(
            isA<RecommendGovernorCircuitOpenException>()
                .having((e) => e.isRateLimited, 'isRateLimited', isTrue)
                .having(
                  (e) => e.retryAfter,
                  'retryAfter',
                  const Duration(seconds: 12),
                )
                .having((e) => e.cause, 'cause', isA<site.SiteHttpException>()),
          ),
        );
        expect(
          governor.remainingCooldown(shortRetryOrigin),
          const Duration(seconds: 12),
        );

        // 2) Absent Retry-After with rateLimitCooldownOverride (5s < 60s) uses 5s.
        const overrideOrigin = 'https://override-cooldown.example';
        await expectLater(
          governor.run(
            origin: overrideOrigin,
            rateLimitCooldownOverride: const Duration(seconds: 5),
            action: () async => throw const site.SiteHttpException(
              'Too Many Requests',
              statusCode: 429,
            ),
          ),
          throwsA(
            isA<RecommendGovernorCircuitOpenException>()
                .having((e) => e.isRateLimited, 'isRateLimited', isTrue)
                .having((e) => e.retryAfter, 'retryAfter', isNull)
                .having((e) => e.cause, 'cause', isA<site.SiteHttpException>()),
          ),
        );
        expect(
          governor.remainingCooldown(overrideOrigin),
          const Duration(seconds: 5),
        );

        // 3) Pre-open rejection throws with cause == null.
        await expectLater(
          governor.run(origin: overrideOrigin, action: () async => 1),
          throwsA(
            isA<RecommendGovernorCircuitOpenException>()
                .having((e) => e.isRateLimited, 'isRateLimited', isTrue)
                .having((e) => e.cause, 'cause', isNull),
          ),
        );

        // 4) SiteChallengeException trips immediately with cause preserved.
        const challengeOrigin = 'https://challenge-trip.example';
        await expectLater(
          governor.run(
            origin: challengeOrigin,
            action: () async =>
                throw const site.SiteChallengeException('challenge'),
          ),
          throwsA(
            isA<RecommendGovernorCircuitOpenException>()
                .having((e) => e.isSiteBlocked, 'isSiteBlocked', isTrue)
                .having(
                  (e) => e.cause,
                  'cause',
                  isA<site.SiteChallengeException>(),
                ),
          ),
        );
      },
    );
  });

  // ===========================================================================
  // Solution 2: Watched creators local boost + inline dislike-and-dismiss card
  // ===========================================================================
  group('Solution 2: Watched creators boost & inline dislike-and-dismiss', () {
    test(
      'DiscoverRecommendationMatcher.recommend boosts watched creators boundedly without rescuing exclusions',
      () {
        final items = <DiscoverLoadedItem>[
          DiscoverLoadedItem(
            source: DiscoverSource.updates,
            channelKey: 'updates',
            channelLabel: '更新',
            origin: 'https://mirror-a.example',
            comic: _comic(1, title: '[CircleA (OtherArtist)] 普通漫画'),
            page: 1,
          ),
          DiscoverLoadedItem(
            source: DiscoverSource.updates,
            channelKey: 'updates',
            channelLabel: '更新',
            origin: 'https://mirror-a.example',
            comic: _comic(2, title: '[CircleB (FavoriteArtist)] 普通漫画'),
            page: 1,
          ),
          DiscoverLoadedItem(
            source: DiscoverSource.updates,
            channelKey: 'updates',
            channelLabel: '更新',
            origin: 'https://mirror-a.example',
            comic: _comic(3, title: '[CircleB (FavoriteArtist)] 禁止关键词 漫画'),
            page: 1,
          ),
        ];
        final watched = <WatchedArtist>[
          WatchedArtist(
            name: 'FavoriteArtist',
            aliases: const <String>['FavAlias'],
          ),
        ];
        final rules = DiscoverRuleSet(<DiscoverRule>[
          DiscoverRule(
            id: 'r1',
            kind: DiscoverRuleKind.exclude,
            keyword: '禁止关键词',
          ),
        ]);

        const matcher = DiscoverRecommendationMatcher();
        final withoutWatch = matcher.recommend(
          items: items,
          rules: rules,
          watchedArtists: const <WatchedArtist>[],
        );
        final withWatch = matcher.recommend(
          items: items,
          rules: rules,
          watchedArtists: watched,
        );

        expect(withoutWatch.map((p) => p.item.comic.id), isNot(contains(3)));
        expect(withWatch.map((p) => p.item.comic.id), isNot(contains(3)));
        expect(withWatch.first.item.comic.id, 2);
        expect(
          withWatch.first.preferenceScore -
              withoutWatch
                  .firstWhere((p) => p.item.comic.id == 2)
                  .preferenceScore,
          closeTo(creatorWatchMarkerBoost, 1e-6),
        );
      },
    );

    test(
      'rankWidePicks applies bounded creator boost only to strict-gate positive candidates',
      () {
        final profile = _buildProfile(
          const <String, double>{'纯爱': 1.5, '短篇': 1.2},
          excludedTags: const <String>{'黑名单'},
        );
        final watched = <WatchedArtist>[WatchedArtist(name: 'TargetAuthor')];
        final byTag = <String, List<ComicSimple>>{
          '纯爱': <ComicSimple>[
            _comic(10, title: '[CircleA (OtherAuthor)] 作品A'),
            _comic(11, title: '[CircleB (TargetAuthor)] 作品B'),
            _comic(12, title: '[CircleB (TargetAuthor)] 作品C'),
          ],
          '黑名单': <ComicSimple>[
            _comic(12, title: '[CircleB (TargetAuthor)] 作品C'),
          ],
          '未关注标签': <ComicSimple>[
            _comic(13, title: '[CircleB (TargetAuthor)] 无匹配标签'),
          ],
        };

        final ranked = rankWidePicks(
          profile: profile,
          byTag: byTag,
          excludedIds: const <int>{},
          seenIds: const <int>{},
          deeperIds: const <int>{},
          watchedArtists: watched,
        );

        // Work 12 (excluded tag) and Work 13 (fails strict gate) must NOT be rescued.
        expect(ranked.map((p) => p.comic.id), <int>[11, 10]);
      },
    );

    testWidgets(
      '_DiscoveryPickCard inline dislike-and-dismiss records dislike + dismisses + atomically undoes; ignore-only leaves tags untouched',
      (tester) async {
        host_config.host = 'https://mirror-a.example';
        final kv = _MemKv();
        final stateStore = DiscoveryStateStore(
          kv: kv,
          scopeProvider: () => null,
        );
        final modeStore = DiscoveryModePreferenceStore(
          kv: kv,
          scopeProvider: () => null,
        );
        await modeStore.save(false);
        final readingListStore = ReadingListStore(
          read: kv.read,
          write: kv.write,
        );
        final localWork = _makeLocalWork(
          id: 1,
          title: 'Local Seed',
          tags: const <String>['纯爱', '短篇'],
        );
        final controller = TagRecommendController(
          store: RecommendStore(kv: kv),
          localDataSource: _EmptyLocalSource(<RecommendLocalWork>[localWork]),
          folderSource: _DummyFolderSource(),
        );
        await controller.setEnabled(true);

        var loaderCalls = 0;
        Future<FetchComicResult> fakeLoader(String tag, int page) async {
          loaderCalls++;
          return FetchComicResult(
            comics: <ComicSimple>[
              _comic(501, title: 'Tagged Work 501'),
              _comic(502, title: 'Tagged Work 502'),
            ],
            currentPage: 1,
            maxPage: 1,
          );
        }

        await tester.pumpWidget(
          MaterialApp(
            home: RecommendDiscoveryScreen(
              controller: controller,
              tagPageLoaderForTest: fakeLoader,
              stateStoreForTest: stateStore,
              modePreferenceStoreForTest: modeStore,
              readingListStoreForTest: readingListStore,
              watchedArtistsForTest: () => const <WatchedArtist>[],
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Trigger explicit search.
        await tester.tap(find.byKey(discoverySearchButtonKey));
        await tester.pumpAndSettle();
        final callsAfterSearch = loaderCalls;

        expect(find.byKey(discoveryDislikeDismissKey(501)), findsOneWidget);
        expect(find.byKey(discoveryDislikeDismissKey(502)), findsOneWidget);

        // 1) Tap thumbs-down on 501 -> opens negative-feedback sheet (zero auto-dislike).
        await tester.tap(find.byKey(discoveryDislikeDismissKey(501)));
        await tester.pumpAndSettle();

        expect(loaderCalls, callsAfterSearch, reason: 'Zero extra HTTP calls');
        expect(find.byKey(discoveryNegativeFeedbackSheetKey), findsOneWidget);
        expect(controller.snapshot.stored.feedback[501], isNull);

        // Choose "仅隐藏此作品" -> hides 501 without mutating tag feedback.
        await tester.tap(find.byKey(discoveryNegativeFeedbackHideOnlyKey));
        await tester.pumpAndSettle();

        expect(stateStore.current.dismissedIds, contains(501));
        expect(controller.snapshot.stored.feedback[501], isNull);
        expect(find.text('Tagged Work 501'), findsNothing);

        // Tap SnackBar Undo -> restores visibility.
        await tester.tap(find.text('撤销'));
        await tester.pumpAndSettle();

        expect(stateStore.current.dismissedIds, isNot(contains(501)));
        expect(controller.snapshot.stored.feedback[501], isNull);
        expect(find.text('Tagged Work 501'), findsOneWidget);

        // 2) Tap existing ignore-only icon on 502 -> dismisses 502 WITHOUT tag feedback.
        expect(find.byKey(discoveryDismissKey(502)), findsOneWidget);
        await tester.tap(find.byKey(discoveryDismissKey(502)));
        await tester.pumpAndSettle();

        expect(stateStore.current.dismissedIds, contains(502));
        expect(controller.snapshot.stored.feedback[502], isNull);
        expect(loaderCalls, callsAfterSearch);
      },
    );

    testWidgets(
      'thumbs-down sheet resolves local tags synchronously without auto-disliking and supports explicit tag exclusion',
      (tester) async {
        host_config.host = 'https://new-mirror.example';
        final kv = _MemKv();
        final stateStore = DiscoveryStateStore(
          kv: kv,
          scopeProvider: () => null,
        );
        final modeStore = DiscoveryModePreferenceStore(
          kv: kv,
          scopeProvider: () => null,
        );
        await modeStore.save(false);
        final readingListStore = ReadingListStore(
          read: kv.read,
          write: kv.write,
        );
        final localWork = _makeLocalWork(
          id: 1,
          title: 'Local Seed',
          tags: const <String>['纯爱', '短篇'],
        );
        final controller = TagRecommendController(
          store: RecommendStore(kv: kv),
          localDataSource: _EmptyLocalSource(<RecommendLocalWork>[localWork]),
          folderSource: _DummyFolderSource(),
        );
        await controller.setEnabled(true);

        final tagCache = ComicTagCache(kv: _MemKv());
        await tagCache.putMetadataBatch('https://new-mirror.example', const <
          int,
          ({List<String> tags, int? pageCount, int? favoriteCount})
        >{
          601: (
            tags: <String>['LocalCachedTagA', 'LocalCachedTagB'],
            pageCount: 24,
            favoriteCount: 5,
          ),
        });

        // Pre-seed a manual session containing a pick with empty matchedTags.
        final sessionController = RecommendDiscoverySessionController();
        final scoped = sessionController.stateForScope(
          recommendAccountScopeId(null),
        );
        scoped.siteOrigin = 'https://new-mirror.example';
        scoped.selectedTags = const <String>['纯爱'];
        scoped.manualSession = DiscoverySessionState(
          activeTags: const <String>['纯爱'],
          picks: <DiscoveryPick>[
            DiscoveryPick(
              comic: _comic(601, title: 'Cached Work 601'),
              score: 0.5,
              matchedTags: const <String>[],
            ),
          ],
          shownIds: const <int>{601},
          hasSearched: true,
        );

        await tester.pumpWidget(
          MaterialApp(
            home: RecommendDiscoveryScreen(
              controller: controller,
              stateStoreForTest: stateStore,
              modePreferenceStoreForTest: modeStore,
              readingListStoreForTest: readingListStore,
              tagCacheForTest: tagCache,
              currentSiteOriginForTest: () => 'https://new-mirror.example',
              sessionControllerForTest: sessionController,
              watchedArtistsForTest: () => const <WatchedArtist>[],
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(discoveryDislikeDismissKey(601)), findsOneWidget);
        await tester.tap(find.byKey(discoveryDislikeDismissKey(601)));
        await tester.pumpAndSettle();

        expect(find.byKey(discoveryNegativeFeedbackSheetKey), findsOneWidget);
        expect(
          find.byKey(discoveryNegativeFeedbackBlockTagKey('LocalCachedTagA')),
          findsOneWidget,
        );
        expect(controller.snapshot.stored.feedback[601], isNull);

        // Explicitly block LocalCachedTagA.
        await tester.tap(
          find.byKey(discoveryNegativeFeedbackBlockTagKey('LocalCachedTagA')),
        );
        await tester.pumpAndSettle();

        expect(stateStore.current.dismissedIds, contains(601));
        expect(controller.snapshot.stored.feedback[601], isNull);
        expect(
          controller.snapshot.stored.importedTags.excludedTags,
          contains('LocalCachedTagA'),
        );
      },
    );
  });

  // ===========================================================================
  // Solution 3: Mirror-independent persistent account scope across stores/backup/sync
  // ===========================================================================
  group('Solution 3: Persistent account scope, isolation, backup, and sync', () {
    test(
      'AccountService derives mirror-independent scope, handles placeholder name, hydrates offline, and clears only on logout/NO_LOGIN',
      () async {
        const originA = 'https://mirror-a.example';
        const originB = 'https://mirror-b.example';
        final sessionStore = _MemSessionStore();
        await sessionStore.writeCookie(originA, 'MP_SESS=aaa');
        await sessionStore.writeCookie(originB, 'MP_SESS=bbb');

        var mode = 'named';
        const utf8HtmlHeaders = <String, String>{
          'content-type': 'text/html; charset=utf-8',
        };
        final mockClient = MockClient((request) async {
          if (mode == 'offline') {
            throw const SocketException('network unreachable');
          }
          if (mode == 'no_login') {
            if (request.url.path.contains('users-login')) {
              return http.Response(
                '<html><body><form action="/users-login.html">'
                '<input name="login_name"><input type="password">'
                '</form></body></html>',
                200,
                headers: utf8HtmlHeaders,
              );
            }
            return http.Response(
              '',
              302,
              headers: const <String, String>{'location': '/users-login.html'},
            );
          }
          if (request.url.path.contains('users-users_fav')) {
            return http.Response(
              '<div class="fav_list"><a href="/users-users_fav-c-1.html">默认</a></div>',
              200,
              headers: utf8HtmlHeaders,
            );
          }
          if (mode == 'placeholder_uid') {
            return http.Response(
              '<html><body><a href="/users-users_fav.html">收藏</a>'
              '<a href="/users-logout.html">退出</a>'
              '<a href="/users-uid-424242.html">个人中心</a></body></html>',
              200,
              headers: utf8HtmlHeaders,
            );
          }
          return http.Response(
            '<html><body><span class="u_name">Alice</span>'
            '<a href="/users-users_fav.html">收藏</a>'
            '<a href="/users-logout.html">退出</a></body></html>',
            200,
            headers: utf8HtmlHeaders,
          );
        });

        final service = account.AccountService(
          store: sessionStore,
          client: mockClient,
        );
        await service.loginUser(host: originA);
        final scopeA = service.activeAccountScope;
        expect(scopeA, isNotNull);
        expect(scopeA, matches(RegExp(r'^[0-9a-f]{64}$')));
        expect(sessionStore.persistedScope, scopeA);

        // Mirror switch preserves exact same scope.
        await service.loginUser(host: originB);
        expect(service.activeAccountScope, scopeA);
        expect(service.verifiedSessionCheckpointScope(host: originB), scopeA);

        // Cold restart offline: hydrates persisted scope before network verify and keeps it on SocketException.
        final offlineService = account.AccountService(
          store: sessionStore,
          client: mockClient,
        );
        expect(await offlineService.loadPersistedAccountScope(), scopeA);
        expect(offlineService.activeAccountScope, scopeA);
        mode = 'offline';
        await expectLater(
          offlineService.loginUser(host: originA),
          throwsA(isA<account.AccountException>()),
        );
        expect(offlineService.activeAccountScope, scopeA);
        expect(sessionStore.persistedScope, scopeA);

        // Confirmed NO_LOGIN clears persisted scope.
        mode = 'no_login';
        await expectLater(
          offlineService.loginUser(host: originA),
          throwsA(isA<account.AccountException>()),
        );
        expect(offlineService.activeAccountScope, isNull);
        expect(sessionStore.persistedScope, isNull);

        // Placeholder login name derives stable UID-based hash.
        mode = 'placeholder_uid';
        await offlineService.loginUser(host: originA);
        final uidScope = offlineService.activeAccountScope;
        expect(uidScope, isNotNull);
        expect(uidScope, isNot(scopeA));
        await offlineService.loginUser(host: originB);
        expect(offlineService.activeAccountScope, uidScope);

        // Explicit clearSession clears persisted scope.
        await offlineService.clearSession(host: originB);
        expect(offlineService.activeAccountScope, isNull);
        expect(sessionStore.persistedScope, isNull);
      },
    );

    test(
      'Cross-account isolation across all 5 stores and RecommendPreferenceBridge',
      () async {
        final kv = _MemKv();
        String? activeScope = 'a' * 64;
        String? scopeProvider() => activeScope;

        final recommendStore = RecommendStore(
          kv: kv,
          scopeProvider: scopeProvider,
        );
        final taskStore = FolderAnalysisTaskStore(
          kv: kv,
          scopeProvider: scopeProvider,
        );
        final discoveryStateStore = DiscoveryStateStore(
          kv: kv,
          scopeProvider: scopeProvider,
        );
        final discoveryModeStore = DiscoveryModePreferenceStore(
          kv: kv,
          scopeProvider: scopeProvider,
        );
        final discoverRepo = DiscoverRuleRepository(
          readProperty: kv.read,
          writeProperty: kv.write,
          scopeProvider: scopeProvider,
        );
        final watchRepo = CreatorWatchRepository(
          read: kv.read,
          write: kv.write,
          scopeProvider: scopeProvider,
        );

        // Write Account A data.
        await recommendStore.setEnabled(true);
        await discoveryStateStore.dismiss(<int>[901, 902]);
        await discoveryModeStore.save(true);
        await discoverRepo.save(
          DiscoverSource.updates,
          DiscoverRuleSet(<DiscoverRule>[
            DiscoverRule(
              id: 'rA',
              kind: DiscoverRuleKind.exclude,
              keyword: 'AccountAOnly',
            ),
          ]),
        );
        await watchRepo.save(
          CreatorWatchState(
            authors: <WatchedArtist>[WatchedArtist(name: 'ArtistA')],
          ),
        );
        final taskKeyA = folderAnalysisTaskStorageKeyForScope(activeScope);
        expect(taskKeyA, contains(recommendAccountScopeId(activeScope)));
        expect(await taskStore.load(), isNull);

        // Switch to Account B: none of Account A's data leaks.
        activeScope = 'b' * 64;
        expect((await recommendStore.inspectState()).state.enabled, isFalse);
        expect((await discoveryStateStore.load()).dismissedIds, isEmpty);
        expect(await discoveryModeStore.load(forceReload: true), isNull);
        expect(
          (await discoverRepo.load(DiscoverSource.updates)).rules,
          isEmpty,
        );
        expect((await watchRepo.load()).authors, isEmpty);
        final taskKeyB = folderAnalysisTaskStorageKeyForScope(activeScope);
        expect(taskKeyB, contains(recommendAccountScopeId(activeScope)));
        expect(taskKeyB, isNot(taskKeyA));

        // Switch to Guest: guest keys remain clean and unscoped.
        activeScope = null;
        expect((await discoveryStateStore.load()).dismissedIds, isEmpty);
        expect(
          DiscoverRuleRepository.storageKeyFor(
            DiscoverSource.updates,
            accountScope: null,
          ),
          'lab_discover_rules_v1:updates',
        );
        expect(creatorWatchStorageKeyForScope(null), 'lab_creator_watch_v1');

        // RecommendPreferenceBridge.load reads scoped DiscoveryStateStore.
        activeScope = 'a' * 64;
        final controllerA = TagRecommendController(
          store: recommendStore,
          localDataSource: _EmptyLocalSource(),
          folderSource: _DummyFolderSource(),
        );
        await controllerA.ensureOptInLoaded();
        final bridge = RecommendPreferenceBridge(
          controller: controllerA,
          discoveryStateStore: discoveryStateStore,
          subscribeGlobalEvents: false,
        );
        addTearDown(bridge.dispose);
        final bridgedA = await bridge.load(includeWeights: false);
        expect(bridgedA.dismissedWorkIds, containsAll(<int>[901, 902]));

        activeScope = 'b' * 64;
        final bridgedB = await bridge.load(includeWeights: false);
        expect(bridgedB.dismissedWorkIds, isNot(contains(901)));
      },
    );

    test(
      'LocalBackupEngine and StorageCloudSyncLocalStore map portable logical keys to active account scope without touching guest keys',
      () async {
        final dir = await Directory.systemTemp.createTemp('wnacg-scope-sync-');
        addTearDown(() async {
          await storage.closeStorage();
          if (dir.existsSync()) {
            await dir.delete(recursive: true);
          }
        });
        await storage.initStorage(root: dir.path);

        final scopeA = '1' * 64;
        final scopeB = '2' * 64;
        final recommendKeyA = recommendStorageKeyForScope(scopeA);
        final discoverKeyA = DiscoverRuleRepository.storageKeyFor(
          DiscoverSource.updates,
          accountScope: scopeA,
        );
        final watchKeyA = creatorWatchStorageKeyForScope(scopeA);
        final discoveryStateKeyA = discoveryStateStorageKeyForScope(scopeA);

        final recommendPayload = jsonEncode(<String, Object?>{
          'v': 2,
          'enabled': true,
          'activeStyleId': 'default',
          'styles': <Map<String, Object?>>[
            <String, Object?>{
              'id': 'default',
              'name': '综合',
              'feedback': <String, Object?>{
                '777': <String, Object?>{
                  'v': 1,
                  'tags': <String>['纯爱'],
                  'at': 1700000000000,
                },
              },
              'at': 1700000000000,
            },
          ],
        });
        final discoverPayload = jsonEncode(<String, Object?>{
          'v': 1,
          'rules': <Map<String, Object?>>[
            <String, Object?>{
              'id': 'r1',
              'kind': 'exclude',
              'keyword': 'ScopedExclude',
            },
          ],
        });
        final watchPayload = jsonEncode(<String, Object?>{
          'v': 1,
          'authors': <Map<String, Object?>>[
            <String, Object?>{'name': 'ScopedArtist', 'aliases': <String>[]},
          ],
          'hits': <Map<String, Object?>>[],
        });
        final discoveryStatePayload = jsonEncode(<String, Object?>{
          'v': 1,
          'seen': <int>[],
          'dismissed': <int>[888],
        });

        await storage.writeProperty(recommendKeyA, recommendPayload);
        await storage.writeProperty(discoverKeyA, discoverPayload);
        await storage.writeProperty(watchKeyA, watchPayload);
        await storage.writeProperty(discoveryStateKeyA, discoveryStatePayload);

        // 1) LocalBackupEngine exports portable logical keys from scopeA and restores into scopeB.
        final engineA = LocalBackupEngine(scopeProvider: () => scopeA);
        final bytes = await engineA.exportBackup();
        final decoded = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
        final exportedProps = decoded['properties'] as Map<String, dynamic>;
        expect(exportedProps.containsKey('lab_tag_recommend_v1'), isTrue);
        expect(
          exportedProps.containsKey('lab_discover_rules_v1:updates'),
          isTrue,
        );
        expect(exportedProps.containsKey('lab_creator_watch_v1'), isTrue);
        expect(exportedProps.containsKey(recommendKeyA), isFalse);

        // Seed scopeB with existing live feedback (enabled: false) so restoreBackup
        // merges backup's enabled: true with scopeB's live feedback and syncs it into
        // SQLite recommend_feedback for scopeB (not guest).
        await storage.writeProperty(
          recommendStorageKeyForScope(scopeB),
          recommendPayload.replaceFirst('"enabled":true', '"enabled":false'),
        );
        final engineB = LocalBackupEngine(scopeProvider: () => scopeB);
        final preview = await engineB.previewBackup(bytes);
        await engineB.restoreBackup(preview, confirmed: true);

        expect(
          await storage.readProperty(recommendStorageKeyForScope(scopeB)),
          isNotNull,
        );
        expect(
          await storage.readProperty(
            DiscoverRuleRepository.storageKeyFor(
              DiscoverSource.updates,
              accountScope: scopeB,
            ),
          ),
          contains('ScopedExclude'),
        );
        expect(
          await storage.readProperty(creatorWatchStorageKeyForScope(scopeB)),
          contains('ScopedArtist'),
        );
        // Guest keys remain untouched.
        expect(await storage.readProperty('lab_tag_recommend_v1'), isEmpty);
        expect(await storage.readProperty('lab_creator_watch_v1'), isEmpty);

        // SQLite recommend_feedback synced to scopeB, not guest.
        final scopeBFeedback = await storage.readRecommendFeedbackRows(
          recommendAccountScopeId(scopeB),
        );
        final guestFeedback = await storage.readRecommendFeedbackRows(
          recommendGuestAccountScope,
        );
        expect(scopeBFeedback.map((r) => r.workId), contains(777));
        expect(guestFeedback, isEmpty);

        // 2) StorageCloudSyncLocalStore reads logical keys from scopeA and writes into scopeB.
        final syncStoreA = StorageCloudSyncLocalStore(
          scopeProvider: () => scopeA,
        );
        final snapshotA = await syncStoreA.read();
        expect(snapshotA.properties['lab_tag_recommend_v1'], contains('777'));
        expect(snapshotA.properties['lab_discovery_state_v1'], contains('888'));
        expect(
          snapshotA.properties['lab_creator_watch_v1'],
          contains('ScopedArtist'),
        );

        final syncStoreB = StorageCloudSyncLocalStore(
          scopeProvider: () => scopeB,
        );
        await syncStoreB.writeProperties(<String, String>{
          'lab_discovery_state_v1': discoveryStatePayload,
          'lab_creator_watch_v1': watchPayload,
        });
        expect(
          await storage.readProperty(discoveryStateStorageKeyForScope(scopeB)),
          contains('888'),
        );
        expect(await storage.readProperty('lab_discovery_state_v1'), isEmpty);
      },
    );
  });
}
