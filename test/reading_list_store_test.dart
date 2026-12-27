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
}
