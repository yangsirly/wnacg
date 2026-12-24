import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/storage.dart' as storage;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/recommend/folder_tag_checkpoint.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/whole_folder_scan.dart';

class _MemoryKv implements RecommendKvStore {
  final Map<String, String> values = <String, String>{};
  int readCalls = 0;
  int writeCalls = 0;

  @override
  Future<String> read(String key) async {
    readCalls++;
    return values[key] ?? '';
  }

  @override
  Future<void> write(String key, String value) async {
    writeCalls++;
    values[key] = value;
  }
}

class _CountingBatchKv implements BatchRecommendKvStore {
  final BatchRecommendKvStore _delegate;
  int readCalls = 0;
  int writeCalls = 0;
  int readBatchCalls = 0;
  int writeBatchCalls = 0;
  bool failNextWriteBatch = false;

  _CountingBatchKv(this._delegate);

  void resetCounts() {
    readCalls = 0;
    writeCalls = 0;
    readBatchCalls = 0;
    writeBatchCalls = 0;
  }

  @override
  Future<String> read(String key) {
    readCalls++;
    return _delegate.read(key);
  }

  @override
  Future<void> write(String key, String value) {
    writeCalls++;
    return _delegate.write(key, value);
  }

  @override
  Future<Map<String, String>> readBatch(Iterable<String> keys) {
    readBatchCalls++;
    return _delegate.readBatch(keys);
  }

  @override
  Future<void> writeBatch(Map<String, String> entries) async {
    writeBatchCalls++;
    if (failNextWriteBatch) {
      failNextWriteBatch = false;
      throw StateError('simulated writeBatch failure');
    }
    await _delegate.writeBatch(entries);
  }
}

ComicSimple _comic(int id, {String title = ''}) => ComicSimple(
  id: id,
  cover: '',
  title: title.isEmpty ? 'work-$id' : title,
  favouriteId: id,
);

FetchComicResult _page(int page, int maxPage, List<int> ids) =>
    FetchComicResult(
      comics: <ComicSimple>[for (final id in ids) _comic(id)],
      currentPage: page,
      maxPage: maxPage,
    );

String _scope({String style = 'default', int folder = 7, int? maxBooks}) =>
    folderTagCheckpointScopeKey(
      verifiedAccountSiteScope: 'verified-site-account-session',
      styleId: style,
      folderId: folder,
      maxBooks: maxBooks,
    )!;

Future<FolderTagCheckpoint> _open(
  FolderTagCheckpointStore store,
  String scope,
) => store.open(scopeKey: scope, checkScope: () {}, nowMs: () => 1700000000000);

