import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_buckets.dart';
import 'package:wnacg/backend/favorite_import/import_checkpoint.dart';
import 'package:wnacg/backend/favorite_import/import_runner.dart';
import 'package:wnacg/backend/local_backup.dart';
import 'package:wnacg/backend/portable_property_registry.dart';
import 'package:wnacg/backend/storage.dart' as storage;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/share/reading_list_codec.dart';
import 'package:wnacg/lab/share/reading_list_store.dart';
import 'package:wnacg/lab/share/reading_lists_screen.dart';
import 'package:wnacg/lab/shelf/later_controller.dart';
import 'package:wnacg/lab/shelf/shelf_models.dart';
import 'package:wnacg/lab/shelf/shelf_repository.dart';
import 'package:wnacg/lab/shelf/shelf_screen.dart';
import 'package:wnacg/lab/shelf/shelf_store.dart';
import 'package:wnacg/screens/components/images.dart' show ComicImage;
import 'package:wnacg/screens/components/unified_comic_cover.dart';

import 'support/shelf_fakes.dart';

const List<int> _valid1x1PngBytes = <int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
  0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
  0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
  0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
  0x42, 0x60, 0x82,
];

class _MemoryKvStore implements ShelfKvStore {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String> read(String key) async => values[key] ?? '';

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }
}

class _StaticShelfRepository extends FakeShelfRepository {
  _StaticShelfRepository(this.items);

  final List<ShelfItem> items;

