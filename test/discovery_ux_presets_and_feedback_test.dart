import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/lab/discover/creator_watch.dart' show WatchedArtist;
import 'package:wnacg/lab/discover/discover_filter.dart'
    show DiscoverDetailMetadata, DiscoverFilterMetadataIndex;
import 'package:wnacg/lab/recommend/comic_tag_cache.dart';
import 'package:wnacg/lab/recommend/discovery_mixer.dart';
import 'package:wnacg/lab/recommend/discovery_screen.dart';
import 'package:wnacg/lab/recommend/discovery_session.dart';
import 'package:wnacg/lab/recommend/discovery_session_controller.dart';
import 'package:wnacg/lab/recommend/discovery_state_store.dart';
import 'package:wnacg/lab/recommend/preference_insights.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_repository.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';
import 'package:wnacg/lab/recommend/wide_detail_enrichment.dart';
import 'package:wnacg/lab/recommend/wide_discovery_rank.dart';
import 'package:wnacg/lab/recommend/wide_discovery_session.dart';
import 'package:wnacg/lab/share/reading_list_store.dart';
import 'package:wnacg/lab/shelf/shelf_models.dart';
import 'package:wnacg/screens/components/comic_quick_action_sheet.dart';

class _MemKv implements RecommendKvStore {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String> read(String key) async => values[key] ?? '';

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }
}

class _FakeLocalSource implements RecommendLocalDataSource {
  final List<RecommendLocalWork> works;

  _FakeLocalSource(this.works);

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

class _FakeFolderSource implements OfficialFolderSource {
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
        maxPage: 1,
      );
}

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

ComicSimple _comic(
  int id, {
  String? title,
  int? pageCount = 24,
  String listedDate = '2026-04-01',
}) {
  return ComicSimple(
    id: id,
    title: title ?? 'Work #$id',
    cover: '',
    favouriteId: 0,
    pageCount: pageCount,
    listedDate: DateTime.tryParse(listedDate),
  );
}

TagPreferenceProfile _buildProfile({
  List<String> positiveTags = const <String>['纯爱', '校园', '短篇'],
  List<String> excludedTags = const <String>[],
}) {
  const engine = TagRecommendationEngine();
  return engine.buildProfile(
    importedTagWeights: <String, double>{
      for (var i = 0; i < positiveTags.length; i++)
        positiveTags[i]: 1.0 - (i * 0.1),
    },
    orderedTags: positiveTags,
    excludedTags: excludedTags,
    referenceTime: DateTime.utc(2026, 4, 15),
  );
}

