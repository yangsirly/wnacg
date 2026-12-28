import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/recommend/discovery_screen.dart';
import 'package:wnacg/lab/recommend/discovery_state_store.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_repository.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';
import 'package:wnacg/lab/recommend/wide_discovery_session.dart';
import 'package:wnacg/lab/share/reading_list_codec.dart';
import 'package:wnacg/lab/share/reading_list_store.dart';
import 'package:wnacg/lab/share/reading_lists_screen.dart';
import 'package:wnacg/lab/shelf/shelf_models.dart';

class _MemKv implements RecommendKvStore {
  final Map<String, String> data = <String, String>{};

  @override
  Future<String> read(String key) async => data[key] ?? '';

  @override
  Future<void> write(String key, String value) async {
    data[key] = value;
  }
}

class _SeedLocalSource implements RecommendLocalDataSource {
  @override
  Future<RecommendLocalDataset> loadTaggedLocalData({
    int historyLimit = defaultRecommendHistoryLimit,
  }) async {
    final history = ShelfHistoryRecord(
      comicId: 9001,
      title: '种子作品',
      cover: '',
      lastPage: 10,
      viewedAt: DateTime(2026, 12, 15, 12).millisecondsSinceEpoch,
    );
    final marker = ShelfMarker(tags: const ['纯爱', '治愈'], updatedAt: 1000);
    final cls = classifyShelfSignals(history: history, download: null);
    final item = ShelfItem(
      comicId: 9001,
      title: '种子作品',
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
    return RecommendLocalDataset(
      taggedWorks: [
        RecommendLocalWork(
          workId: 9001,
          shelfItem: item,
          tags: const ['纯爱', '治愈'],
        ),
      ],
      untaggedLocalCount: 0,
      taggedHistoryCount: 1,
      untaggedHistoryCount: 0,
    );
  }
}

class _EmptyFolderSource implements OfficialFolderSource {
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

void main() {
  group('ReadingListStore rich persistence & dedup', () {
    late Map<String, String> kv;
    late ReadingListStore store;

    setUp(() {
      kv = <String, String>{};
      store = ReadingListStore(
        read: (key) async => kv[key],
        write: (key, value) async {
          kv[key] = value;
        },
      );
    });

    test(
      'saveEntries appends without overwriting and merges fuller record',
      () async {
        await store.save(const [
          SharedWork(id: 900, title: '旧清单作品'),
        ], name: '我的旧清单');

        final first = await store.saveEntries([
          ReadingListWorkEntry(
            id: 101,
            title: '短标题',
            cover: '',
            sourceHost: 'https://www.wnacg.buzz/',
            savedAtMs: 1000,
            tags: const ['纯爱'],
          ),
          ReadingListWorkEntry(
            id: 102,
            title: '作品 102',
            cover: 'https://example.com/102.jpg',
            sourceHost: 'www.wnacg.buzz',
            savedAtMs: 1000,
            pageCount: 24,
            listedDate: '2026-12',
          ),
        ], batchLabel: '综合发现 · 2026-12-21');

        expect(first.addedCount, 2);
        expect(first.duplicateCount, 0);
        expect(first.list.name, ReadingListStore.recommendedListName);

        // Re-save with duplicate 101 (more complete fields) + new 103
        final second = await store.saveEntries([
          ReadingListWorkEntry(
            id: 101,
            title: '更完整的作品 101 标题',
            cover: 'https://example.com/101.jpg',
            sourceHost: 'www.wnacg.buzz',
            savedAtMs: 2000,
            pageCount: 64,
            tags: const ['纯爱', '中文'],
            listedDate: '2026-11',
          ),
          ReadingListWorkEntry(
            id: 103,
            title: '作品 103',
            sourceHost: 'www.wnacg.buzz',
            savedAtMs: 2000,
          ),
        ]);

        expect(second.addedCount, 1);
        expect(second.duplicateCount, 1);
        expect(second.list.items.map((e) => e.id).toList(), [101, 102, 103]);

        final merged101 = second.list.items.firstWhere((e) => e.id == 101);
        expect(merged101.title, '更完整的作品 101 标题');
        expect(merged101.cover, 'https://example.com/101.jpg');
        expect(merged101.pageCount, 64);
        expect(merged101.tags, containsAll(['纯爱', '中文']));
        expect(merged101.listedDate, '2026-11');
        expect(merged101.savedAtMs, 1000); // earliest preserved

        final all = await store.load();
        expect(all.map((l) => l.name), containsAll(['我的旧清单', '推荐保存']));
      },
    );

    test(
      'rapid concurrent saveEntries serialize with zero duplicates',
      () async {
        final results = await Future.wait([
          for (var i = 0; i < 4; i++)
            store.saveEntries([
              ReadingListWorkEntry(
                id: 201,
                title: '并发作品 201',
                sourceHost: 'www.wnacg.buzz',
              ),
              ReadingListWorkEntry(
                id: 202,
                title: '并发作品 202',
                sourceHost: 'www.wnacg.buzz',
              ),
            ]),
        ]);

        final totalAdded = results.fold<int>(0, (s, r) => s + r.addedCount);
        expect(totalAdded, 2);
        final loaded = await store.load();
        expect(loaded, hasLength(1));
        expect(loaded.single.items.map((e) => e.id).toList(), [201, 202]);
      },
    );

    test(
      'removeWork and restoreWork undo cleanly without duplicates',
      () async {
        final saved = await store.saveEntries([
          ReadingListWorkEntry(
            id: 301,
            title: '作品 301',
            sourceHost: 'www.wnacg.buzz',
          ),
          ReadingListWorkEntry(
            id: 302,
            title: '作品 302',
            sourceHost: 'www.wnacg.buzz',
          ),
        ]);

        final removed = await store.removeWork(
          saved.list.id,
          301,
          sourceHost: 'www.wnacg.buzz',
        );
        expect(removed, isNotNull);
        expect(removed!.list.items.map((e) => e.id).toList(), [302]);

        await store.restoreWork(
          saved.list.id,
          removed.removed,
          index: removed.index,
        );
        final twice = await store.restoreWork(
          saved.list.id,
          removed.removed,
          index: removed.index,
        );
        expect(twice.items.map((e) => e.id).toList(), [301, 302]);
      },
    );

    test(
      'loadSavedWorkIds respects sourceHost and surfaces corrupt meta warning',
      () async {
        await store.saveEntries([
          ReadingListWorkEntry(id: 401, title: 'A站作品', sourceHost: 'a.example'),
          ReadingListWorkEntry(id: 402, title: 'B站作品', sourceHost: 'b.example'),
        ]);
        final aIds = await store.loadSavedWorkIds(
          sourceHost: 'https://a.example/',
        );
        expect(aIds.ids, {401});
        expect(aIds.warning, isNull);

        kv[ReadingListStore.metaStorageKey] = '{corrupt-meta';
        final degraded = await store.loadSavedWorkIds(sourceHost: 'a.example');
        // WNACG3 stores sourceHost in the primary list, so host filtering stays
        // accurate even when companion metadata is corrupted.
        expect(degraded.ids, {401});
        expect(degraded.warning, isNotNull);
        expect(kv[ReadingListStore.metaStorageKey], '{corrupt-meta');
      },
    );

    test(
      'loadSavedWorkIds throws on corrupt primary store without clearing',
      () async {
        kv[ReadingListStore.storageKey] = '{broken';
        await expectLater(
          store.loadSavedWorkIds(),
          throwsA(isA<FormatException>()),
        );
        expect(kv[ReadingListStore.storageKey], '{broken');
      },
    );
  });

  group('WideDiscoverySession savedListIds & completeness merge', () {
    test(
      'skips savedListIds on recall without removing already displayed picks',
      () async {
        final profile = const TagRecommendationEngine().buildProfile(
          orderedTags: const ['纯爱'],
        );
        final session = WideDiscoverySession(profile: profile, seed: 7);

        var callCount = 0;
        await session.load(
          (tag, page) async {
            callCount++;
            return FetchComicResult(
              currentPage: page,
              maxPage: 4,
              comics: [
                ComicSimple(id: 1, cover: '', title: '作品1', favouriteId: 0),
                ComicSimple(
                  id: 2,
                  cover: 'https://c/2.jpg',
                  title: '作品2',
                  favouriteId: 0,
                ),
              ],
            );
          },
          excludedIds: const {},
          isCurrent: () => true,
        );
        expect(callCount, greaterThan(0));
        expect(session.picks.map((p) => p.comic.id), containsAll([1, 2]));

        // Now pass id=1 as savedListIds (simulating user saved it right after).
        // Existing displayed pick 1 must NOT be erased! New page's id=1 is skipped.
        await session.load(
          (tag, page) async => FetchComicResult(
            currentPage: page,
            maxPage: 4,
            comics: [
              ComicSimple(
                id: 1,
                cover: 'https://c/1.jpg',
                title: '作品1',
                favouriteId: 0,
              ),
              ComicSimple(
                id: 3,
                cover: 'https://c/3.jpg',
                title: '作品3',
                favouriteId: 0,
              ),
            ],
          ),
          excludedIds: const {},
          savedListIds: const {1},
          isCurrent: () => true,
        );
        expect(session.picks.map((p) => p.comic.id), containsAll([1, 2, 3]));

        // A brand-new session with savedListIds={1} skips 1 from recall.
        final fresh = WideDiscoverySession(profile: profile, seed: 7);
        await fresh.load(
          (tag, page) async => FetchComicResult(
            currentPage: page,
            maxPage: 1,
            comics: [
              ComicSimple(
                id: 1,
                cover: 'https://c/1.jpg',
                title: '作品1',
                favouriteId: 0,
              ),
              ComicSimple(
                id: 4,
                cover: 'https://c/4.jpg',
                title: '作品4',
                favouriteId: 0,
              ),
            ],
          ),
          excludedIds: const {},
          savedListIds: const {1},
          isCurrent: () => true,
        );
        expect(fresh.picks.map((p) => p.comic.id), [4]);
      },
    );
  });

  group('ReadingListsScreen swipeable card UI', () {
    Future<ReadingListStore> seedStore(
      Map<String, String> kv,
      List<ReadingListWorkEntry> entries, {
      bool failWrite = false,
      bool Function()? shouldFailWrite,
    }) async {
      final store = ReadingListStore(
        read: (key) async => kv[key],
        write: (key, value) async {
          if (failWrite || (shouldFailWrite?.call() ?? false)) {
            throw StateError('disk full');
          }
          kv[key] = value;
        },
      );
      await store.saveEntries(entries, batchLabel: '综合发现 · 2026-12-21');
      return store;
    }

    testWidgets('missing cover and long title keep stable card height', (
      tester,
    ) async {
      final kv = <String, String>{};
      final longTitle = '超长标题测试' * 25;
      final store = await seedStore(kv, [
        ReadingListWorkEntry(
          id: 501,
          title: longTitle,
          cover: '',
          sourceHost: 'www.wnacg.buzz',
          pageCount: 42,
        ),
      ]);
      final list = (await store.load()).single;

      await tester.pumpWidget(
        MaterialApp(home: ReadingListsScreen(storeForTest: store)),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(readingListViewSavedKey(list.id)));
      await tester.pumpAndSettle();

      expect(find.byIcon(Icons.menu_book_outlined), findsOneWidget);
      final cardSize = tester.getSize(find.byKey(readingListWorkKey(501)));
      expect(cardSize.height, lessThanOrEqualTo(96));
    });

    testWidgets('swipe left-to-right & right-to-left delete with undo', (
      tester,
    ) async {
      final kv = <String, String>{};
      final store = await seedStore(kv, [
        ReadingListWorkEntry(
          id: 601,
          title: '左滑测试 601',
          sourceHost: 'www.wnacg.buzz',
        ),
        ReadingListWorkEntry(
          id: 602,
          title: '右滑测试 602',
          sourceHost: 'www.wnacg.buzz',
        ),
      ]);
      final list = (await store.load()).single;
      final items = list.items;

      await tester.pumpWidget(
        MaterialApp(home: ReadingListsScreen(storeForTest: store)),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(readingListViewSavedKey(list.id)));
      await tester.pumpAndSettle();

      // Swipe left-to-right on 601
      await tester.drag(
        find.byKey(readingListWorkSwipeKey(list.id, items[0].compositeKey)),
        const Offset(500, 0),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(readingListWorkKey(601)), findsNothing);
      expect((await store.load()).single.items.map((e) => e.id), [602]);

      // Undo restores 601
      await tester.tap(find.byKey(readingListUndoDeleteKey));
      await tester.pumpAndSettle();
      expect(find.byKey(readingListWorkKey(601)), findsOneWidget);
      expect((await store.load()).single.items.map((e) => e.id), [601, 602]);

      // Swipe right-to-left on 602
      await tester.drag(
        find.byKey(readingListWorkSwipeKey(list.id, items[1].compositeKey)),
        const Offset(-500, 0),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(readingListWorkKey(602)), findsNothing);
      expect((await store.load()).single.items.map((e) => e.id), [601]);
    });

    testWidgets(
      'explicit delete button handles persistence failure without removing',
      (tester) async {
        final kv = <String, String>{};
        var failWrites = false;
        final store = await seedStore(kv, [
          ReadingListWorkEntry(id: 701, title: '失败保护 701'),
        ], shouldFailWrite: () => failWrites);
        final list = (await store.load()).single;
        failWrites = true;

        await tester.pumpWidget(
          MaterialApp(home: ReadingListsScreen(storeForTest: store)),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(readingListViewSavedKey(list.id)));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(readingListWorkDeleteKey(701)));
        await tester.pumpAndSettle();

        expect(find.byKey(readingListWorkKey(701)), findsOneWidget);
        expect(find.textContaining('删除失败'), findsOneWidget);
        expect((await store.load()).single.items.map((e) => e.id), [701]);
      },
    );
  });

