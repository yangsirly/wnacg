import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/recommend/discovery_mixer.dart';
import 'package:wnacg/lab/recommend/discovery_screen.dart';
import 'package:wnacg/lab/recommend/discovery_session.dart';
import 'package:wnacg/lab/recommend/discovery_state_store.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_repository.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';
import 'package:wnacg/lab/recommend/wide_discovery_rank.dart';
import 'package:wnacg/lab/recommend/wide_discovery_session.dart';

ComicSimple _comic(int id, {String? title, DateTime? listedDate}) =>
    ComicSimple(
      id: id,
      cover: 'https://example.invalid/c/$id.jpg',
      title: title ?? 'Work $id',
      favouriteId: 0,
      listedDate: listedDate,
    );

FetchComicResult _page({
  required int page,
  required int maxPage,
  required List<ComicSimple> comics,
}) => FetchComicResult(comics: comics, currentPage: page, maxPage: maxPage);

TagPreferenceProfile _profileWith(
  Map<String, double> scores, {
  Set<String> excludedTags = const <String>{},
}) {
  final affinities = <String, TagAffinity>{
    for (final entry in scores.entries)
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
  return TagPreferenceProfile(
    tagAffinities: affinities,
    excludedTags: excludedTags,
    orderedTags: scores.keys.toList(growable: false),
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
    referenceTime: DateTime.utc(2026, 12, 20),
  );
}

class _MemoryKv implements RecommendKvStore {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String> read(String key) async => values[key] ?? '';

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }
}

class _DummyLocalSource implements RecommendLocalDataSource {
  @override
  Future<RecommendLocalDataset> loadTaggedLocalData({
    int historyLimit = defaultRecommendHistoryLimit,
  }) async {
    return RecommendLocalDataset(
      taggedWorks: const <RecommendLocalWork>[],
      untaggedLocalCount: 0,
      taggedHistoryCount: 0,
      untaggedHistoryCount: 0,
    );
  }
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
  Future<FetchComicResult> fetchFolderPage(int folderId, int page) {
    throw UnsupportedError('offline');
  }
}

