import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/lab/share/reading_list_codec.dart';
import 'package:wnacg/lab/share/reading_list_store.dart';

void main() {
  late Map<String, String> kv;
  late ReadingListStore store;

  ReadingListStore buildStore() => ReadingListStore(
    read: (key) async => kv[key],
    write: (key, value) async {
      kv[key] = value;
    },
  );

  ReadingListStore buildEmptyStringStore() => ReadingListStore(
    read: (key) async => kv[key] ?? '',
    write: (key, value) async {
      kv[key] = value;
    },
  );

  SharedWork work(int id, [String? title]) =>
      SharedWork(id: id, title: title ?? '作品 $id');

  setUp(() {
    kv = <String, String>{};
    store = buildStore();
  });

  test(
    'save stores deduped works under scoped key with default name',
    () async {
      final saved = await store.save([
        work(2, 'B'),
        work(1, 'A'),
        work(2, 'B'),
      ]);

      expect(saved.id, isNotEmpty);
      expect(saved.name, isNotEmpty);
      expect(saved.works.map((item) => item.id).toList(), [2, 1]);
      expect(kv.keys.toList(), [ReadingListStore.storageKey]);
      expect(() => saved.works.add(work(3)), throwsA(isA<UnsupportedError>()));

      final loaded = await store.load();
      expect(loaded, hasLength(1));
      expect(loaded.single.id, saved.id);
      expect(loaded.single.name, saved.name);
      expect(loaded.single.works.map((item) => item.id).toList(), [2, 1]);
      expect(loaded.single.works.map((item) => item.title).toList(), [
        'B',
        'A',
      ]);
    },
  );

  test('save validates names and generates distinct defaults', () async {
    final first = await store.save([work(1)]);
    final second = await store.save([work(2)]);
    expect(first.name, isNot(second.name));

    final named = await store.save([work(3)], name: '  我的列表  ');
    expect(named.name, '我的列表');

    await expectLater(
      store.save([work(4)], name: '   '),
      throwsA(isA<FormatException>()),
    );
    await expectLater(
      store.save([
        work(5),
      ], name: List.filled(ReadingListStore.maxNameLength + 1, 'x').join()),
      throwsA(isA<FormatException>()),
    );
    await expectLater(
      store.save([work(6)], name: 'a\nb'),
      throwsA(isA<FormatException>()),
    );
    expect((await store.load()).map((item) => item.name).toSet(), {
      first.name,
      second.name,
      '我的列表',
    });
  });

  test('re-saving same works dedupes and renames in place', () async {
    final first = await store.save([work(1), work(2)], name: 'A');
    final again = await store.save([work(1), work(2)]);
    expect(again.id, first.id);
    expect(again.name, 'A');

    final renamed = await store.save([work(1), work(2)], name: 'B');
    expect(renamed.id, first.id);
    expect(renamed.name, 'B');

    final loaded = await store.load();
    expect(loaded, hasLength(1));
    expect(loaded.single.name, 'B');
  });

  test('operations serialize across instances without lost updates', () async {
    final other = buildStore();
    await Future.wait([
      for (var i = 1; i <= 8; i++)
        (i.isEven ? store : other).save([work(i)], name: 'L$i'),
    ]);
    final loaded = await store.load();
    expect(loaded, hasLength(8));
    expect(loaded.map((item) => item.name).toSet(), {
      for (var i = 1; i <= 8; i++) 'L$i',
    });

    final duplicate = await Future.wait([
      store.save([work(99)]),
      other.save([work(99)]),
    ]);
    expect(duplicate[0].id, duplicate[1].id);
    expect(await store.load(), hasLength(9));
  });

  test('remove deletes one list and missing ids are a no-op', () async {
    final a = await store.save([work(1)], name: 'A');
    final b = await store.save([work(2)], name: 'B');

    await store.remove(a.id);
    expect((await store.load()).map((item) => item.id).toList(), [b.id]);

    await store.remove('missing-id');
    expect((await store.load()).map((item) => item.id).toList(), [b.id]);
  });

  test('corrupt stored data throws and is never overwritten', () async {
    const corrupt = '{broken';
    kv[ReadingListStore.storageKey] = corrupt;

    await expectLater(store.load(), throwsA(isA<FormatException>()));
    await expectLater(store.save([work(1)]), throwsA(isA<FormatException>()));
    await expectLater(
      store.remove('anything'),
      throwsA(isA<FormatException>()),
    );
    expect(kv[ReadingListStore.storageKey], corrupt);
  });

  test('invalid stored works are rejected without overwrite', () async {
    const corrupt =
        '{"v":1,"lists":[{"id":"x","name":"n","works":"WNACG1:%%%"}]}';
    kv[ReadingListStore.storageKey] = corrupt;

    await expectLater(store.load(), throwsA(isA<FormatException>()));
    await expectLater(store.save([work(1)]), throwsA(isA<FormatException>()));
    expect(kv[ReadingListStore.storageKey], corrupt);
  });

  test('empty-string missing property is first use, not corruption', () async {
    expect(await buildEmptyStringStore().load(), isEmpty);

    final saved = await buildEmptyStringStore().save([
      work(1),
      work(2),
    ], name: 'first');
    final reloaded = await buildEmptyStringStore().load();
    expect(reloaded, hasLength(1));
    expect(reloaded.single.id, saved.id);
    expect(reloaded.single.name, 'first');
    expect(reloaded.single.works.map((item) => item.id).toList(), [1, 2]);

    await buildEmptyStringStore().remove(saved.id);
    expect(await buildEmptyStringStore().load(), isEmpty);
  });

  test(
    'whitespace-only stored payload is corrupt and not overwritten',
    () async {
      const corrupt = '   \n';
      kv[ReadingListStore.storageKey] = corrupt;

      await expectLater(store.load(), throwsA(isA<FormatException>()));
      await expectLater(store.save([work(1)]), throwsA(isA<FormatException>()));
      await expectLater(
        store.remove('anything'),
        throwsA(isA<FormatException>()),
      );
      expect(kv[ReadingListStore.storageKey], corrupt);
    },
  );

  test('invalid and over-limit inputs fail without writing', () async {
    await expectLater(
      store.save(<SharedWork>[]),
      throwsA(isA<FormatException>()),
    );
    expect(kv, isEmpty);

    final tooMany = [for (var i = 1; i <= maxSharedWorks + 1; i++) work(i)];
    await expectLater(store.save(tooMany), throwsA(isA<FormatException>()));
    expect(kv, isEmpty);
  });

  test('list count cap fails explicitly and keeps existing lists', () async {
    for (var i = 0; i < ReadingListStore.maxSavedLists; i++) {
      await store.save([work(i + 1)], name: 'L$i');
    }
    final before = kv[ReadingListStore.storageKey];
    await expectLater(
      store.save([work(ReadingListStore.maxSavedLists + 1)], name: 'overflow'),
      throwsA(isA<FormatException>()),
    );
    expect(kv[ReadingListStore.storageKey], before);
    expect(await store.load(), hasLength(ReadingListStore.maxSavedLists));
  });

  group('local reading list CRUD extensions', () {
    test(
      'createEmptyList persists empty list across reload and validates name',
      () async {
        final created = await store.createEmptyList('  待读精选  ');
        expect(created.id, isNotEmpty);
        expect(created.name, '待读精选');
        expect(created.works, isEmpty);

        final reloaded = await buildStore().load();
        expect(reloaded, hasLength(1));
        expect(reloaded.single.id, created.id);
        expect(reloaded.single.name, '待读精选');
        expect(reloaded.single.works, isEmpty);

        await expectLater(
          store.createEmptyList('   '),
          throwsA(isA<FormatException>()),
        );
        await expectLater(
          store.createEmptyList(
            List.filled(ReadingListStore.maxNameLength + 1, 'a').join(),
          ),
          throwsA(isA<FormatException>()),
        );
        await expectLater(
          store.createEmptyList('bad\nname'),
          throwsA(isA<FormatException>()),
        );
      },
    );

    test(
      'createEmptyList respects maxSavedLists and refuses corrupt KV',
      () async {
        for (var i = 0; i < ReadingListStore.maxSavedLists; i++) {
          await store.createEmptyList('Empty $i');
        }
        final before = kv[ReadingListStore.storageKey];
        await expectLater(
          store.createEmptyList('Overflow'),
          throwsA(isA<FormatException>()),
        );
        expect(kv[ReadingListStore.storageKey], before);

        kv[ReadingListStore.storageKey] = '{corrupt';
        await expectLater(
          store.createEmptyList('Safe'),
          throwsA(isA<FormatException>()),
        );
        expect(kv[ReadingListStore.storageKey], '{corrupt');
      },
    );

    test(
      'renameList updates name while preserving works and rejects missing id',
      () async {
        final saved = await store.save([
          work(10, '甲'),
          work(20, '乙'),
        ], name: '旧名');
        final renamed = await store.renameList(saved.id, '  新名称  ');
        expect(renamed.id, saved.id);
        expect(renamed.name, '新名称');
        expect(renamed.works.map((w) => w.id).toList(), [10, 20]);

        final reloaded = await buildStore().load();
        expect(reloaded.single.name, '新名称');
        expect(reloaded.single.works.map((w) => w.title).toList(), ['甲', '乙']);

        await expectLater(
          store.renameList('missing-id', '新名称'),
          throwsA(isA<FormatException>()),
        );
        await expectLater(
          store.renameList(saved.id, '  '),
          throwsA(isA<FormatException>()),
        );
      },
    );

    test(
      'reorderLists persists exact order and rejects invalid permutations',
      () async {
        final a = await store.createEmptyList('A');
        final b = await store.save([work(1)], name: 'B');
        final c = await store.save([work(2)], name: 'C');
        // Default order is newest-first: [c, b, a].
        final reordered = await store.reorderLists([a.id, c.id, b.id]);
        expect(reordered.map((l) => l.id).toList(), [a.id, c.id, b.id]);

        final reloaded = await buildStore().load();
        expect(reloaded.map((l) => l.id).toList(), [a.id, c.id, b.id]);

        await expectLater(
          store.reorderLists([a.id, b.id]),
          throwsA(isA<FormatException>()),
        );
        await expectLater(
          store.reorderLists([a.id, a.id, b.id]),
          throwsA(isA<FormatException>()),
        );
        await expectLater(
          store.reorderLists([a.id, b.id, 'unknown']),
          throwsA(isA<FormatException>()),
        );
      },
    );

    test('reorderWorks persists exact order and preserves metadata', () async {
      const w1 = SharedWork(
        id: 101,
        title: '作品101',
        sourceHost: 'https://www.wnacg.buzz',
      );
      const w2 = SharedWork(
        id: 202,
        title: '作品202',
        sourceHost: 'https://www.wnacg.buzz',
      );
      const w3 = SharedWork(id: 303, title: '作品303');
      final saved = await store.save(const [w1, w2, w3], name: '排序清单');

      final updated = await store.reorderWorks(saved.id, [
        w3.compositeKey,
        w1.compositeKey,
        w2.compositeKey,
      ]);
      expect(updated.works.map((w) => w.id).toList(), [303, 101, 202]);
      expect(updated.works[1].sourceHost, 'www.wnacg.buzz');

      final reloaded = await buildStore().load();
      expect(reloaded.single.works.map((w) => w.id).toList(), [303, 101, 202]);

      await expectLater(
        store.reorderWorks('missing', [
          w3.compositeKey,
          w1.compositeKey,
          w2.compositeKey,
        ]),
        throwsA(isA<FormatException>()),
      );
    });

    test(
      'addWorkToList appends new work, deduplicates compatible host, and guards corrupt KV',
      () async {
        final list = await store.createEmptyList('手动清单');

        final afterFirst = await store.addWorkToList(
          list.id,
          ReadingListWorkEntry(id: 501, title: '初始标题'),
        );
        expect(afterFirst.list.works.map((w) => w.id).toList(), [501]);

        // Adding the same ID with compatible host enriches metadata without duplicating.
        final afterDedup = await store.addWorkToList(
          list.id,
          ReadingListWorkEntry(
            id: 501,
            title: '初始标题',
            sourceHost: 'https://www.wnacg.buzz',
          ),
        );
        expect(afterDedup.list.works, hasLength(1));
        expect(afterDedup.list.works.single.sourceHost, 'www.wnacg.buzz');

        final afterSecond = await store.addWorkToList(
          list.id,
          ReadingListWorkEntry(id: 502, title: '第二部'),
        );
        expect(afterSecond.list.works.map((w) => w.id).toList(), [501, 502]);

        await expectLater(
          store.addWorkToList(
            'missing-id',
            ReadingListWorkEntry(id: 503, title: 'X'),
          ),
          throwsA(isA<FormatException>()),
        );

        kv[ReadingListStore.storageKey] = '{broken';
        await expectLater(
          store.addWorkToList(
            list.id,
            ReadingListWorkEntry(id: 504, title: 'Y'),
          ),
          throwsA(isA<FormatException>()),
        );
        expect(kv[ReadingListStore.storageKey], '{broken');
      },
    );
  });

  group('raw-keyed in-memory cache and parallel load', () {
    test(
      'reuses cached entries across repeated load, loadSavedWorkIds, and addWorkToList without redundant decodes',
      () async {
        // Seed KV via a separate writer store so the reader store starts cold.
        final writer = buildStore();
        final list1 = await writer.save([
          work(1, 'A'),
          work(2, 'B'),
        ], name: 'L1');
        await writer.save([work(3, 'C')], name: 'L2');

        final reader = buildStore();
        expect(reader.decodeCallCountForTest, 0);

        // Cold load decodes the two stored lists once.
        final firstLoad = await reader.load();
        expect(firstLoad, hasLength(2));
        expect(reader.decodeCallCountForTest, 2);
        expect(
          () => firstLoad.add(firstLoad.first),
          throwsA(isA<UnsupportedError>()),
        );

        // Warm load hits the cache without decoding again.
        final secondLoad = await reader.load();
        expect(identical(secondLoad, firstLoad), isTrue);
        expect(reader.decodeCallCountForTest, 2);

        // Repeated loadSavedWorkIds hits the entries/meta cache and per-host cache.
        final ids1 = await reader.loadSavedWorkIds();
        final ids2 = await reader.loadSavedWorkIds();
        expect(ids1.ids, equals(<int>{1, 2, 3}));
        expect(identical(ids2, ids1), isTrue);
        expect(() => ids1.ids.add(999), throwsA(isA<UnsupportedError>()));
        expect(reader.decodeCallCountForTest, 2);

        // addWorkToList uses cached entries + single-pass encode and updates
        // the cache in place so subsequent reads also require zero decodes.
        final added = await reader.addWorkToList(
          list1.id,
          ReadingListWorkEntry(id: 4, title: 'D'),
        );
        expect(added.addedCount, 1);
        expect(reader.decodeCallCountForTest, 2);

        final afterAddLoad = await reader.load();
        expect(
          afterAddLoad
              .firstWhere((l) => l.id == list1.id)
              .works
              .map((w) => w.id),
          [1, 2, 4],
        );
        final afterAddIds = await reader.loadSavedWorkIds();
        expect(afterAddIds.ids, equals(<int>{1, 2, 3, 4}));
        expect(reader.decodeCallCountForTest, 2);
      },
    );

    test(
      'invalidates cache on external KV overwrite to valid or corrupt JSON without overwriting corrupt data',
      () async {
        final saved = await store.save([work(10, 'Initial')], name: 'Primary');
        final initialLoad = await store.load();
        expect(initialLoad.single.works.map((w) => w.id), [10]);
        final initialDecodes = store.decodeCallCountForTest;

        // Externally overwrite storage with new valid JSON (simulating sync/backup).
        final externalPayload = jsonEncode(<String, Object>{
          'v': 1,
          'lists': <Map<String, String>>[
            <String, String>{
              'id': saved.id,
              'name': 'Synced',
              'works': encodeReadingList(const <SharedWork>[
                SharedWork(id: 20, title: 'Synced Work'),
              ]),
            },
          ],
        });
        kv[ReadingListStore.storageKey] = externalPayload;

        final syncedLoad = await store.load();
        expect(syncedLoad.single.name, 'Synced');
        expect(syncedLoad.single.works.map((w) => w.id), [20]);
        expect(store.decodeCallCountForTest, initialDecodes + 1);

        final syncedIds = await store.loadSavedWorkIds();
        expect(syncedIds.ids, equals(<int>{20}));
        expect(store.decodeCallCountForTest, initialDecodes + 1);

        // Externally corrupt primary storage -> must throw without overwriting.
        const corrupt = '{externally-corrupted';
        kv[ReadingListStore.storageKey] = corrupt;
        await expectLater(store.load(), throwsA(isA<FormatException>()));
        await expectLater(
          store.loadSavedWorkIds(),
          throwsA(isA<FormatException>()),
        );
        expect(kv[ReadingListStore.storageKey], corrupt);
      },
    );

    test('load overlaps primary and metadata reads concurrently', () async {
      final entriesGate = Completer<String?>();
      final metaGate = Completer<String?>();
      final startedKeys = <String>[];

      final concurrentStore = ReadingListStore(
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

      final loadFuture = concurrentStore.load();
      await Future<void>.delayed(Duration.zero);

      expect(
        startedKeys,
        containsAll(<String>[
          ReadingListStore.storageKey,
          ReadingListStore.metaStorageKey,
        ]),
      );

      entriesGate.complete(null);
      metaGate.complete(null);
      expect(await loadFuture, isEmpty);
    });

    test('cache state is isolated per ReadingListStore instance', () async {
      final storeA = buildStore();
      final storeB = buildStore();

      await storeA.save([work(7, 'Seven')], name: 'A');
      expect(storeA.decodeCallCountForTest, 0);
      expect(storeB.decodeCallCountForTest, 0);

      final loadedA = await storeA.load();
      expect(loadedA, hasLength(1));
      expect(storeA.decodeCallCountForTest, 0);

      // storeB has its own cold cache and decodes from KV independently.
      final loadedB = await storeB.load();
      expect(loadedB, hasLength(1));
      expect(storeB.decodeCallCountForTest, 1);
    });

    test(
      'revisionListenable increments on mutations and ignores read-only/no-op calls',
      () async {
        final observed = <int>[];
        void listener() => observed.add(store.revisionListenable.value);
        store.revisionListenable.addListener(listener);
        addTearDown(() => store.revisionListenable.removeListener(listener));

        expect(store.revision, 0);
        await store.load();
        expect(store.revision, 0);
        expect(observed, isEmpty);

        final created = await store.createEmptyList('清单 A');
        expect(store.revision, 1);

        final added = await store.addWorkToList(
          created.id,
          ReadingListWorkEntry(id: 101, title: '作品 101'),
        );
        expect(store.revision, 2);

        // No-op rename with same name does not increment.
        await store.renameList(created.id, '清单 A');
        expect(store.revision, 2);

        await store.renameList(created.id, '清单 A2');
        expect(store.revision, 3);

        final second = await store.save([work(202, '作品 202')], name: '清单 B');
        expect(store.revision, 4);

        // No-op re-save of identical works with no rename does not increment.
        await store.save([work(202, '作品 202')]);
        expect(store.revision, 4);

        await store.reorderLists(<String>[second.id, created.id]);
        expect(store.revision, 5);

        await store.addWorkToList(
          created.id,
          ReadingListWorkEntry(id: 102, title: '作品 102'),
        );
        expect(store.revision, 6);

        await store.reorderWorks(created.id, <String>['102', '101']);
        expect(store.revision, 7);

        final removed = await store.removeWork(created.id, 101);
        expect(removed, isNotNull);
        expect(store.revision, 8);

        // Removing a missing work is a no-op.
        expect(await store.removeWork(created.id, 999999), isNull);
        expect(store.revision, 8);

        await store.restoreWork(created.id, removed!.removed);
        expect(store.revision, 9);

        await store.saveEntries(<ReadingListWorkEntry>[
          ReadingListWorkEntry(id: 303, title: '推荐作品'),
        ], name: '推荐保存');
        expect(store.revision, 10);

        await store.remove(second.id);
        expect(store.revision, 11);

        // Removing a missing list is a no-op.
        await store.remove('nonexistent_id');
        expect(store.revision, 11);

        expect(observed, <int>[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]);
        expect(added.list.works, hasLength(1));
      },
    );
  });

  group('helper extraction invariants: metadata, reorder, and total cap', () {
    test(
      'metadata write errors propagate strictly in removeWork, restoreWork, and reorderWorks but are captured softly in saveEntries and addWorkToList',
      () async {
        Object? metaWriteFailure;
        final failingMetaStore = ReadingListStore(
          read: (key) async => kv[key],
          write: (key, value) async {
            if (key == ReadingListStore.metaStorageKey &&
                metaWriteFailure != null) {
              throw metaWriteFailure;
            }
            kv[key] = value;
          },
        );

        final seeded = await failingMetaStore.saveEntries([
          ReadingListWorkEntry(id: 1, title: 'W1', savedAtMs: 100),
          ReadingListWorkEntry(id: 2, title: 'W2', savedAtMs: 200),
        ], name: 'MetaList');
        expect(seeded.metaPersisted, isTrue);
        expect(seeded.metaError, isNull);

        // Soft capture with generic error in saveEntries and addWorkToList.
        metaWriteFailure = StateError('disk full');
        final softSave = await failingMetaStore.saveEntries([
          ReadingListWorkEntry(id: 3, title: 'W3', savedAtMs: 300),
        ], name: 'MetaList');
        expect(softSave.metaPersisted, isFalse);
        expect(softSave.metaError, '元数据保存失败');
        expect(softSave.list.works.map((w) => w.id), [1, 2, 3]);

        // Soft capture with FormatException preserves message in addWorkToList.
        metaWriteFailure = const FormatException('自定义元数据错误');
        final softAdd = await failingMetaStore.addWorkToList(
          seeded.list.id,
          ReadingListWorkEntry(id: 4, title: 'W4', savedAtMs: 400),
        );
        expect(softAdd.metaPersisted, isFalse);
        expect(softAdd.metaError, '自定义元数据错误');
        expect(softAdd.list.works.map((w) => w.id), [1, 2, 3, 4]);

        // Strict propagation in removeWork, restoreWork, and reorderWorks.
        metaWriteFailure = StateError('meta write boom');
        await expectLater(
          failingMetaStore.removeWork(seeded.list.id, 4),
          throwsA(isA<StateError>()),
        );
        await expectLater(
          failingMetaStore.restoreWork(
            seeded.list.id,
            ReadingListWorkEntry(id: 4, title: 'W4', savedAtMs: 400),
          ),
          throwsA(isA<StateError>()),
        );
        await expectLater(
          failingMetaStore.reorderWorks(seeded.list.id, ['4', '3', '2', '1']),
          throwsA(isA<StateError>()),
        );
      },
    );

    test(
      'corrupted metadata is never overwritten across all list mutation methods',
      () async {
        final seeded = await store.saveEntries([
          ReadingListWorkEntry(id: 10, title: 'A', savedAtMs: 1),
          ReadingListWorkEntry(id: 20, title: 'B', savedAtMs: 2),
        ], name: 'CorruptMetaList');
        const corruptMeta = '{broken-meta';
        kv[ReadingListStore.metaStorageKey] = corruptMeta;

        final fresh = buildStore();
        final afterSave = await fresh.saveEntries([
          ReadingListWorkEntry(id: 30, title: 'C', savedAtMs: 3),
        ], name: 'CorruptMetaList');
        expect(afterSave.metaPersisted, isFalse);
        expect(afterSave.metaError, isNotNull);
        expect(kv[ReadingListStore.metaStorageKey], corruptMeta);

        final afterAdd = await fresh.addWorkToList(
          seeded.list.id,
          ReadingListWorkEntry(id: 40, title: 'D', savedAtMs: 4),
        );
        expect(afterAdd.metaPersisted, isFalse);
        expect(afterAdd.metaError, isNotNull);
        expect(kv[ReadingListStore.metaStorageKey], corruptMeta);

        final removed = await fresh.removeWork(seeded.list.id, 40);
        expect(removed, isNotNull);
        expect(kv[ReadingListStore.metaStorageKey], corruptMeta);

        await fresh.restoreWork(seeded.list.id, removed!.removed);
        expect(kv[ReadingListStore.metaStorageKey], corruptMeta);

        await fresh.reorderWorks(seeded.list.id, ['40', '30', '20', '10']);
        expect(kv[ReadingListStore.metaStorageKey], corruptMeta);
      },
    );

    test(
      'reorderWorks rejects invalid permutations with expected error message',
      () async {
        final saved = await store.save([
          work(1, 'A'),
          work(2, 'B'),
          work(3, 'C'),
        ], name: 'ReorderTarget');

        final invalidOrder = isA<FormatException>().having(
          (e) => e.message,
          'message',
          '作品顺序无效',
        );

        await expectLater(
          store.reorderWorks(saved.id, ['1', '2']),
          throwsA(invalidOrder),
        );
        await expectLater(
          store.reorderWorks(saved.id, ['1', '1', '2']),
          throwsA(invalidOrder),
        );
        await expectLater(
          store.reorderWorks(saved.id, ['1', '2', '999']),
          throwsA(invalidOrder),
        );
      },
    );

    test(
      'maxTotalWorks cap is enforced across save, saveEntries, and addWorkToList',
      () async {
        // Seed exactly maxTotalWorks across 50 lists of 200 works (maxSharedWorks).
        final listCount = ReadingListStore.maxTotalWorks ~/ maxSharedWorks;
        final listsJson = <Map<String, String>>[];
        for (var listIdx = 0; listIdx < listCount; listIdx++) {
          final baseId = listIdx * maxSharedWorks + 1;
          final works = <SharedWork>[
            for (var i = 0; i < maxSharedWorks; i++)
              SharedWork(id: baseId + i, title: 'a'),
          ];
          listsJson.add(<String, String>{
            'id': 'cap_$listIdx',
            'name': 'Cap $listIdx',
            'works': encodeReadingList(works),
          });
        }
        kv[ReadingListStore.storageKey] = jsonEncode(<String, Object>{
          'v': 1,
          'lists': listsJson,
        });

        final capError = isA<FormatException>().having(
          (e) => e.message,
          'message',
          '保存的阅读列表内容已达上限',
        );

        // save: adding a new list with 1 work exceeds maxTotalWorks.
        await expectLater(
          store.save([work(999999, 'Overflow')], name: 'NewList'),
          throwsA(capError),
        );

        // saveEntries: adding a new list exceeds maxTotalWorks.
        await expectLater(
          store.saveEntries([
            ReadingListWorkEntry(id: 999999, title: 'Overflow'),
          ], name: 'NewEntriesList'),
          throwsA(capError),
        );

        // saveEntries: merging duplicate into an existing list excludes that
        // list's own count and succeeds at the exact cap.
        final mergedAtCap = await store.saveEntries([
          ReadingListWorkEntry(id: 1, title: 'Updated'),
        ], name: 'Cap 0');
        expect(mergedAtCap.duplicateCount, 1);
        expect(mergedAtCap.addedCount, 0);

        // addWorkToList: remove one work from Cap 0 (now at 9999), add a new
        // list with 1 work (back to 10000), then adding to Cap 0 fails the cap
        // before hitting per-list maxSharedWorks.
        await store.removeWork('cap_0', 1);
        await store.save([work(888888, 'Filler')], name: 'Filler');
        await expectLater(
          store.addWorkToList(
            'cap_0',
            ReadingListWorkEntry(id: 777777, title: 'TooMany'),
          ),
          throwsA(capError),
        );
      },
    );
  });
}