  group('RecommendDiscoveryScreen save & cross-round dedup', () {
    TagRecommendController buildController(_MemKv kv) {
      return TagRecommendController(
        store: RecommendStore(kv: kv),
        localDataSource: _SeedLocalSource(),
        folderSource: _EmptyFolderSource(),
      );
    }

    Future<void> seedEnabledProfile(_MemKv kv, TagRecommendController c) async {
      await c.setEnabled(true);
      await c.applyImportedTags(
        orderedTags: const ['纯爱', '治愈'],
        excludedTags: const <String>[],
      );
    }

    testWidgets('save button persists, rapid tap dedups, next search skips saved', (
      tester,
    ) async {
      final kv = _MemKv();
      final listKv = <String, String>{};
      final listStore = ReadingListStore(
        read: (key) async => listKv[key],
        write: (key, value) async {
          listKv[key] = value;
        },
      );
      final stateStore = DiscoveryStateStore(kv: kv);
      final controller = buildController(kv);
      await seedEnabledProfile(kv, controller);

      var round = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: RecommendDiscoveryScreen(
            controller: controller,
            stateStoreForTest: stateStore,
            readingListStoreForTest: listStore,
            currentSiteOriginForTest: () => 'https://www.wnacg.buzz',
            autoFirstStageEnrichForTest: false,
            tagPageLoaderForTest: (tag, page) async {
              if (round == 1) {
                return FetchComicResult(
                  currentPage: page,
                  maxPage: 1,
                  comics: [
                    ComicSimple(
                      id: 11,
                      cover: '',
                      title: '推荐作品 11',
                      favouriteId: 0,
                    ),
                    ComicSimple(
                      id: 12,
                      cover: '',
                      title: '推荐作品 12',
                      favouriteId: 0,
                    ),
                  ],
                );
              }
              return FetchComicResult(
                currentPage: page,
                maxPage: 1,
                comics: [
                  ComicSimple(
                    id: 11,
                    cover: '',
                    title: '推荐作品 11',
                    favouriteId: 0,
                  ),
                  ComicSimple(
                    id: 13,
                    cover: '',
                    title: '推荐作品 13',
                    favouriteId: 0,
                  ),
                ],
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Switch to 综合发现 and run round 1
      await tester.tap(find.byKey(discoveryModeWideChipKey));
      await tester.pumpAndSettle();
      round = 1;
      await tester.tap(find.byKey(wideDiscoverySearchButtonKey));
      await tester.pumpAndSettle();

      expect(find.byKey(discoveryItemKey(11)), findsOneWidget);
      expect(find.byKey(discoveryItemKey(12)), findsOneWidget);

      // First tap saves 2 new works; immediate second tap reports 2 existing, 0 duplicates
      final saveBtn = find.byKey(wideDiscoverySaveToListButtonKey);
      await tester.ensureVisible(saveBtn);
      await tester.tap(saveBtn);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        find.descendant(
          of: find.byType(SnackBar),
          matching: find.textContaining('新增 2 部'),
        ),
        findsOneWidget,
      );
      expect(find.byKey(discoveryClearAfterSaveActionKey), findsOneWidget);

      await tester.tap(saveBtn, warnIfMissed: false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        find.descendant(
          of: find.byType(SnackBar),
          matching: find.textContaining('已存在 2 部'),
        ),
        findsOneWidget,
      );

      // Works remain visible immediately after saving (not mistaken for dismissed)
      expect(find.byKey(discoveryItemKey(11)), findsOneWidget);
      expect(find.byKey(discoveryItemKey(12)), findsOneWidget);
      final saved = await listStore.load();
      expect(saved, hasLength(1));
      expect(saved.single.items.map((e) => e.id).toList(), [11, 12]);

      // Re-open screen for round 2: saved 11 is filtered on recall, new 13 shows
      round = 2;
      await tester.pumpWidget(
        MaterialApp(
          home: RecommendDiscoveryScreen(
            key: const ValueKey('round2'),
            controller: controller,
            stateStoreForTest: stateStore,
            readingListStoreForTest: listStore,
            currentSiteOriginForTest: () => 'https://www.wnacg.buzz',
            autoFirstStageEnrichForTest: false,
            tagPageLoaderForTest: (tag, page) async => FetchComicResult(
              currentPage: page,
              maxPage: 1,
              comics: [
                ComicSimple(
                  id: 11,
                  cover: '',
                  title: '推荐作品 11',
                  favouriteId: 0,
                ),
                ComicSimple(
                  id: 13,
                  cover: '',
                  title: '推荐作品 13',
                  favouriteId: 0,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(discoveryModeWideChipKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(wideDiscoverySearchButtonKey));
      await tester.pumpAndSettle();
      expect(find.byKey(discoveryItemKey(11)), findsNothing);
      expect(find.byKey(discoveryItemKey(13)), findsOneWidget);
    });

    testWidgets('corrupt reading list shows warning without clearing results', (
      tester,
    ) async {
      final kv = _MemKv();
      final listKv = <String, String>{
        ReadingListStore.storageKey: '{corrupt-primary',
      };
      final listStore = ReadingListStore(
        read: (key) async => listKv[key],
        write: (key, value) async {
          listKv[key] = value;
        },
      );
      final stateStore = DiscoveryStateStore(kv: kv);
      final controller = buildController(kv);
      await seedEnabledProfile(kv, controller);

      await tester.pumpWidget(
        MaterialApp(
          home: RecommendDiscoveryScreen(
            controller: controller,
            stateStoreForTest: stateStore,
            readingListStoreForTest: listStore,
            currentSiteOriginForTest: () => 'https://www.wnacg.buzz',
            autoFirstStageEnrichForTest: false,
            tagPageLoaderForTest: (tag, page) async => FetchComicResult(
              currentPage: page,
              maxPage: 1,
              comics: [
                ComicSimple(
                  id: 21,
                  cover: '',
                  title: '保留作品 21',
                  favouriteId: 0,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(discoveryModeWideChipKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(wideDiscoverySearchButtonKey));
      await tester.pumpAndSettle();

      expect(find.byKey(discoveryItemKey(21)), findsOneWidget);
      expect(find.byKey(discoverySavedListWarningBannerKey), findsOneWidget);
      expect(listKv[ReadingListStore.storageKey], '{corrupt-primary');
    });

    test(
      'cross-site same numeric id preserves both entries, metadata, and reload consistency',
      () async {
        final listKv = <String, String>{};
        final store = ReadingListStore(
          read: (key) async => listKv[key],
          write: (key, value) async {
            listKv[key] = value;
          },
        );

        final res = await store.saveEntries([
          ReadingListWorkEntry(
            id: 100,
            title: '站点 A 作品 100',
            sourceHost: 'a.example',
            cover: 'https://img.a.example/100.jpg',
            pageCount: 24,
            tags: const ['tagA'],
          ),
          ReadingListWorkEntry(
            id: 100,
            title: '站点 B 作品 100',
            sourceHost: 'b.example',
            cover: 'https://img.b.example/100.jpg',
            pageCount: 48,
            tags: const ['tagB'],
          ),
        ]);

        expect(res.addedCount, 2);
        expect(res.duplicateCount, 0);
        expect(res.list.items, hasLength(2));
        expect(res.list.works, hasLength(2));
        expect(listKv[ReadingListStore.storageKey], contains('WNACG3:'));

        final reloaded = await store.load();
        expect(reloaded, hasLength(1));
        final list = reloaded.single;
        expect(list.items, hasLength(2));
        expect(list.works, hasLength(2));

        expect(list.items[0].sourceHost, 'a.example');
        expect(list.items[0].title, '站点 A 作品 100');
        expect(list.items[0].pageCount, 24);
        expect(list.items[0].cover, 'https://img.a.example/100.jpg');
        expect(list.items[0].tags, ['tagA']);

        expect(list.items[1].sourceHost, 'b.example');
        expect(list.items[1].title, '站点 B 作品 100');
        expect(list.items[1].pageCount, 48);
        expect(list.items[1].cover, 'https://img.b.example/100.jpg');
        expect(list.items[1].tags, ['tagB']);

        // Saved-ID lookup filters by host cleanly.
        expect((await store.loadSavedWorkIds(sourceHost: 'a.example')).ids, {
          100,
        });
        expect((await store.loadSavedWorkIds(sourceHost: 'b.example')).ids, {
          100,
        });
        expect(
          (await store.loadSavedWorkIds(sourceHost: 'c.example')).ids,
          isEmpty,
        );

        // Removing one host entry leaves the other intact with its metadata.
        final removed = await store.removeWork(
          list.id,
          100,
          sourceHost: 'a.example',
        );
        expect(removed, isNotNull);
        expect(removed!.list.items, hasLength(1));
        expect(removed.list.works, hasLength(1));
        final afterRemove = (await store.load()).single;
        expect(afterRemove.items.single.sourceHost, 'b.example');
        expect(afterRemove.items.single.title, '站点 B 作品 100');
        expect(afterRemove.items.single.pageCount, 48);
      },
    );

    testWidgets(
      'tag discovery continuation merges savedListIds and refresh failure keeps results',
      (tester) async {
        final kv = _MemKv();
        final listKv = <String, String>{};
        var failReads = false;
        final listStore = ReadingListStore(
          read: (key) async {
            if (failReads) {
              throw StateError('read failed');
            }
            return listKv[key];
          },
          write: (key, value) async {
            listKv[key] = value;
          },
        );
        final stateStore = DiscoveryStateStore(kv: kv);
        final controller = buildController(kv);
        await seedEnabledProfile(kv, controller);

        await tester.pumpWidget(
          MaterialApp(
            home: RecommendDiscoveryScreen(
              controller: controller,
              stateStoreForTest: stateStore,
              readingListStoreForTest: listStore,
              currentSiteOriginForTest: () => 'https://www.wnacg.buzz',
              autoFirstStageEnrichForTest: false,
              tagPageLoaderForTest: (tag, page) async {
                if (page == 1) {
                  return FetchComicResult(
                    currentPage: 1,
                    maxPage: 2,
                    comics: [
                      ComicSimple(
                        id: 31,
                        cover: '',
                        title: '标签作品 31',
                        favouriteId: 0,
                      ),
                    ],
                  );
                }
                return FetchComicResult(
                  currentPage: 2,
                  maxPage: 2,
                  comics: [
                    ComicSimple(
                      id: 32,
                      cover: '',
                      title: '已存作品 32',
                      favouriteId: 0,
                    ),
                    ComicSimple(
                      id: 33,
                      cover: '',
                      title: '新续页作品 33',
                      favouriteId: 0,
                    ),
                  ],
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Switch to manual tag discovery mode and run first search.
        await tester.tap(find.byKey(discoveryModeManualChipKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(discoverySearchButtonKey));
        await tester.pumpAndSettle();
        expect(find.byKey(discoveryItemKey(31)), findsOneWidget);

        // Save 32 externally before tapping Load More.
        await listStore.saveEntries([
          ReadingListWorkEntry(
            id: 32,
            title: '已存作品 32',
            sourceHost: 'www.wnacg.buzz',
          ),
        ]);

        // Continuation (isFreshSearch == false) must refresh and filter 32.
        await tester.tap(find.byKey(discoveryLoadMoreButtonKey));
        await tester.pumpAndSettle();
        expect(find.byKey(discoveryItemKey(32)), findsNothing);
        expect(find.byKey(discoveryItemKey(33)), findsOneWidget);

        // When pre-search refresh fails, existing results stay and warning shows.
        failReads = true;
        await tester.tap(find.byKey(discoverySearchButtonKey));
        await tester.pumpAndSettle();
        expect(find.byKey(discoverySavedListWarningBannerKey), findsOneWidget);
        expect(find.byKey(discoveryItemKey(31)), findsOneWidget);
      },
    );

    testWidgets(
      'reading list card expands cleanly at 1.35x text scale on 320dp narrow screen',
      (tester) async {
        tester.view.physicalSize = const Size(320, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final listKv = <String, String>{};
        final store = ReadingListStore(
          read: (key) async => listKv[key],
          write: (key, value) async {
            listKv[key] = value;
          },
        );
        final saved = await store.saveEntries([
          ReadingListWorkEntry(
            id: 401,
            title: '非常长非常长非常长用于验证窄屏和大字号自动换行的测试作品标题',
            sourceHost: 'www.wnacg.buzz',
            pageCount: 128,
            listedDate: '2026-12',
          ),
        ]);

        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: const MediaQueryData(
                size: Size(320, 720),
                textScaler: TextScaler.linear(1.35),
              ),
              child: ReadingListsScreen(storeForTest: store),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(readingListViewSavedKey(saved.list.id)));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.byKey(readingListWorkKey(401)), findsOneWidget);
        final cardHeight = tester
            .getSize(find.byKey(readingListWorkKey(401)))
            .height;
        expect(cardHeight, greaterThanOrEqualTo(86));
      },
    );

    testWidgets(
      'swipe dismiss syncs parent count even when popping mid-animation, keeps item on write failure, and supports undo',
      (tester) async {
        final listKv = <String, String>{};
        var failWrites = false;
        final store = ReadingListStore(
          read: (key) async => listKv[key],
          write: (key, value) async {
            if (failWrites) {
              throw StateError('disk full');
            }
            listKv[key] = value;
          },
        );
        final saved = await store.saveEntries([
          ReadingListWorkEntry(
            id: 501,
            title: '滑删测试一',
            sourceHost: 'www.wnacg.buzz',
          ),
          ReadingListWorkEntry(
            id: 502,
            title: '滑删测试二',
            sourceHost: 'www.wnacg.buzz',
          ),
        ]);

        await tester.pumpWidget(
          MaterialApp(home: ReadingListsScreen(storeForTest: store)),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(readingListViewSavedKey(saved.list.id)));
        await tester.pumpAndSettle();

        // 1. Write failure keeps item and shows feedback.
        failWrites = true;
        final swipe501 = find.byKey(
          readingListWorkSwipeKey(saved.list.id, 'www.wnacg.buzz#501'),
        );
        await tester.drag(swipe501, const Offset(-500, 0));
        await tester.pumpAndSettle();
        expect(find.byKey(readingListWorkKey(501)), findsOneWidget);
        expect(find.text('删除失败，请重试'), findsOneWidget);

        // 2. Successful swipe followed immediately by pop before exit animation ends.
        failWrites = false;
        await tester.drag(swipe501, const Offset(-500, 0));
        await tester.pump();
        // Pop immediately while Dismissible exit animation is in flight.
        final navigator = tester.state<NavigatorState>(find.byType(Navigator));
        navigator.pop();
        await tester.pumpAndSettle();

        // Parent row must immediately show 1 work, not stale 2.
        expect(find.textContaining('1 部作品'), findsOneWidget);
        expect(find.textContaining('2 部作品'), findsNothing);

        // 3. Re-open, delete remaining item via button, and undo.
        final viewSavedButton = find.byKey(
          readingListViewSavedKey(saved.list.id),
        );
        ScaffoldMessenger.of(
          tester.element(viewSavedButton),
        ).clearSnackBars();
        await tester.pumpAndSettle();
        await tester.ensureVisible(viewSavedButton);
        await tester.pumpAndSettle();
        await tester.tap(viewSavedButton);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(readingListWorkDeleteKey(502)));
        await tester.pumpAndSettle();
        expect(find.byKey(readingListDetailEmptyKey), findsOneWidget);
        await tester.tap(find.byKey(readingListUndoDeleteKey));
        await tester.pumpAndSettle();
        expect(find.byKey(readingListWorkKey(502)), findsOneWidget);
      },
    );
  });
}
