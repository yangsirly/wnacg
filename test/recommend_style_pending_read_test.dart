import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/storage.dart' as storage;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_repository.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';

const int _nowMs = 1700009000000;

class _ReadWriteGate {
  final Completer<void> started = Completer<void>();
  final Completer<void> release = Completer<void>();
  final bool fail;

  _ReadWriteGate({this.fail = false});
}

class _GatedMemoryKv implements RecommendKvStore {
  final Map<String, String> values = <String, String>{};
  final ListQueue<_ReadWriteGate> _readGates = ListQueue<_ReadWriteGate>();
  final ListQueue<_ReadWriteGate> _writeGates = ListQueue<_ReadWriteGate>();
  int readCalls = 0;
  int writeCalls = 0;

  _ReadWriteGate blockNextRead({bool fail = false}) {
    final gate = _ReadWriteGate(fail: fail);
    _readGates.addLast(gate);
    return gate;
  }

  _ReadWriteGate blockNextWrite() {
    final gate = _ReadWriteGate();
    _writeGates.addLast(gate);
    return gate;
  }

  @override
  Future<String> read(String key) async {
    readCalls++;
    // Simulate a storage read that returns the snapshot from when it started.
    final snapshot = values[key] ?? '';
    if (_readGates.isNotEmpty) {
      final gate = _readGates.removeFirst();
      if (!gate.started.isCompleted) {
        gate.started.complete();
      }
      await gate.release.future;
      if (gate.fail) {
        throw StateError('synthetic read failure');
      }
    }
    return snapshot;
  }

  @override
  Future<void> write(String key, String value) async {
    writeCalls++;
    if (_writeGates.isNotEmpty) {
      final gate = _writeGates.removeFirst();
      if (!gate.started.isCompleted) {
        gate.started.complete();
      }
      await gate.release.future;
    }
    values[key] = value;
  }
}

class _CountingLocalDataSource implements RecommendLocalDataSource {
  int loadCalls = 0;

  @override
  Future<RecommendLocalDataset> loadTaggedLocalData({
    int historyLimit = defaultRecommendHistoryLimit,
  }) async {
    loadCalls++;
    return RecommendLocalDataset.empty;
  }
}

class _OfflineFolderSource implements OfficialFolderSource {
  @override
  bool isLoggedIn = false;