  @override
  Future<ShelfSnapshot> load({
    int historyLimit = defaultShelfHistoryLimit,
    bool forceReloadMarkers = false,
  }) async {
    return ShelfSnapshot(
      histories: const <ShelfHistoryRecord>[],
      downloads: const <ShelfDownloadRecord>[],
      markers: <int, ShelfMarker>{
        for (final item in items) item.comicId: item.marker,
      },
      items: items,
      hasMoreHistory: false,
      loadedHistoryLimit: historyLimit,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('External favorite import cover passthrough', () {
    test('ImportCandidate preserves cover and stays backward compatible with legacy JSON', () {
      final legacy = ImportCandidate.fromJson(<String, Object?>{
        'id': 42,
        'title': 'Legacy Work',
        'exact': true,
      });
      expect(legacy, isNotNull);
      expect(legacy!.cover, isEmpty);

      const withCover = ImportCandidate(
        id: 43,
        title: 'New Work',
        exact: true,
        cover: 'https://t1.wnimg2.cfd/data/43.jpg',
      );
      final roundTrip = ImportCandidate.fromJson(withCover.toJson());
      expect(roundTrip, isNotNull);
      expect(roundTrip!.cover, 'https://t1.wnimg2.cfd/data/43.jpg');
    });

    test('matchPending with richSearch carries cover into ImportCandidate', () async {
      const checkpoint = ImportCheckpoint(
        source: 'pica',
        listName: '外部收藏',
        items: <ImportItem>[
          ImportItem(externalId: 'ext-1', title: '春风物语'),
        ],
        pullComplete: true,
      );
      final run = await matchPending(
        checkpoint: checkpoint,
        search: (_) async => const <({int id, String title})>[],
        richSearch: (_) async => const <({int id, String title, String cover})>[
          (
            id: 9001,
            title: '春风物语',
            cover: 'https://t1.wnimg2.cfd/data/9001.jpg',
          ),
        ],
        wait: (_) async {},
      );
      expect(run.paused, isFalse);
      final matched = run.checkpoint.items.single;
      expect(matched.phase, ImportItemPhase.high);
      expect(matched.wnacgId, 9001);
      expect(matched.candidates.single.cover, 'https://t1.wnimg2.cfd/data/9001.jpg');
    });
  });

  group('Read Later cover persistence and online rendering', () {
    test('ShelfLaterController persists normalized coverSnapshot and clears on removal', () async {
      final kv = _MemoryKvStore();
      final store = ShelfMarkerStore(kv: kv, nowMs: () => 1700000000000);
      final controller = ShelfLaterController(store: store);

      const comic = ComicSimple(
        id: 501,
        cover: '//t1.wnimg2.cfd/data/501.jpg',
        title: '稍后再看测试',
        favouriteId: 0,
      );

      final added = await controller.toggleLater(comic);
      expect(added.isLater, isTrue);
      expect(
        added.currentMarker.coverSnapshot,
        'https://t1.wnimg2.cfd/data/501.jpg',
      );

      final merged = mergeShelfItems(
        histories: const <ShelfHistoryRecord>[],
        downloads: const <ShelfDownloadRecord>[],
        markers: added.markers,
      );
      expect(merged.single.coverUrl, 'https://t1.wnimg2.cfd/data/501.jpg');

      final removed = await controller.toggleLater(comic);
      expect(removed.isLater, isFalse);
      expect(removed.currentMarker.coverSnapshot, isEmpty);
    });

    testWidgets('ShelfScreen(laterOnly: true) renders ComicImage for online Read Later cover', (
      tester,
    ) async {
      final hydrator = UnifiedCoverHydrator(
        activeHostProvider: () => 'https://www.wn01.cc',
        localLookup: (_) async => null,
        remoteFetcher: (_, _) async => null,
      );
      final repo = _StaticShelfRepository(<ShelfItem>[
        const ShelfItem(
          comicId: 601,
          title: '在线稍后再看作品',
          coverUrl: 'https://t1.wnimg2.cfd/data/601.jpg',
          localCoverPath: '',
          hasLocalCover: false,
          history: null,
          download: null,
          marker: ShelfMarker(
            readLater: true,
            titleSnapshot: '在线稍后再看作品',
            coverSnapshot: 'https://t1.wnimg2.cfd/data/601.jpg',
            updatedAt: 1700000000000,
          ),
          readingState: ShelfReadingState.unknown,
          downloadState: ShelfDownloadState.none,
          classificationBasis: '仅保留本地标记',
        ),
      ]);

      await tester.pumpWidget(
        MaterialApp(
          home: ShelfScreen(
            laterOnly: true,
            repositoryForTest: repo,
            coverHydratorForTest: hydrator,
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      final imageFinder = find.byType(ComicImage);
      expect(imageFinder, findsOneWidget);
      final comicImage = tester.widget<ComicImage>(imageFinder);
      expect(comicImage.url, 'https://t1.wnimg2.cfd/data/601.jpg');
    });
  });

  group('UnifiedComicCover normalization, local priority, and bounded lazy hydration', () {
    test('normalizeCoverUrlForActiveHost normalizes schemes and flags stale mirror hosts', () {
      final protocolRelative = normalizeCoverUrlForActiveHost(
        '//t1.wnimg2.cfd/data/1.jpg',
        activeHost: 'https://www.wn01.cc',
      );
      expect(protocolRelative.needsRefresh, isFalse);
      expect(protocolRelative.normalizedUrl, 'https://t1.wnimg2.cfd/data/1.jpg');

      final siteRelative = normalizeCoverUrlForActiveHost(
        '/data/2.jpg',
        activeHost: 'https://www.wn01.cc',
      );
      expect(siteRelative.needsRefresh, isFalse);
      expect(siteRelative.normalizedUrl, 'https://www.wn01.cc/data/2.jpg');

      final staleMirror = normalizeCoverUrlForActiveHost(
        'https://t1.oldmirror.example/data/3.jpg',
        activeHost: 'https://www.wn01.cc',
      );
      expect(staleMirror.needsRefresh, isTrue);
      expect(staleMirror.normalizedUrl, isEmpty);
    });

    test('UnifiedCoverHydrator caps concurrency at 2, deduplicates, and backs off failures', () async {
      var inFlight = 0;
      var maxObserved = 0;
      var fetchCalls = 0;
      final gates = <int, Completer<String?>>{
        1: Completer<String?>(),
        2: Completer<String?>(),
        3: Completer<String?>(),
      };
      var now = DateTime(2027, 1, 1, 12, 0, 0);
      final hydrator = UnifiedCoverHydrator(
        maxConcurrent: 2,
        activeHostProvider: () => 'https://www.wn01.cc',
        remoteFetcher: (comicId, _) async {
          fetchCalls++;
          inFlight++;
          if (inFlight > maxObserved) maxObserved = inFlight;
          try {
            return await gates[comicId]!.future;
          } finally {
            inFlight--;
          }
        },
        now: () => now,
      );

      final f1a = hydrator.hydrateRemote(1);
      final f1b = hydrator.hydrateRemote(1); // deduplicated
      final f2 = hydrator.hydrateRemote(2);
      final f3 = hydrator.hydrateRemote(3);

      await Future<void>.delayed(Duration.zero);
      expect(maxObserved, 2);
      expect(fetchCalls, 2);

      gates[1]!.complete('https://t1.wnimg2.cfd/data/1.jpg');
      gates[2]!.complete(null); // fail -> triggers backoff
      gates[3]!.complete('https://t1.wnimg2.cfd/data/3.jpg');

      expect(await f1a, 'https://t1.wnimg2.cfd/data/1.jpg');
      expect(await f1b, 'https://t1.wnimg2.cfd/data/1.jpg');
      expect(await f2, isNull);
      expect(await f3, 'https://t1.wnimg2.cfd/data/3.jpg');
      expect(fetchCalls, 3);

      // Failed comicId=2 is skipped during backoff window.
      expect(await hydrator.hydrateRemote(2), isNull);
      expect(fetchCalls, 3);

      // Cached comicId=1 hits memory cache without another remote call.
      expect(await hydrator.hydrateRemote(1), 'https://t1.wnimg2.cfd/data/1.jpg');
      expect(fetchCalls, 3);
    });

    test('UnifiedCoverHydrator cancels queued jobs when waiters detach and evicts oldest on overflow', () async {
      final fetchedIds = <int>[];
      final gates = <int, Completer<String?>>{
        for (var id = 1; id <= 6; id++) id: Completer<String?>(),
      };
      final hydrator = UnifiedCoverHydrator(
        maxConcurrent: 1,
        maxQueued: 2,
        activeHostProvider: () => 'https://www.wn01.cc',
        remoteFetcher: (comicId, _) {
          fetchedIds.add(comicId);
          return gates[comicId]!.future;
        },
      );

      // id=1 starts immediately and occupies the single active slot.
      final t1 = hydrator.requestRemote(1);
      // id=2 and id=3 fill maxQueued=2; id=3 has two waiters.
      final t2 = hydrator.requestRemote(2);
      final t3a = hydrator.requestRemote(3);
      final t3b = hydrator.requestRemote(3);
      expect(hydrator.queuedCountForTest, 2);

      // Cancelling only one waiter for id=3 keeps it queued; cancelling t2 removes id=2 immediately.
      t3a.cancel();
      t2.cancel();
      expect(await t2.future, isNull);
      expect(hydrator.queuedCountForTest, 1);

      // Enqueue id=4 and id=5 -> overflows maxQueued=2 and evicts oldest queued (id=3).
      final t4 = hydrator.requestRemote(4);
      final t5 = hydrator.requestRemote(5);
      expect(await t3b.future, isNull);
      expect(hydrator.queuedCountForTest, 2);

      // Release active and remaining queued jobs; id=2 (cancelled) and id=3 (evicted) must never fetch.
      gates[1]!.complete('https://t1.wnimg2.cfd/data/1.jpg');
      gates[4]!.complete('https://t1.wnimg2.cfd/data/4.jpg');
      gates[5]!.complete('https://t1.wnimg2.cfd/data/5.jpg');

      expect(await t1.future, 'https://t1.wnimg2.cfd/data/1.jpg');
      expect(await t4.future, 'https://t1.wnimg2.cfd/data/4.jpg');
      expect(await t5.future, 'https://t1.wnimg2.cfd/data/5.jpg');
      expect(fetchedIds, <int>[1, 4, 5]);
    });

    testWidgets('UnifiedComicCover cancels queued hydration on dispose/scroll so visible destination cards load', (
      tester,
    ) async {
      final fetchedIds = <int>[];
      final gates = <int, Completer<String?>>{};
      final hydrator = UnifiedCoverHydrator(
        maxConcurrent: 1,
        maxQueued: 2,
        activeHostProvider: () => 'https://www.wn01.cc',
        localLookup: (_) async => null,
        remoteFetcher: (comicId, _) {
          fetchedIds.add(comicId);
          return gates.putIfAbsent(comicId, Completer<String?>.new).future;
        },
      );

      // Mount 3 covers: id=10 starts fetching, id=11 and id=12 are queued.
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: <Widget>[
                UnifiedComicCover(
                  comicId: 10,
                  width: 52,
                  height: 70,
                  enableLocalDbLookup: false,
                  hydrator: hydrator,
                ),
                UnifiedComicCover(
                  comicId: 11,
                  width: 52,
                  height: 70,
                  enableLocalDbLookup: false,
                  hydrator: hydrator,
                ),
                UnifiedComicCover(
                  comicId: 12,
                  width: 52,
                  height: 70,
                  enableLocalDbLookup: false,
                  hydrator: hydrator,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      expect(fetchedIds, <int>[10]);
      expect(hydrator.queuedCountForTest, 2);

      // Simulate rapid scroll away: dispose 10/11/12 and mount destination card id=200.
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: UnifiedComicCover(
              comicId: 200,
              width: 52,
              height: 70,
              enableLocalDbLookup: false,
              hydrator: hydrator,
            ),
          ),
        ),
      );
      await tester.pump();

      // Queued 11 and 12 were cancelled on dispose; only id=200 remains queued behind in-flight 10.
      expect(hydrator.queuedCountForTest, 1);

      gates[10]!.complete('https://t1.wnimg2.cfd/data/10.jpg');
      await tester.pump();
      expect(fetchedIds, <int>[10, 200]);

      gates[200]!.complete('https://t1.wnimg2.cfd/data/200.jpg');
      await tester.pump();
      await tester.pump();

      final image = tester.widget<ComicImage>(find.byType(ComicImage));
      expect(image.url, 'https://t1.wnimg2.cfd/data/200.jpg');
    });

    testWidgets('UnifiedComicCover prefers local downloaded file over online URL', (
      tester,
    ) async {
      final tempDir = Directory.systemTemp.createTempSync('wnacg_ucover_');
      addTearDown(() {
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      });
      final localFile = File('${tempDir.path}/cover.png')
        ..writeAsBytesSync(_valid1x1PngBytes);

      var remoteCalls = 0;
      final hydrator = UnifiedCoverHydrator(
        activeHostProvider: () => 'https://www.wn01.cc',
        remoteFetcher: (_, _) async {
          remoteCalls++;
          return 'https://t1.wnimg2.cfd/data/77.jpg';
        },
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: UnifiedComicCover(
              comicId: 77,
              coverUrl: 'https://t1.wnimg2.cfd/data/77.jpg',
              localCoverPath: localFile.path,
              width: 52,
              height: 70,
              hydrator: hydrator,
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.byType(Image), findsOneWidget);
      expect(find.byType(ComicImage), findsNothing);
      expect(remoteCalls, 0);
    });

    testWidgets('ReadingListsScreen lazily hydrates missing/stale covers and writes back to store', (
      tester,
    ) async {
      final kv = <String, String>{};
      final store = ReadingListStore(
        read: (key) async => kv[key],
        write: (key, value) async => kv[key] = value,
      );
      await store.saveEntries(
        <ReadingListWorkEntry>[
          ReadingListWorkEntry(
            id: 801,
            title: '外部导入无封面作品',
            cover: '',
            sourceHost: 'www.wn01.cc',
          ),
          ReadingListWorkEntry(
            id: 802,
            title: '旧镜像域名封面作品',
            cover: 'https://t1.oldmirror.example/data/802.jpg',
            sourceHost: 'www.wn01.cc',
          ),
        ],
        name: '外部收藏',
        sourceKind: 'favorite_import',
      );

      final hydrator = UnifiedCoverHydrator(
        activeHostProvider: () => 'https://www.wn01.cc',
        localLookup: (_) async => null,
        remoteFetcher: (comicId, _) async =>
            'https://t1.wnimg2.cfd/data/$comicId.jpg',
      );

      await tester.pumpWidget(
        MaterialApp(
          home: ReadingListsScreen(
            storeForTest: store,
            coverHydratorForTest: hydrator,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('外部收藏'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump();

      final comicImages = tester
          .widgetList<ComicImage>(find.byType(ComicImage))
          .map((w) => w.url)
          .toSet();
      expect(
        comicImages,
        containsAll(<String>[
          'https://t1.wnimg2.cfd/data/801.jpg',
          'https://t1.wnimg2.cfd/data/802.jpg',
        ]),
      );

      final reloaded = await store.load();
      final byId = <int, String>{
        for (final item in reloaded.single.items) item.id: item.cover,
      };
      expect(byId[801], 'https://t1.wnimg2.cfd/data/801.jpg');
      expect(byId[802], 'https://t1.wnimg2.cfd/data/802.jpg');
    });
  });

  group('Local backup and Cloud Sync cover metadata preservation', () {
    test('LocalBackupEngine exports and restores reading list meta and shelf cover snapshots', () async {
      final tempDir = await Directory.systemTemp.createTemp('wnacg_bk_meta_');
      try {
        await storage.initStorage(root: tempDir.path);
        const engine = LocalBackupEngine();

        await storage.writeProperty(
          portableListsKey,
          jsonEncode(<String, Object?>{
            'v': 1,
            'lists': <Map<String, Object?>>[
              <String, Object?>{
                'id': 'rl_1',
                'name': '外部收藏',
                'works': encodeReadingList(const <SharedWork>[
                  SharedWork(id: 301, title: '作品301'),
                ]),
              },
            ],
          }),
        );
        await storage.writeProperty(
          cloudSyncListsMetaKey,
          jsonEncode(<String, Object?>{
            'v': 1,
            'lists': <String, Object?>{
              'rl_1': <String, Object?>{
                'works': <String, Object?>{
                  '301': <String, Object?>{
                    'c': 'https://t1.wnimg2.cfd/data/301.jpg',
                  },
                },
              },
            },
          }),
        );
        await storage.writeProperty(
          portableShelfKey,
          jsonEncode(<String, Object?>{
            'v': 1,
            'items': <String, Object?>{
              '302': <String, Object?>{
                'rl': true,
                'la': 1700000000000,
                't': '稍后再看302',
                'c': 'https://t1.wnimg2.cfd/data/302.jpg',
                'at': 1700000000000,
              },
            },
          }),
        );

        final exported = await engine.exportBackup(
          categories: const <LocalBackupCategory>{
            LocalBackupCategory.readingLists,
            LocalBackupCategory.shelfMarkers,
          },
        );

        // Clear local properties then restore from backup bytes.
        await storage.writeProperty(portableListsKey, '');
        await storage.writeProperty(cloudSyncListsMetaKey, '');
        await storage.writeProperty(portableShelfKey, '');

        final preview = await engine.previewBackup(exported);
        await engine.restoreBackup(
          preview,
          confirmed: true,
          categories: const <LocalBackupCategory>{
            LocalBackupCategory.readingLists,
            LocalBackupCategory.shelfMarkers,
          },
        );

        final restoredMeta = await storage.readProperty(cloudSyncListsMetaKey);
        final restoredShelf = await storage.readProperty(portableShelfKey);
        expect(restoredMeta, contains('https://t1.wnimg2.cfd/data/301.jpg'));
        expect(restoredShelf, contains('https://t1.wnimg2.cfd/data/302.jpg'));
      } finally {
        await storage.closeStorage();
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      }
    });

    test('Cloud Sync merges missing cover field from remote into local list meta and shelf', () {
      final encoded = encodeReadingList(const <SharedWork>[
        SharedWork(id: 401, title: '作品401'),
      ]);
      final localLists = <String, Object?>{
        'v': 1,
        'lists': <Map<String, Object?>>[
          <String, Object?>{'id': 'rl_sync', 'name': '同步清单', 'works': encoded},
        ],
        'meta': <String, Object?>{
          'v': 1,
          'lists': <String, Object?>{
            'rl_sync': <String, Object?>{
              'works': <String, Object?>{
                '401': <String, Object?>{'b': '外部收藏'},
              },
            },
          },
        },
      };
      final remoteLists = <String, Object?>{
        'v': 1,
        'lists': <Map<String, Object?>>[
          <String, Object?>{'id': 'rl_sync', 'name': '同步清单', 'works': encoded},
        ],
        'meta': <String, Object?>{
          'v': 1,
          'lists': <String, Object?>{
            'rl_sync': <String, Object?>{
              'works': <String, Object?>{
                '401': <String, Object?>{
                  'c': 'https://t1.wnimg2.cfd/data/401.jpg',
                },
              },
            },
          },
        },
      };

      final mergedLists = mergeCloudSyncBucket(
        'lists',
        localLists,
        remoteLists,
      );
      final metaLists =
          (mergedLists.document['meta'] as Map)['lists'] as Map;
      final work401 =
          ((metaLists['rl_sync'] as Map)['works'] as Map)['401'] as Map;
      expect(work401['c'], 'https://t1.wnimg2.cfd/data/401.jpg');
      expect(work401['b'], '外部收藏');

      final mergedShelf = mergeCloudSyncBucket(
        'shelf',
        <String, Object?>{
          'v': 1,
          'items': <String, Object?>{
            '402': <String, Object?>{
              'rl': true,
              'la': 1700000002000,
              't': '作品402',
              'at': 1700000002000,
            },
          },
        },
        <String, Object?>{
          'v': 1,
          'items': <String, Object?>{
            '402': <String, Object?>{
              'rl': true,
              'la': 1700000001000,
              't': '作品402',
              'c': 'https://t1.wnimg2.cfd/data/402.jpg',
              'at': 1700000001000,
            },
          },
        },
      );
      final shelf402 =
          (mergedShelf.document['items'] as Map)['402'] as Map;
      expect(shelf402['c'], 'https://t1.wnimg2.cfd/data/402.jpg');
    });
  });
}