void main() {
  group('Solution 1: WideDiscoverySessionConfig & Ranking Metadata', () {
    test(
      'defaults match legacy parameters and cycleTagSteering cycles cleanly',
      () {
        const cfg = WideDiscoverySessionConfig.defaults;
        expect(cfg.isDefault, isTrue);
        expect(cfg.eraPreset, WideDiscoveryEraPreset.balanced);
        expect(cfg.minPagePreset, WideDiscoveryMinPagePreset.pages4Plus);
        expect(cfg.minPageCount, 4);
        expect(cfg.boostedTagKeys, isEmpty);
        expect(cfg.mutedTagKeys, isEmpty);

        final boosted = cfg.cycleTagSteering('纯爱');
        expect(boosted.isDefault, isFalse);
        expect(boosted.boostedTagKeys, contains('纯爱'));
        expect(boosted.mutedTagKeys, isNot(contains('纯爱')));

        final muted = boosted.cycleTagSteering('纯爱');
        expect(muted.boostedTagKeys, isNot(contains('纯爱')));
        expect(muted.mutedTagKeys, contains('纯爱'));

        final normal = muted.cycleTagSteering('纯爱');
        expect(normal.boostedTagKeys, isNot(contains('纯爱')));
        expect(normal.mutedTagKeys, isNot(contains('纯爱')));
        expect(normal.isDefault, isTrue);
      },
    );

    test(
      'rankWidePicks respects minPagePreset, tag boost/mute, and eraPreset while attaching DiscoveryRankingMetadata',
      () {
        final profile = _buildProfile();
        final byTag = <String, List<ComicSimple>>{
          '纯爱': <ComicSimple>[
            _comic(101, pageCount: 2, listedDate: '2026-04-10'),
            _comic(102, pageCount: 16, listedDate: '2026-04-09'),
            _comic(103, pageCount: 60, listedDate: '2026-04-08'),
            _comic(104, pageCount: 32, listedDate: '2026-04-07'),
            _comic(105, pageCount: 32, listedDate: '2026-04-06'),
            _comic(106, pageCount: 32, listedDate: '2026-04-05'),
            _comic(107, pageCount: 32, listedDate: '2026-04-04'),
            _comic(108, pageCount: 32, listedDate: '2023-01-15'),
          ],
          '校园': <ComicSimple>[
            _comic(201, pageCount: 40, listedDate: '2026-04-10'),
            _comic(108, pageCount: 32, listedDate: '2023-01-15'),
          ],
        };
        final deeperIds = const <int>{108};
        final now = DateTime.utc(2026, 4, 15);

        // Min page 50+ filters out shorter works.
        final longOnly = rankWidePicks(
          profile: profile,
          byTag: byTag,
          excludedIds: const <int>{},
          seenIds: const <int>{},
          deeperIds: deeperIds,
          nowUtc: now,
          sessionConfig: WideDiscoverySessionConfig(
            minPagePreset: WideDiscoveryMinPagePreset.pages50Plus,
          ),
        );
        expect(longOnly.map((p) => p.comic.id), equals(<int>[103]));

        // Min page `any` includes 2-page work 101.
        final anyPages = rankWidePicks(
          profile: profile,
          byTag: byTag,
          excludedIds: const <int>{},
          seenIds: const <int>{},
          deeperIds: deeperIds,
          nowUtc: now,
          sessionConfig: WideDiscoverySessionConfig(
            minPagePreset: WideDiscoveryMinPagePreset.any,
          ),
        );
        expect(anyPages.map((p) => p.comic.id), contains(101));

        // Muting '校园' removes 201 (only matched '校园') without mutating profile.
        final mutedCampus = rankWidePicks(
          profile: profile,
          byTag: byTag,
          excludedIds: const <int>{},
          seenIds: const <int>{},
          deeperIds: deeperIds,
          nowUtc: now,
          sessionConfig: WideDiscoverySessionConfig(
            mutedTagKeys: const <String>{'校园'},
          ),
        );
        expect(mutedCampus.map((p) => p.comic.id), isNot(contains(201)));
        expect(profile.excludedTags, isEmpty);

        // More-classics preset promotes classic deep work 108 and attaches rankingMetadata.
        final classics = rankWidePicks(
          profile: profile,
          byTag: byTag,
          excludedIds: const <int>{},
          seenIds: const <int>{},
          deeperIds: deeperIds,
          nowUtc: now,
          sessionConfig: WideDiscoverySessionConfig(
            eraPreset: WideDiscoveryEraPreset.moreClassics,
          ),
        );
        final classicPick = classics.firstWhere((p) => p.comic.id == 108);
        expect(classicPick.rankingMetadata, isNotNull);
        expect(classicPick.rankingMetadata!.isDeepStratum, isTrue);
        expect(
          classicPick.rankingMetadata!.classicAgeTier,
          greaterThanOrEqualTo(3),
        );

        final reason = formatDiscoveryMatchReason(
          classicPick.matchedTags,
          profile: profile,
          rankingMetadata: classicPick.rankingMetadata,
        );
        expect(reason, contains('经典老作'));
      },
    );

    test(
      'enrichAndRerankDiscoveryPicks attaches favorite quality metadata and respects sessionConfig',
      () async {
        final profile = _buildProfile();
        final cache = ComicTagCache(kv: _MemKv());
        final coarse = <DiscoveryPick>[
          DiscoveryPick(
            comic: _comic(301, pageCount: 24, listedDate: '2023-01-10'),
            score: 1.0,
            matchedTags: const <String>['纯爱'],
            rankingMetadata: const DiscoveryRankingMetadata(
              isDeepStratum: true,
              promotedAsDeep: true,
              classicAgeTier: 3,
            ),
          ),
          DiscoveryPick(
            comic: _comic(302, pageCount: 10, listedDate: '2026-04-10'),
            score: 1.0,
            matchedTags: const <String>['纯爱'],
          ),
        ];

        final result = await enrichAndRerankDiscoveryPicks(
          coarsePicks: coarse,
          profile: profile,
          siteOrigin: 'https://test.example',
          tagLoader: (id) async => const <String>['纯爱'],
          metadataLoader: (id) async => id == 301
              ? const ComicDetailMetadata(
                  tags: <String>['纯爱'],
                  pageCount: 24,
                  favoriteCount: 600,
                )
              : const ComicDetailMetadata(
                  tags: <String>['纯爱'],
                  pageCount: 10,
                  favoriteCount: 20,
                ),
          cache: cache,
          isCurrent: () => true,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          sessionConfig: WideDiscoverySessionConfig(
            minPagePreset: WideDiscoveryMinPagePreset.pages20Plus,
          ),
        );

        expect(result.picks.map((p) => p.comic.id), equals(<int>[301]));
        final meta = result.picks.first.rankingMetadata;
        expect(meta, isNotNull);
        expect(meta!.resolvedFavoriteCount, 600);
        expect(meta.favoriteQualityFactor, isNotNull);
        expect(meta.favoriteQualityFactor!, greaterThan(1.0));
        expect(meta.classicAgeTier, 3);
      },
    );

    test(
      'WideDiscoverySession.applySessionConfig reranks locally with zero network calls',
      () async {
        final profile = _buildProfile();
        final session = WideDiscoverySession(profile: profile, seed: 0);
        var loaderCalls = 0;

        await session.load(
          (tag, page) async {
            loaderCalls++;
            if (page > 1) {
              return FetchComicResult(
                comics: const <ComicSimple>[],
                currentPage: page,
                maxPage: 1,
              );
            }
            if (tag == '纯爱') {
              return FetchComicResult(
                comics: <ComicSimple>[
                  _comic(401, pageCount: 10),
                  _comic(402, pageCount: 55),
                ],
                currentPage: page,
                maxPage: 1,
              );
            }
            return FetchComicResult(
              comics: <ComicSimple>[_comic(403, pageCount: 28)],
              currentPage: page,
              maxPage: 1,
            );
          },
          excludedIds: const <int>{},
          isCurrent: () => true,
          ensureOlderStratum: false,
        );

        final callsAfterLoad = loaderCalls;
        expect(
          session.picks.map((p) => p.comic.id),
          containsAll(<int>[401, 402, 403]),
        );

        session.applySessionConfig(
          WideDiscoverySessionConfig(
            minPagePreset: WideDiscoveryMinPagePreset.pages50Plus,
          ),
        );
        expect(
          loaderCalls,
          callsAfterLoad,
          reason: 'Zero network calls on rerank',
        );
        expect(session.picks.map((p) => p.comic.id), equals(<int>[402]));

        session.applySessionConfig(WideDiscoverySessionConfig.defaults);
        expect(loaderCalls, callsAfterLoad);
        expect(
          session.picks.map((p) => p.comic.id),
          containsAll(<int>[401, 402, 403]),
        );
      },
    );
  });

  group(
    'Solution 1 & 2: DiscoveryScreen UX, Status Strip, Negative Feedback, Long Press',
    () {
      testWidgets(
        'wide presets and tag steering rerank locally with zero HTTP calls and without mutating profile; status strip shows both enrichment and deeper notice',
        (tester) async {
          host_config.host = 'https://preset-test.example';
          final kv = _MemKv();
          final stateStore = DiscoveryStateStore(
            kv: kv,
            scopeProvider: () => null,
          );
          final modeStore = DiscoveryModePreferenceStore(
            kv: kv,
            scopeProvider: () => null,
          );
          await modeStore.save(true);
          final readingListStore = ReadingListStore(
            read: kv.read,
            write: kv.write,
          );
          final controller = TagRecommendController(
            store: RecommendStore(kv: kv),
            localDataSource: _FakeLocalSource(<RecommendLocalWork>[
              _makeLocalWork(
                id: 1,
                title: 'Seed 1',
                tags: const <String>['纯爱', '校园'],
              ),
            ]),
            folderSource: _FakeFolderSource(),
            discoveryStateStore: stateStore,
          );
          await controller.setEnabled(true);

          final sessionController = RecommendDiscoverySessionController();
          var loaderCalls = 0;

          await tester.pumpWidget(
            MaterialApp(
              home: RecommendDiscoveryScreen(
                controller: controller,
                stateStoreForTest: stateStore,
                modePreferenceStoreForTest: modeStore,
                readingListStoreForTest: readingListStore,
                tagCacheForTest: ComicTagCache(kv: _MemKv()),
                autoFirstStageEnrichForTest: true,
                comicTagLoaderForTest: (comicId) async => const <String>['纯爱'],
                tagPageLoaderForTest: (tag, page) async {
                  loaderCalls++;
                  if (page == 1 && tag == '纯爱') {
                    return FetchComicResult(
                      comics: <ComicSimple>[
                        _comic(701, title: 'Short Pure 701', pageCount: 12),
                        _comic(702, title: 'Long Pure 702', pageCount: 60),
                      ],
                      currentPage: 1,
                      maxPage: 3,
                    );
                  }
                  if (page == 2 && tag == '纯爱') {
                    return FetchComicResult(
                      comics: <ComicSimple>[
                        _comic(
                          703,
                          title: 'Classic Deep 703',
                          pageCount: 40,
                          listedDate: '2022-05-01',
                        ),
                      ],
                      currentPage: 2,
                      maxPage: 3,
                    );
                  }
                  return FetchComicResult(
                    comics: const <ComicSimple>[],
                    currentPage: page,
                    maxPage: 1,
                  );
                },
                currentSiteOriginForTest: () => 'https://preset-test.example',
                sessionControllerForTest: sessionController,
                watchedArtistsForTest: () => const <WatchedArtist>[],
              ),
            ),
          );
          await tester.pumpAndSettle();

          // Run initial wide search (page 1) and next batch (page 2 -> deeper pick 703) with auto enrichment.
          await tester.tap(find.byKey(wideDiscoverySearchButtonKey));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(wideDiscoveryNextButtonKey));
          await tester.pumpAndSettle();

          final callsBeforePresets = loaderCalls;

          // Status strip must display BOTH enrichment status AND deeper notice.
          expect(find.byKey(wideDiscoveryEnrichStatusKey), findsOneWidget);
          expect(find.byKey(wideDiscoveryDeeperNoticeKey), findsOneWidget);

          // Tap 50P+ preset -> filters to 702 with zero HTTP calls & no profile mutation.
          await tester.ensureVisible(
            find.byKey(
              wideDiscoveryMinPagePresetKey(
                WideDiscoveryMinPagePreset.pages50Plus,
              ),
            ),
          );
          await tester.tap(
            find.byKey(
              wideDiscoveryMinPagePresetKey(
                WideDiscoveryMinPagePreset.pages50Plus,
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(loaderCalls, callsBeforePresets);
          expect(
            find.byKey(wideDiscoveryResetPresetsButtonKey),
            findsOneWidget,
          );
          expect(find.byKey(discoveryItemKey(702)), findsOneWidget);
          expect(find.byKey(discoveryItemKey(701)), findsNothing);
          expect(controller.snapshot.stored.importedTags.excludedTags, isEmpty);

          // Reset presets -> restores all works.
          await tester.ensureVisible(
            find.byKey(wideDiscoveryResetPresetsButtonKey),
          );
          await tester.tap(find.byKey(wideDiscoveryResetPresetsButtonKey));
          await tester.pumpAndSettle();
          expect(loaderCalls, callsBeforePresets);
          await tester.scrollUntilVisible(
            find.byKey(discoveryItemKey(702)),
            150,
            scrollable: find.byType(Scrollable).first,
          );
          expect(find.byKey(discoveryItemKey(702)), findsOneWidget);
          await tester.drag(find.byKey(discoveryListKey), const Offset(0, 400));
          await tester.pumpAndSettle();
          expect(find.byKey(discoveryItemKey(701)), findsOneWidget);

          // Expand tag pool and cycle steering on '纯爱': normal -> +纯爱 -> ×纯爱.
          await tester.tap(find.byKey(wideDiscoveryPoolToggleKey));
          await tester.pumpAndSettle();
          final pureChip = find.byKey(wideDiscoveryTagSteeringChipKey('纯爱'));
          expect(pureChip, findsOneWidget);
          await tester.tap(pureChip);
          await tester.pumpAndSettle();
          expect(find.text('+ 纯爱'), findsOneWidget);
          await tester.tap(pureChip);
          await tester.pumpAndSettle();
          expect(find.text('× 纯爱'), findsOneWidget);
          expect(loaderCalls, callsBeforePresets);
          // Empty result card uses mixed-era wording (no "新作") and includes inline reset.
          expect(find.byKey(wideDiscoveryEmptyResultKey), findsOneWidget);
          final emptyTexts = tester
              .widgetList<Text>(
                find.descendant(
                  of: find.byKey(wideDiscoveryEmptyResultKey),
                  matching: find.byType(Text),
                ),
              )
              .map((w) => w.data ?? '')
              .join(' ');
          expect(emptyTexts, isNotEmpty);
          expect(emptyTexts, isNot(contains('新作')));
          expect(
            find.byKey(wideDiscoveryEmptyFilterSummaryKey),
            findsOneWidget,
          );
          expect(find.byKey(wideDiscoveryEmptyResetButtonKey), findsOneWidget);
          expect(controller.snapshot.stored.importedTags.excludedTags, isEmpty);
        },
      );

      testWidgets(
        'wide control card groups era and page rows on 390px, pins reset in header, shows collapsed steering strip with badge, and resets from empty card',
        (tester) async {
          await tester.binding.setSurfaceSize(const Size(390, 844));
          addTearDown(() => tester.binding.setSurfaceSize(null));

          host_config.host = 'https://grouped-filter-390.example';
          final kv = _MemKv();
          final stateStore = DiscoveryStateStore(
            kv: kv,
            scopeProvider: () => null,
          );
          final modeStore = DiscoveryModePreferenceStore(
            kv: kv,
            scopeProvider: () => null,
          );
          await modeStore.save(true);
          final readingListStore = ReadingListStore(
            read: kv.read,
            write: kv.write,
          );
          final controller = TagRecommendController(
            store: RecommendStore(kv: kv),
            localDataSource: _FakeLocalSource(<RecommendLocalWork>[
              _makeLocalWork(
                id: 1,
                title: 'Seed 1',
                tags: const <String>['纯爱', '短篇'],
              ),
              _makeLocalWork(
                id: 2,
                title: 'Seed 2',
                tags: const <String>['纯爱', '校园'],
              ),
            ]),
            folderSource: _FakeFolderSource(),
            discoveryStateStore: stateStore,
          );
          await controller.setEnabled(true);

          final sessionController = RecommendDiscoverySessionController();
          var loaderCalls = 0;

          await tester.pumpWidget(
            MaterialApp(
              home: RecommendDiscoveryScreen(
                controller: controller,
                stateStoreForTest: stateStore,
                modePreferenceStoreForTest: modeStore,
                readingListStoreForTest: readingListStore,
                tagPageLoaderForTest: (tag, page) async {
                  loaderCalls += 1;
                  if (page == 1 && tag == '纯爱') {
                    return FetchComicResult(
                      comics: <ComicSimple>[
                        _comic(
                          901,
                          title: 'Short Pure 901',
                          pageCount: 24,
                          listedDate: '2026-11-10',
                        ),
                      ],
                      currentPage: 1,
                      maxPage: 2,
                    );
                  }
                  if (page == 1 && tag == '短篇') {
                    return FetchComicResult(
                      comics: <ComicSimple>[
                        _comic(
                          901,
                          title: 'Short Pure 901',
                          pageCount: 24,
                          listedDate: '2026-11-10',
                        ),
                      ],
                      currentPage: 1,
                      maxPage: 2,
                    );
                  }
                  return FetchComicResult(
                    comics: const <ComicSimple>[],
                    currentPage: page,
                    maxPage: 1,
                  );
                },
                currentSiteOriginForTest: () =>
                    'https://grouped-filter-390.example',
                sessionControllerForTest: sessionController,
                watchedArtistsForTest: () => const <WatchedArtist>[],
              ),
            ),
          );
          await tester.pumpAndSettle();

          // Run initial search so picks exist and can be filtered locally.
          await tester.tap(find.byKey(wideDiscoverySearchButtonKey));
          await tester.pumpAndSettle();
          final callsAfterSearch = loaderCalls;
          expect(find.byKey(discoveryItemKey(901)), findsOneWidget);

          // Era and page preset groups appear as distinct labeled rows on 390px.
          expect(find.text('年代'), findsOneWidget);
          expect(find.text('页数'), findsOneWidget);
          final eraRect = tester.getRect(
            find.byKey(
              wideDiscoveryEraPresetKey(WideDiscoveryEraPreset.balanced),
            ),
          );
          final pageRect = tester.getRect(
            find.byKey(
              wideDiscoveryMinPagePresetKey(
                WideDiscoveryMinPagePreset.pages4Plus,
              ),
            ),
          );
          expect(pageRect.top, greaterThan(eraRect.top));

          // Default state: reset button hidden, no active steering bar.
          expect(find.byKey(wideDiscoveryResetPresetsButtonKey), findsNothing);
          expect(find.byKey(wideDiscoveryActiveSteeringBarKey), findsNothing);
          expect(
            tester
                .widget<Text>(
                  find.descendant(
                    of: find.byKey(wideDiscoveryPoolToggleKey),
                    matching: find.byType(Text),
                  ),
                )
                .data,
            '查看标签',
          );

          // Select recentFirst + 50P+: reset button is pinned in header inside 390px without scrolling.
          await tester.tap(
            find.byKey(
              wideDiscoveryEraPresetKey(WideDiscoveryEraPreset.recentFirst),
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(
              wideDiscoveryMinPagePresetKey(
                WideDiscoveryMinPagePreset.pages50Plus,
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(loaderCalls, callsAfterSearch);

          final resetFinder = find.byKey(wideDiscoveryResetPresetsButtonKey);
          expect(resetFinder, findsOneWidget);
          final resetRect = tester.getRect(resetFinder);
          expect(resetRect.right, lessThanOrEqualTo(390));
          expect(resetRect.top, lessThan(eraRect.top));

          // Expand tag pool, boost '纯爱' and mute '短篇', then collapse pool.
          await tester.tap(find.byKey(wideDiscoveryPoolToggleKey));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(wideDiscoveryTagSteeringChipKey('纯爱')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(wideDiscoveryTagSteeringChipKey('短篇')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(wideDiscoveryTagSteeringChipKey('短篇')));
          await tester.pumpAndSettle();

          // Collapse tag pool -> compact active-steering strip stays visible with badge count.
          await tester.tap(find.byKey(wideDiscoveryPoolToggleKey));
          await tester.pumpAndSettle();
          expect(find.byKey(wideDiscoveryPoolListKey), findsNothing);
          expect(find.byKey(wideDiscoveryActiveSteeringBarKey), findsOneWidget);
          expect(find.text('+ 纯爱 ×'), findsOneWidget);
          expect(find.text('× 短篇'), findsOneWidget);
          expect(
            tester
                .widget<Text>(
                  find.descendant(
                    of: find.byKey(wideDiscoveryPoolToggleKey),
                    matching: find.byType(Text),
                  ),
                )
                .data,
            '查看标签 (2)',
          );

          // Empty result card shows active filter summary and inline reset button.
          expect(find.byKey(wideDiscoveryEmptyResultKey), findsOneWidget);
          expect(
            tester
                .widget<Text>(find.byKey(wideDiscoveryEmptyFilterSummaryKey))
                .data,
            '当前筛选：近期优先 · 50P+ · +1 / ×1',
          );
          expect(find.byKey(wideDiscoveryEmptyResetButtonKey), findsOneWidget);

          // Tap '+ 纯爱 ×' in collapsed strip -> clears boost in one tap and updates count badge.
          await tester.tap(find.byKey(wideDiscoveryTagSteeringChipKey('纯爱')));
          await tester.pumpAndSettle();
          expect(loaderCalls, callsAfterSearch);
          expect(find.text('+ 纯爱 ×'), findsNothing);
          expect(find.text('× 短篇'), findsOneWidget);
          expect(
            tester
                .widget<Text>(
                  find.descendant(
                    of: find.byKey(wideDiscoveryPoolToggleKey),
                    matching: find.byType(Text),
                  ),
                )
                .data,
            '查看标签 (1)',
          );

          // Tap inline reset on empty result card -> restores defaults and refreshes picks locally.
          await tester.ensureVisible(
            find.byKey(wideDiscoveryEmptyResetButtonKey),
          );
          await tester.tap(find.byKey(wideDiscoveryEmptyResetButtonKey));
          await tester.pumpAndSettle();
          expect(loaderCalls, callsAfterSearch);
          expect(find.byKey(wideDiscoveryResetPresetsButtonKey), findsNothing);
          expect(find.byKey(wideDiscoveryActiveSteeringBarKey), findsNothing);
          expect(find.byKey(wideDiscoveryEmptyResultKey), findsNothing);
          expect(find.byKey(discoveryItemKey(901)), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );

      testWidgets(
        'long-press on _DiscoveryPickCard opens ComicQuickActionSheet and thumbs-down never auto-dislikes',
        (tester) async {
          host_config.host = 'https://quick-action.example';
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
          final controller = TagRecommendController(
            store: RecommendStore(kv: kv),
            localDataSource: _FakeLocalSource(<RecommendLocalWork>[
              _makeLocalWork(
                id: 1,
                title: 'Seed 1',
                tags: const <String>['纯爱'],
              ),
            ]),
            folderSource: _FakeFolderSource(),
            discoveryStateStore: stateStore,
          );
          await controller.setEnabled(true);

          final sessionController = RecommendDiscoverySessionController();
          final scoped = sessionController.stateForScope(
            recommendAccountScopeId(null),
          );
          scoped.siteOrigin = 'https://quick-action.example';
          scoped.selectedTags = const <String>['纯爱'];
          scoped.manualSession = DiscoverySessionState(
            activeTags: const <String>['纯爱'],
            picks: <DiscoveryPick>[
              DiscoveryPick(
                comic: _comic(801, title: 'Long Press Comic 801'),
                score: 1.0,
                matchedTags: const <String>['纯爱'],
              ),
            ],
            shownIds: const <int>{801},
            hasSearched: true,
          );

          await tester.pumpWidget(
            MaterialApp(
              home: RecommendDiscoveryScreen(
                controller: controller,
                stateStoreForTest: stateStore,
                modePreferenceStoreForTest: modeStore,
                readingListStoreForTest: readingListStore,
                currentSiteOriginForTest: () => 'https://quick-action.example',
                sessionControllerForTest: sessionController,
                watchedArtistsForTest: () => const <WatchedArtist>[],
              ),
            ),
          );
          await tester.pumpAndSettle();

          // Long-press opens ComicQuickActionSheet.
          await tester.longPress(find.byKey(discoveryItemKey(801)));
          await tester.pumpAndSettle();
          expect(find.byKey(comicQuickActionSheetKey), findsOneWidget);

          // Dismiss sheet.
          Navigator.of(
            tester.element(find.byKey(comicQuickActionSheetKey)),
          ).pop();
          await tester.pumpAndSettle();

          // Tap thumbs-down -> opens negative-feedback sheet without auto-disliking.
          await tester.tap(find.byKey(discoveryDislikeDismissKey(801)));
          await tester.pumpAndSettle();
          expect(find.byKey(discoveryNegativeFeedbackSheetKey), findsOneWidget);
          expect(controller.snapshot.stored.feedback[801], isNull);
        },
      );
    },
  );

  group(
    'Solution 2: DiscoveryStateStore.clearDismissed, Hidden Works Tab & clearAndDisable',
    () {
      test(
        'DiscoveryStateStore.clearDismissed clears dismissed IDs, preserves seenIds, notifies changes, and respects corrupt guard',
        () async {
          final kv = _MemKv();
          final store = DiscoveryStateStore(kv: kv, scopeProvider: () => null);
          await store.recordSeen(const <int>[10, 20]);
          await store.dismiss(const <int>[100, 200, 300]);
          expect(store.current.dismissedOrder, equals(<int>[100, 200, 300]));
          expect(store.current.seenIds, containsAll(<int>[10, 20]));

          final changesBefore = DiscoveryStateStore.changes.value;
          final cleared = await store.clearDismissed();
          expect(cleared.dismissedIds, isEmpty);
          expect(cleared.dismissedOrder, isEmpty);
          expect(cleared.seenIds, containsAll(<int>[10, 20]));
          expect(DiscoveryStateStore.changes.value, greaterThan(changesBefore));

          // Corrupt payload guard: refuse to overwrite corrupt persisted JSON.
          final corruptKv = _MemKv();
          corruptKv.values[labDiscoveryStatePropertyKey] = '{not-valid-json';
          final corruptStore = DiscoveryStateStore(
            kv: corruptKv,
            scopeProvider: () => null,
          );
          await corruptStore.load();
          expect(corruptStore.hasCorruption, isTrue);
          await corruptStore.clearDismissed();
          expect(
            corruptKv.values[labDiscoveryStatePropertyKey],
            '{not-valid-json',
          );
        },
      );

      test(
        'TagRecommendController.clearAndDisable clears dismissed IDs in DiscoveryStateStore',
        () async {
          final kv = _MemKv();
          final stateStore = DiscoveryStateStore(
            kv: kv,
            scopeProvider: () => null,
          );
          await stateStore.dismiss(const <int>[901, 902]);
          expect(stateStore.current.dismissedIds, containsAll(<int>[901, 902]));

          final controller = TagRecommendController(
            store: RecommendStore(kv: kv),
            localDataSource: _FakeLocalSource(const <RecommendLocalWork>[]),
            folderSource: _FakeFolderSource(),
            discoveryStateStore: stateStore,
          );
          await controller.setEnabled(true);
          await controller.clearAndDisable();

          expect(controller.isEnabled, isFalse);
          expect(stateStore.current.dismissedIds, isEmpty);
        },
      );

      testWidgets(
        'PreferenceInsightsScreen Hidden Works tab lists dismissed works in reverse chronological order, resolves local titles, and supports Restore and confirmed Restore All',
        (tester) async {
          const origin = 'https://hidden-tab.example';
          final kv = _MemKv();
          final stateStore = DiscoveryStateStore(
            kv: kv,
            scopeProvider: () => null,
          );
          await stateStore.dismiss(const <int>[101, 202, 303]);

          final metadataIndex = DiscoverFilterMetadataIndex()
            ..setBridgedNeedsMetadata(true);
          metadataIndex.recordFetchedDetail(
            enabled: true,
            origin: origin,
            comicId: 202,
            metadata: const DiscoverDetailMetadata(
              title: 'Local Cached Title 202',
              tags: <String>['纯爱'],
            ),
          );

          final controller = TagRecommendController(
            store: RecommendStore(kv: kv),
            localDataSource: _FakeLocalSource(<RecommendLocalWork>[
              _makeLocalWork(
                id: 1,
                title: 'Seed 1',
                tags: const <String>['纯爱'],
              ),
            ]),
            folderSource: _FakeFolderSource(),
            discoveryStateStore: stateStore,
          );
          await controller.setEnabled(true);

          await tester.pumpWidget(
            MaterialApp(
              home: PreferenceInsightsScreen(
                controller: controller,
                discoveryStateStore: stateStore,
                metadataIndexForTest: metadataIndex,
                originProviderForTest: () => origin,
              ),
            ),
          );
          await tester.pumpAndSettle();

          // Switch to 3rd tab ('已隐藏').
          expect(find.byKey(preferenceInsightsHiddenTabKey), findsOneWidget);
          await tester.tap(find.byKey(preferenceInsightsHiddenTabKey));
          await tester.pumpAndSettle();

          expect(find.byKey(preferenceInsightsHiddenListKey), findsOneWidget);
          // Local title resolved for 202; numeric ID fallback for 303 & 101.
          expect(find.text('Local Cached Title 202'), findsOneWidget);
          expect(find.text('作品 #303'), findsOneWidget);
          expect(find.text('作品 #101'), findsOneWidget);

          // Verify reverse chronological order: 303 appears above 202, which appears above 101.
          final y303 = tester.getTopLeft(find.text('作品 #303')).dy;
          final y202 = tester
              .getTopLeft(find.text('Local Cached Title 202'))
              .dy;
          final y101 = tester.getTopLeft(find.text('作品 #101')).dy;
          expect(y303, lessThan(y202));
          expect(y202, lessThan(y101));

          // Per-item Restore on 202.
          await tester.tap(
            find.byKey(preferenceInsightsHiddenRestoreButtonKey(202)),
          );
          await tester.pumpAndSettle();
          expect(stateStore.current.dismissedIds, isNot(contains(202)));
          expect(find.text('Local Cached Title 202'), findsNothing);
          expect(find.text('作品 #303'), findsOneWidget);

          // Confirmed Restore All.
          await tester.tap(
            find.byKey(preferenceInsightsHiddenRestoreAllButtonKey),
          );
          await tester.pumpAndSettle();
          expect(find.byType(AlertDialog), findsOneWidget);
          await tester.tap(
            find.descendant(
              of: find.byType(AlertDialog),
              matching: find.text('全部恢复'),
            ),
          );
          await tester.pumpAndSettle();

          expect(stateStore.current.dismissedIds, isEmpty);
          expect(find.byKey(preferenceInsightsHiddenEmptyKey), findsOneWidget);
        },
      );
    },
  );
}