void main() {
  test(
    'cancel/error flushes completed tags and restart restores only valid scope',
    () async {
      final kv = _MemoryKv();
      final store = FolderTagCheckpointStore(kv: kv);
      final scope = _scope();
      final checkpoint = await _open(store, scope);
      var active = true;

      await expectLater(
        scanWholeFolder(
          folderId: 7,
          folderName: '恢复测试',
          readPage: (_) async => _page(1, 1, const <int>[1, 2, 3]),
          localTaggedIds: const <int>{},
          checkActive: () {
            if (!active) throw StateError('cancelled');
          },
          readTags: (id) async {
            if (id == 1) active = false;
            return <String>['tag-$id'];
          },
          resolveCachedTags: checkpoint.lookup,
          onTagsFetched: (id, tags) =>
              checkpoint.record(id, tags, checkScope: () {}),
          flushCheckpoint: () => checkpoint.flush(checkScope: () {}),
        ),
        throwsStateError,
      );

      final restored = await _open(store, scope);
      final refetched = <int>[];
      final snapshot = await scanWholeFolder(
        folderId: 7,
        folderName: '恢复测试',
        readPage: (_) async => _page(1, 1, const <int>[1, 2, 3]),
        localTaggedIds: const <int>{},
        checkActive: () {},
        readTags: (id) async {
          refetched.add(id);
          return <String>['tag-$id'];
        },
        resolveCachedTags: restored.lookup,
        onTagsFetched: (id, tags) =>
            restored.record(id, tags, checkScope: () {}),
        flushCheckpoint: () => restored.flush(checkScope: () {}),
      );

      expect(refetched, <int>[2, 3]);
      expect(snapshot.missingTagCount, 0);
      expect(snapshot.fetchedTags.keys, <int>{1, 2, 3});
    },
  );

  test(
    'failed scan flushes before detail error and changed card invalidates tag',
    () async {
      final kv = _MemoryKv();
      final store = FolderTagCheckpointStore(kv: kv);
      final checkpoint = await _open(store, _scope());
      await expectLater(
        scanWholeFolder(
          folderId: 7,
          folderName: '失败测试',
          readPage: (_) async => _page(1, 1, const <int>[10, 11]),
          localTaggedIds: const <int>{},
          checkActive: () {},
          readTags: (id) async {
            if (id == 11) throw StateError('detail failed');
            return const <String>['saved-before-failure'];
          },
          resolveCachedTags: checkpoint.lookup,
          onTagsFetched: (id, tags) =>
              checkpoint.record(id, tags, checkScope: () {}),
          flushCheckpoint: () => checkpoint.flush(checkScope: () {}),
        ),
        throwsStateError,
      );

      final restored = await _open(store, _scope());
      expect(restored.lookup(_comic(10)), <String>['saved-before-failure']);
      expect(restored.lookup(_comic(10, title: 'edited-card')), isNull);
    },
  );

  test('style, folder, and recent-N scopes do not cross-restore', () async {
    final kv = _MemoryKv();
    final store = FolderTagCheckpointStore(kv: kv);
    final scope = _scope(maxBooks: 2);
    final checkpoint = await _open(store, scope);
    checkpoint.lookup(_comic(1));
    await checkpoint.record(1, const <String>['recent'], checkScope: () {});
    await checkpoint.flush(checkScope: () {});

    expect((await _open(store, _scope(maxBooks: 3))).lookup(_comic(1)), isNull);
    expect(
      (await _open(
        store,
        _scope(style: 'other', maxBooks: 2),
      )).lookup(_comic(1)),
      isNull,
    );
    expect(
      (await _open(store, _scope(folder: 8, maxBooks: 2))).lookup(_comic(1)),
      isNull,
    );
    expect(
      kv.values.values.join('|'),
      isNot(contains('verified-site-account-session')),
    );

    final recent = await _open(store, scope);
    final calls = <int>[];
    final snapshot = await scanWholeFolder(
      folderId: 7,
      folderName: '最近两项',
      maxBooks: 2,
      readPage: (page) async => page == 1
          ? _page(1, 2, const <int>[1, 2])
          : _page(2, 2, const <int>[3]),
      localTaggedIds: const <int>{},
      checkActive: () {},
      readTags: (id) async {
        calls.add(id);
        return <String>['not-needed-$id'];
      },
      resolveCachedTags: recent.lookup,
      onTagsFetched: (id, tags) => recent.record(id, tags, checkScope: () {}),
      flushCheckpoint: () => recent.flush(checkScope: () {}),
    );
    expect(calls, <int>[2]);
    expect(snapshot.maxBooks, 2);
    expect(snapshot.taggedWorkIds, <int>[1, 2]);
  });

  test('cancellation after an empty tag read skips tag progress', () async {
    var cancelled = false;
    var progressCalled = false;

    await expectLater(
      scanWholeFolder(
        folderId: 7,
        folderName: '空标签取消测试',
        readPage: (_) async => _page(1, 1, const <int>[1]),
        localTaggedIds: const <int>{},
        checkActive: () {
          if (cancelled) throw StateError('cancelled');
        },
        readTags: (_) async {
          cancelled = true;
          return const <String>[];
        },
        onTagProgress: (_, _) {
          progressCalled = true;
        },
      ),
      throwsStateError,
    );

    expect(progressCalled, isFalse);
  });

  group('batched SQLite checkpoint KV operations', () {
    late Directory tempRoot;

    setUp(() async {
      tempRoot = await Directory.systemTemp.createTemp(
        'wnacg_checkpoint52_sqlite_',
      );
      await storage.initStorage(root: tempRoot.path);
    });

    tearDown(() async {
      await storage.closeStorage();
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
    });

    test(
      'uses 1 batched write per flush and resetSession and <= 2 batched reads on warm open',
      () async {
        final countingKv = _CountingBatchKv(const StorageRecommendKvStore());
        final store = FolderTagCheckpointStore(kv: countingKv);
        final scope = _scope();

        // Cold open reads meta in 1 batch and writes a new nonce.
        final cp = await _open(store, scope);
        expect(countingKv.readBatchCalls, 1);
        expect(countingKv.readCalls, 0);
        expect(countingKv.writeCalls, 1);

        // Record 16 works (triggers 1 automatic batch flush).
        countingKv.resetCounts();
        for (var id = 1; id <= folderTagCheckpointBatchSize; id++) {
          cp.lookup(_comic(id));
          await cp.record(id, <String>['tag-$id'], checkScope: () {});
        }
        expect(countingKv.writeBatchCalls, 1);
        expect(countingKv.writeCalls, 0);

        // Record 5 more works and explicitly flush -> 1 batched write.
        countingKv.resetCounts();
        for (var id = 17; id <= 21; id++) {
          cp.lookup(_comic(id));
          await cp.record(id, <String>['tag-$id'], checkScope: () {});
        }
        await cp.flush(checkScope: () {});
        expect(countingKv.writeBatchCalls, 1);
        expect(countingKv.writeCalls, 0);

        // Warm open against SQLite restores all 21 works in <= 2 readBatch calls.
        countingKv.resetCounts();
        final restored = await _open(store, scope);
        expect(countingKv.readBatchCalls, 2);
        expect(countingKv.readCalls, 0);
        for (var id = 1; id <= 21; id++) {
          expect(restored.lookup(_comic(id)), <String>['tag-$id']);
        }

        // Persists across storage close and reopen.
        await storage.closeStorage();
        await storage.initStorage(root: tempRoot.path);
        final afterRestart = await _open(
          FolderTagCheckpointStore(kv: const StorageRecommendKvStore()),
          scope,
        );
        expect(afterRestart.lookup(_comic(1)), <String>['tag-1']);
        expect(afterRestart.lookup(_comic(21)), <String>['tag-21']);

        // resetSession clears active scope, 32 buckets, and rotates nonce in 1 writeBatch.
        countingKv.resetCounts();
        await store.resetSession();
        expect(countingKv.writeBatchCalls, 1);
        expect(countingKv.writeCalls, 0);

        final afterReset = await _open(store, scope);
        expect(afterReset.lookup(_comic(1)), isNull);
        expect(afterReset.lookup(_comic(21)), isNull);
      },
    );

    test(
      'failed resetSession locks out disk reuse on subsequent opens',
      () async {
        final countingKv = _CountingBatchKv(const StorageRecommendKvStore());
        final store = FolderTagCheckpointStore(kv: countingKv);
        final scope = _scope();

        final cp = await _open(store, scope);
        cp.lookup(_comic(1));
        await cp.record(1, const <String>['persisted'], checkScope: () {});
        await cp.flush(checkScope: () {});

        countingKv.failNextWriteBatch = true;
        await expectLater(store.resetSession(), throwsStateError);

        // Subsequent open must return non-persistent checkpoint and skip reads.
        countingKv.resetCounts();
        final lockedOut = await _open(store, scope);
        expect(countingKv.readBatchCalls, 0);
        expect(countingKv.readCalls, 0);
        expect(lockedOut.lookup(_comic(1)), isNull);

        lockedOut.lookup(_comic(2));
        await lockedOut.record(2, const <String>['ignored'], checkScope: () {});
        await lockedOut.flush(checkScope: () {});
        expect(countingKv.writeBatchCalls, 0);
        expect(countingKv.writeCalls, 0);
      },
    );

    test(
      'legacy RecommendKvStore fallback still supports open, flush, and resetSession',
      () async {
        final legacyKv = _MemoryKv();
        final store = FolderTagCheckpointStore(kv: legacyKv);
        final scope = _scope();

        final cp = await _open(store, scope);
        cp.lookup(_comic(5));
        await cp.record(5, const <String>['legacy-tag'], checkScope: () {});
        await cp.flush(checkScope: () {});
        expect(legacyKv.writeCalls, greaterThan(0));

        final restored = await _open(store, scope);
        expect(restored.lookup(_comic(5)), <String>['legacy-tag']);

        await store.resetSession();
        final cleared = await _open(store, scope);
        expect(cleared.lookup(_comic(5)), isNull);
      },
    );
  });
}