void main() {
  group('maxPage bounded generality dampener', () {
    test('returns 1.0 for null or <=1, decreases smoothly, and clamps at 0.55', () {
      expect(computeTagGeneralityFactor(null), 1.0);
      expect(computeTagGeneralityFactor(0), 1.0);
      expect(computeTagGeneralityFactor(-5), 1.0);
      expect(computeTagGeneralityFactor(1), 1.0);

      final f2 = computeTagGeneralityFactor(2);
      final f10 = computeTagGeneralityFactor(10);
      final f200 = computeTagGeneralityFactor(200);
      final f5000 = computeTagGeneralityFactor(5000);
      final fHuge = computeTagGeneralityFactor(1000000);

      expect(f2, lessThan(1.0));
      expect(f10, lessThan(f2));
      expect(f200, lessThan(f10));
      expect(f5000, closeTo(0.55, 1e-9));
      expect(fHuge, closeTo(0.55, 1e-9));
    });

    test('dampens positive mega-tags only and keeps default mixDiscovery unchanged', () {
      final profile = _profileWith(<String, double>{
        'mega': 0.50,
        'niche': 0.45,
        'bad': -0.40,
      });
      final byTag = <String, List<ComicSimple>>{
        'mega': <ComicSimple>[_comic(1), _comic(2)],
        'niche': <ComicSimple>[_comic(1), _comic(3)],
        'bad': <ComicSimple>[_comic(4)],
      };

      final raw = mixDiscovery(
        profile: profile,
        byTag: byTag,
        excludedIds: const <int>{},
        limit: 10,
      );
      final rawById = <int, DiscoveryPick>{
        for (final p in raw) p.comic.id: p,
      };
      expect(rawById[2]!.score, closeTo(0.50, 1e-9));
      expect(rawById[3]!.score, closeTo(0.45, 1e-9));
      expect(rawById[1]!.matchedTags.first, 'mega');

      final dampened = mixDiscovery(
        profile: profile,
        byTag: byTag,
        excludedIds: const <int>{},
        limit: 10,
        tagMaxPages: const <String, int>{
          'mega': 5000,
          'niche': 3,
          'bad': 5000,
        },
      );
      final dampById = <int, DiscoveryPick>{
        for (final p in dampened) p.comic.id: p,
      };
      // Niche (0.45 * ~0.90) outranks mega (0.50 * 0.55 = 0.275).
      expect(dampById[3]!.score, greaterThan(dampById[2]!.score));
      expect(dampById[1]!.matchedTags.first, 'niche');
      // Negative tag is never weakened by maxPage generality dampening.
      expect(dampById[4]!.score, closeTo(-0.40, 1e-9));
    });
  });

  group('manual discovery diversity opt-in', () {
    test('caps dominant tag in 3-tag batch while preserving all items for 1-2 tags', () {
      final profile3 = _profileWith(<String, double>{
        'dom': 0.95,
        'mid': 0.20,
        'low': 0.10,
      });
      final outcomes3 = <DiscoveryTagFetchOutcome>[
        DiscoveryTagFetchOutcome(
          tag: 'dom',
          page: 1,
          result: _page(
            page: 1,
            maxPage: 20,
            comics: <ComicSimple>[for (var i = 1; i <= 12; i++) _comic(i)],
          ),
        ),
        DiscoveryTagFetchOutcome(
          tag: 'mid',
          page: 1,
          result: _page(
            page: 1,
            maxPage: 20,
            comics: <ComicSimple>[for (var i = 101; i <= 112; i++) _comic(i)],
          ),
        ),
        DiscoveryTagFetchOutcome(
          tag: 'low',
          page: 1,
          result: _page(
            page: 1,
            maxPage: 20,
            comics: <ComicSimple>[for (var i = 201; i <= 212; i++) _comic(i)],
          ),
        ),
      ];

      final state3 = applyDiscoveryBatchOutcomes(
        current: DiscoverySessionState.empty,
        profile: profile3,
        excludedIds: const <int>{},
        requestedTags: const <String>['dom', 'mid', 'low'],
        outcomes: outcomes3,
        isFreshSearch: true,
      );
      expect(state3.picks.length, discoveryBatchLimit);
      final domCount = state3.picks
          .where((p) => p.matchedTags.first == 'dom')
          .length;
      expect(domCount, lessThanOrEqualTo(defaultManualDiscoveryMaxPerTag(36)));
      expect(state3.picks.map((p) => p.matchedTags.first).toSet(), <String>{
        'dom',
        'mid',
        'low',
      });

      // With only 2 tags (12 + 4 = 16 items), cap relaxes so all 16 survive.
      final profile2 = _profileWith(<String, double>{'dom': 0.95, 'mid': 0.20});
      final state2 = applyDiscoveryBatchOutcomes(
        current: DiscoverySessionState.empty,
        profile: profile2,
        excludedIds: const <int>{},
        requestedTags: const <String>['dom', 'mid'],
        outcomes: <DiscoveryTagFetchOutcome>[
          outcomes3[0],
          DiscoveryTagFetchOutcome(
            tag: 'mid',
            page: 1,
            result: _page(
              page: 1,
              maxPage: 5,
              comics: <ComicSimple>[for (var i = 101; i <= 104; i++) _comic(i)],
            ),
          ),
        ],
        isFreshSearch: true,
      );
      expect(state2.picks.length, 16);
      expect(
        state2.picks.where((p) => p.matchedTags.first == 'mid').length,
        4,
      );
    });

    test('demotes priorSeenIds, protects explicit selections, and interleaves page order', () {
      final profile = _profileWith(<String, double>{'alpha': 0.80});
      final comics = <ComicSimple>[
        for (var i = 0; i < 6; i++)
          _comic(
            10 + i,
            listedDate: DateTime.utc(2026, 12, 20 - i),
          ),
      ];
      final state = applyDiscoveryBatchOutcomes(
        current: DiscoverySessionState.empty,
        profile: profile,
        excludedIds: const <int>{12},
        requestedTags: const <String>['alpha'],
        outcomes: <DiscoveryTagFetchOutcome>[
          DiscoveryTagFetchOutcome(
            tag: 'alpha',
            page: 1,
            result: _page(page: 1, maxPage: 10, comics: comics),
          ),
        ],
        isFreshSearch: true,
        priorSeenIds: const <int>{10, 15},
        explicitlySelectedIds: const <int>{12},
      );

      final ids = state.picks.map((p) => p.comic.id).toList();
      // 12 is explicitly selected so it stays visible despite excludedIds.
      expect(ids, contains(12));
      // Unseen items (11, 12, 13, 14) precede priorSeenIds (10, 15).
      final unseenMaxIdx = [11, 12, 13, 14]
          .map(ids.indexOf)
          .reduce((a, b) => a > b ? a : b);
      final seenMinIdx = [10, 15]
          .map(ids.indexOf)
          .reduce((a, b) => a < b ? a : b);
      expect(unseenMaxIdx, lessThan(seenMinIdx));
      // Interleaving breaks pure newest-first order among unseen items.
      expect(ids.take(4).toList(), isNot(<int>[11, 12, 13, 14]));
    });
  });

  group('wide discovery cold start, maxPage propagation, and interleaving', () {
    test('cold start covers 3 distinct tags and propagates maxPage into ranking', () async {
      final profile = _profileWith(<String, double>{
        'mega': 0.50,
        'niche': 0.45,
        'third': 0.40,
      });
      final session = WideDiscoverySession(profile: profile, seed: 7);
      final calls = <({String tag, int page})>[];

      await session.load(
        (tag, page) async {
          calls.add((tag: tag, page: page));
          if (tag == 'mega') {
            return _page(
              page: page,
              maxPage: 5000,
              comics: <ComicSimple>[for (var i = 1; i <= 6; i++) _comic(i)],
            );
          }
          if (tag == 'niche') {
            return _page(
              page: page,
              maxPage: 2,
              comics: <ComicSimple>[for (var i = 101; i <= 106; i++) _comic(i)],
            );
          }
          return _page(
            page: page,
            maxPage: 3,
            comics: <ComicSimple>[for (var i = 201; i <= 206; i++) _comic(i)],
          );
        },
        excludedIds: const <int>{},
        isCurrent: () => true,
      );

      expect(calls.length, 3);
      expect(calls.map((c) => c.tag).toSet(), <String>{'mega', 'niche', 'third'});
      expect(calls.every((c) => c.page == 1), isTrue);
      // With maxPage=5000 dampening mega (0.50 * 0.55 = 0.275) below niche
      // (0.45 * ~0.935) and third (0.40 * ~0.90), niche takes slot 0.
      expect(session.picks.first.matchedTags.first, 'niche');
      expect(
        session.picks.map((p) => p.matchedTags.first).toSet(),
        <String>{'mega', 'niche', 'third'},
      );
    });

    test('rankWidePicks interleaves shallow and deeper same-tag ties deterministically', () {
      final profile = _profileWith(<String, double>{'a': 0.80});
      final byTag = <String, List<ComicSimple>>{
        'a': <ComicSimple>[
          _comic(1),
          _comic(2),
          _comic(3),
          _comic(4),
          _comic(501),
          _comic(502),
          _comic(503),
        ],
      };
      const deeper = <int>{501, 502, 503};
      final picks = rankWidePicks(
        profile: profile,
        byTag: byTag,
        excludedIds: const <int>{},
        seenIds: const <int>{},
        deeperIds: deeper,
        limit: 6,
      );
      final ids = picks.map((p) => p.comic.id).toList();
      // Alternates shallow -> deep -> shallow -> deep rather than 1,2,3,4,501.
      expect(ids, <int>[1, 501, 2, 502, 3, 503]);
    });
  });

  group('default manual screen path widget integration', () {
    testWidgets('manual discovery demotes priorSeenIds without tapping 综合发现', (
      tester,
    ) async {
      final kv = _MemoryKv();
      final seededStore = DiscoveryStateStore(kv: kv);
      await seededStore.dismiss(const <int>[101]);
      await seededStore.recordSeen(const <int>[102]);

      final fixedTime = DateTime(2026, 12, 20, 12);
      final controller = TagRecommendController(
        store: RecommendStore(
          kv: _MemoryKv(),
          nowMs: () => fixedTime.millisecondsSinceEpoch,
        ),
        localDataSource: _DummyLocalSource(),
        folderSource: _DummyFolderSource(),
        now: () => fixedTime,
      );
      await controller.setEnabled(true);
      await controller.applyImportedTags(
        orderedTags: const <String>['alpha'],
        excludedTags: const <String>[],
      );
      await controller.loadView();

      await tester.pumpWidget(
        MaterialApp(
          home: RecommendDiscoveryScreen(
            controller: controller,
            stateStoreForTest: DiscoveryStateStore(kv: kv),
            currentSiteOriginForTest: () => 'https://example.invalid',
            tagPageLoaderForTest: (tag, page) async => FetchComicResult(
              comics: <ComicSimple>[
                _comic(101, title: 'Dismissed Work'),
                _comic(102, title: 'Prior Seen Work'),
                _comic(103, title: 'Fresh Work'),
              ],
              currentPage: page,
              maxPage: 5,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Switch to manual mode and trigger search directly.
      await tester.tap(find.byKey(discoveryModeManualChipKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(discoverySearchButtonKey));
      await tester.pumpAndSettle();

      expect(find.byKey(discoveryItemKey(101)), findsNothing);
      expect(find.byKey(discoveryItemKey(102)), findsOneWidget);
      expect(find.byKey(discoveryItemKey(103)), findsOneWidget);
      final y103 = tester.getTopLeft(find.byKey(discoveryItemKey(103))).dy;
      final y102 = tester.getTopLeft(find.byKey(discoveryItemKey(102))).dy;
      expect(y103, lessThan(y102));
    });
  });
}