  @override
  String sessionScopeKey = 'offline';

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

RecommendStore _store(_GatedMemoryKv kv) =>
    RecommendStore(kv: kv, nowMs: () => _nowMs);

TagRecommendController _controller(RecommendStore store) {
  return TagRecommendController(
    store: store,
    localDataSource: _CountingLocalDataSource(),
    folderSource: _OfflineFolderSource(),
    engine: const TagRecommendationEngine(),
    now: () => DateTime.fromMillisecondsSinceEpoch(_nowMs),
  );
}

Future<void> _seedEnabledWithStyle(
  _GatedMemoryKv kv, {
  String styleName = 'B',
}) async {
  final seed = _store(kv);
  await seed.setEnabled(true);
  final created = await seed.createStyle(styleName);
  await seed.switchStyle('default');
  expect(created.activeStyleId, isNot('default'));
}

void main() {
  group('TagRecommendController stale opt-in inspection guards', () {
    test(
      'cold style switch starts a fresh load instead of awaiting stale read',
      () async {
        final kv = _GatedMemoryKv();
        await _seedEnabledWithStyle(kv);
        final seedState = (await _store(kv).inspectState()).state;
        final idB = seedState.styleNames.keys.firstWhere(
          (id) => id != 'default',
        );
        final controller = _controller(_store(kv));

        final readGate = kv.blockNextRead();
        final staleLoad = controller.ensureOptInLoaded();
        await readGate.started.future;

        var switched = false;
        final switchFuture = controller.switchStyle(idB).then((_) {
          switched = true;
        });
        await Future<void>.delayed(Duration.zero);
        final completedWhileStaleReadPending = switched;
        readGate.release.complete();
        await switchFuture;
        await staleLoad;

        expect(
          completedWhileStaleReadPending,
          isTrue,
          reason: 'switch must load fresh instead of waiting on stale inspect',
        );
        expect(controller.isEnabled, isTrue);
        expect(controller.activeStyleId, idB);
      },
    );

    test(
      'stale force reload cannot reapply previous style after switch write',
      () async {
        final kv = _GatedMemoryKv();
        await _seedEnabledWithStyle(kv);
        final seedState = (await _store(kv).inspectState()).state;
        final idB = seedState.styleNames.keys.firstWhere(
          (id) => id != 'default',
        );
        final controller = _controller(_store(kv));
        await controller.ensureOptInLoaded();
        expect(controller.activeStyleId, 'default');

        final writeGate = kv.blockNextWrite();
        final switchFuture = controller.switchStyle(idB);
        await writeGate.started.future;

        final readGate = kv.blockNextRead();
        final reloadFuture = controller.ensureOptInLoaded(forceReload: true);
        await readGate.started.future;

        writeGate.release.complete();
        await switchFuture;
        expect(controller.activeStyleId, idB);

        readGate.release.complete();
        await reloadFuture;

        expect(controller.isEnabled, isTrue);
        expect(controller.activeStyleId, idB);
        expect(controller.snapshot.stored.activeStyleId, idB);
      },
    );

    test(
      'stale force reload cannot re-enable after disable write commits',
      () async {
        final kv = _GatedMemoryKv();
        final controller = _controller(_store(kv));
        await controller.setEnabled(true);
        expect(controller.isEnabled, isTrue);

        final writeGate = kv.blockNextWrite();
        final disableFuture = controller.setEnabled(false);
        await writeGate.started.future;

        final readGate = kv.blockNextRead();
        final reloadFuture = controller.ensureOptInLoaded(forceReload: true);
        await readGate.started.future;

        writeGate.release.complete();
        await disableFuture;
        expect(controller.isEnabled, isFalse);

        readGate.release.complete();
        await reloadFuture;

        expect(controller.isEnabled, isFalse);
        expect(controller.isOptInLoaded, isTrue);
        expect(controller.snapshot.isEnabled, isFalse);
      },
    );

    test(
      'stale force reload cannot repopulate after clearAndDisable write',
      () async {
        final kv = _GatedMemoryKv();
        final controller = _controller(_store(kv));
        await controller.setEnabled(true);
        await controller.setFeedback(
          workId: 41,
          vote: TagFeedbackVote.like,
          tags: const <String>['纯爱'],
        );
        expect(
          controller.snapshot.stored.feedback[41]?.vote,
          TagFeedbackVote.like,
        );

        final writeGate = kv.blockNextWrite();
        final clearFuture = controller.clearAndDisable();
        await writeGate.started.future;

        final readGate = kv.blockNextRead();
        final reloadFuture = controller.ensureOptInLoaded(forceReload: true);
        await readGate.started.future;

        writeGate.release.complete();
        await clearFuture;
        expect(controller.isEnabled, isFalse);
        expect(controller.snapshot.stored.feedback, isEmpty);

        readGate.release.complete();
        await reloadFuture;

        expect(controller.isEnabled, isFalse);
        expect(controller.isOptInLoaded, isTrue);
        expect(controller.snapshot.stored.feedback, isEmpty);
        expect(controller.snapshot.stored.activeStyleId, 'default');
      },
    );

    test(
      'stale failed reload does not clear state loaded by a newer reload',
      () async {
        final kv = _GatedMemoryKv();
        final controller = _controller(_store(kv));
        await controller.setEnabled(true);
        expect(controller.isEnabled, isTrue);

        final failGate = kv.blockNextRead(fail: true);
        final staleFuture = controller.ensureOptInLoaded(forceReload: true);
        await failGate.started.future;

        final fresh = await controller.ensureOptInLoaded(forceReload: true);
        expect(fresh.enabled, isTrue);
        expect(controller.isEnabled, isTrue);

        failGate.release.complete();
        final staleResult = await staleFuture;

        expect(staleResult.enabled, isTrue);
        expect(controller.isEnabled, isTrue);
        expect(controller.isOptInLoaded, isTrue);
        expect(controller.storageIssue, isNull);
      },
    );

    test(
      'store rebind discards stale opt-in read from the previous store',
      () async {
        final kv1 = _GatedMemoryKv();
        await _store(kv1).setEnabled(true);
        final controller = _controller(_store(kv1));

        final readGate = kv1.blockNextRead();
        final staleFuture = controller.ensureOptInLoaded(forceReload: true);
        await readGate.started.future;

        final kv2 = _GatedMemoryKv();
        controller.resetForTest(
          store: _store(kv2),
          localDataSource: _CountingLocalDataSource(),
        );
        await controller.ensureOptInLoaded();
        expect(controller.isEnabled, isFalse);
        expect(controller.isOptInLoaded, isTrue);

        readGate.release.complete();
        await staleFuture;

        expect(controller.isEnabled, isFalse);
        expect(controller.isOptInLoaded, isTrue);
        expect(controller.snapshot.stored.hasAnyData, isFalse);
        expect(kv2.values[labTagRecommendPropertyKey] ?? '', isEmpty);
      },
    );

    test(
      'default database rebind discards stale opt-in read from old binding',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'wnacg_reco_rebind_',
        );
        try {
          final kv = _GatedMemoryKv();
          await _store(kv).setEnabled(true);

          // No constructor injection keeps default-storage tracking enabled so
          // _boundDb follows storage.db identity; resetForTest only supplies the
          // gated KV while storage is still uninitialized.
          final controller = TagRecommendController();
          controller.resetForTest(store: _store(kv));

          final readGate = kv.blockNextRead();
          final staleFuture = controller.ensureOptInLoaded();
          await readGate.started.future;

          await storage.initStorage(root: tempDir.path);
          expect(storage.db.isOpen, isTrue);

          readGate.release.complete();
          final staleResult = await staleFuture;

          expect(staleResult.enabled, isFalse);
          expect(controller.isEnabled, isFalse);
          expect(controller.isOptInLoaded, isFalse);
          expect(controller.snapshot.stored.hasAnyData, isFalse);
        } finally {
          await storage.closeStorage();
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        }
      },
    );
  });
}
