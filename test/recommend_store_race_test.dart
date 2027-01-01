import 'dart:async';
import 'dart:collection';

import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';

class _WriteBlock {
  final Completer<void> started = Completer<void>();
  final Completer<void> release = Completer<void>();
}

class _GatedRecommendKv implements RecommendKvStore {
  final Map<String, String> values = <String, String>{};
  final ListQueue<_WriteBlock> _writeBlocks = ListQueue<_WriteBlock>();
  int readCalls = 0;
  int writeCalls = 0;

  _WriteBlock blockNextWrite() {
    final block = _WriteBlock();
    _writeBlocks.addLast(block);
    return block;
  }

  @override
  Future<String> read(String key) async {
    readCalls++;
    return values[key] ?? '';
  }

  @override
  Future<void> write(String key, String value) async {
    writeCalls++;
    if (_writeBlocks.isNotEmpty) {
      final block = _writeBlocks.removeFirst();
      block.started.complete();
      await block.release.future;
    }
    values[key] = value;
  }
}

void main() {
  group('RecommendStore clear/disable race protection', () {
    test(
      'disabled store rejects feedback, undo, imported tags, and folder saves with zero writes; re-enable resumes normally',
      () async {
        final kv = _GatedRecommendKv();
        final store = RecommendStore(kv: kv, nowMs: () => 1700000000000);

        final initial = (await store.inspectState()).state;
        expect(initial.enabled, isFalse);
        expect(initial.hasAnyData, isFalse);

        final undo = RecommendFeedbackMutationResult(
          workId: 1,
          previousEntry: const RecommendFeedbackEntry(
            workId: 1,
            vote: TagFeedbackVote.like,
            tags: <String>['纯爱'],
          ),
          currentEntry: null,
          state: RecommendStoredState.disabledEmpty,
        );

        // Argument validation still happens before the serialized lock.
        expect(
          () => store.setFeedback(
            workId: 0,
            vote: TagFeedbackVote.like,
            tags: const <String>['纯爱'],
          ),
          throwsArgumentError,
        );
        expect(
          () => store.setFeedback(
            workId: 2,
            vote: TagFeedbackVote.like,
            tags: const <String>[],
          ),
          throwsArgumentError,
        );

        await expectLater(
          store.setFeedback(
            workId: 2,
            vote: TagFeedbackVote.like,
            tags: const <String>['奇幻'],
          ),
          throwsA(isA<StateError>()),
        );
        await expectLater(
          store.setFeedback(
            workId: 2,
            vote: TagFeedbackVote.neutral,
            tags: const <String>[],
          ),
          throwsA(isA<StateError>()),
        );
        await expectLater(
          store.undoFeedbackMutation(undo),
          throwsA(isA<StateError>()),
        );
        await expectLater(
          store.saveImportedTags(
            orderedTags: const <String>['纯爱'],
            excludedTags: const <String>['重口'],
          ),
          throwsA(isA<StateError>()),
        );
        await expectLater(
          store.saveFolderSnapshot(
            const RecommendFolderSnapshot(
              folderId: 7,
              folderName: '目录',
              taggedWorkIds: <int>[2],
              missingTagCount: 1,
            ),
          ),
          throwsA(isA<StateError>()),
        );

        expect(kv.writeCalls, 0);
        expect(kv.values[labTagRecommendPropertyKey] ?? '', isEmpty);
        final inspection = await store.inspectState();
        expect(inspection.isHealthy, isTrue);
        expect(inspection.state.enabled, isFalse);
        expect(inspection.state.hasAnyData, isFalse);

        final enabled = await store.setEnabled(true);
        expect(enabled.enabled, isTrue);
        expect(enabled.feedback, isEmpty);
        expect(enabled.folderSnapshot, isNull);
        expect(enabled.importedTags.isEmpty, isTrue);
        expect(kv.writeCalls, 1);
        expect(
          kv.values[labTagRecommendPropertyKey],
          contains('"enabled":true'),
        );

        final mutation = await store.setFeedback(
          workId: 2,
          vote: TagFeedbackVote.like,
          tags: const <String>['奇幻'],
        );
        expect(mutation.state.enabled, isTrue);
        expect(mutation.currentEntry?.vote, TagFeedbackVote.like);
        final imported = await store.saveImportedTags(
          orderedTags: const <String>['纯爱'],
          excludedTags: const <String>['重口'],
        );
        expect(imported.importedTags.orderedTags, equals(const <String>['纯爱']));
        final folder = await store.saveFolderSnapshot(
          const RecommendFolderSnapshot(
            folderId: 7,
            folderName: '目录',
            taggedWorkIds: <int>[2],
            missingTagCount: 1,
          ),
        );
        expect(folder.folderSnapshot?.folderId, 7);
      },
    );

    test(
      'clearAndDisable holding the lock rejects queued feedback, undo, imported tags, and folder saves without repopulating; re-enable starts clean',
      () async {
        final kv = _GatedRecommendKv();
        final store = RecommendStore(kv: kv, nowMs: () => 1700000100000);
        await store.setEnabled(true);
        await store.setFeedback(
          workId: 1,
          vote: TagFeedbackVote.like,
          tags: const <String>['纯爱'],
        );
        final mutation = await store.setFeedback(
          workId: 1,
          vote: TagFeedbackVote.dislike,
          tags: const <String>['纯爱'],
        );
        await store.saveImportedTags(
          orderedTags: const <String>['奇幻'],
          excludedTags: const <String>['重口'],
        );
        await store.saveFolderSnapshot(
          const RecommendFolderSnapshot(
            folderId: 3,
            folderName: '旧目录',
            taggedWorkIds: <int>[1],
            missingTagCount: 2,
          ),
        );

        final clearBlock = kv.blockNextWrite();
        final clearFuture = store.clearAndDisable();
        await clearBlock.started.future;
        final writesWhileClearBlocked = kv.writeCalls;

        final feedbackExpect = expectLater(
          store.setFeedback(
            workId: 2,
            vote: TagFeedbackVote.like,
            tags: const <String>['校园'],
          ),
          throwsA(isA<StateError>()),
        );
        final undoExpect = expectLater(
          store.undoFeedbackMutation(mutation),
          throwsA(isA<StateError>()),
        );
        final importExpect = expectLater(
          store.saveImportedTags(
            orderedTags: const <String>['新优先'],
            excludedTags: const <String>['新排除'],
          ),
          throwsA(isA<StateError>()),
        );
        final folderExpect = expectLater(
          store.saveFolderSnapshot(
            const RecommendFolderSnapshot(
              folderId: 9,
              folderName: '新目录',
              taggedWorkIds: <int>[2],
              missingTagCount: 0,
            ),
          ),
          throwsA(isA<StateError>()),
        );

        clearBlock.release.complete();
        final cleared = await clearFuture;
        await feedbackExpect;
        await undoExpect;
        await importExpect;
        await folderExpect;

        expect(cleared.enabled, isFalse);
        expect(cleared.hasAnyData, isFalse);
        expect(kv.values[labTagRecommendPropertyKey] ?? '', isEmpty);
        // Only the blocked clear write plus its explicit clearedAt tombstone.
        expect(kv.writeCalls, writesWhileClearBlocked + 1);
        expect(
          kv.values['${recommendTombstonesKeyPrefix}guest'],
          contains('"clearedAt":1700000100000'),
        );
        final reloaded = (await store.inspectState()).state;
        expect(reloaded.enabled, isFalse);
        expect(reloaded.hasAnyData, isFalse);

        final reenabled = await store.setEnabled(true);
        expect(reenabled.enabled, isTrue);
        expect(reenabled.feedback, isEmpty);
        expect(reenabled.folderSnapshot, isNull);
        expect(reenabled.importedTags.isEmpty, isTrue);
        final rawAfterReenable = kv.values[labTagRecommendPropertyKey] ?? '';
        expect(rawAfterReenable, contains('"enabled":true'));
        expect(rawAfterReenable, isNot(contains('"feedback"')));
        expect(rawAfterReenable, isNot(contains('"imported"')));
        expect(rawAfterReenable, isNot(contains('纯爱')));
        expect(rawAfterReenable, isNot(contains('旧目录')));

        final nextFeedback = await store.setFeedback(
          workId: 9,
          vote: TagFeedbackVote.dislike,
          tags: const <String>['机甲'],
        );
        expect(nextFeedback.state.feedback.keys, equals(const <int>[9]));
        expect(nextFeedback.state.feedback[1], isNull);
      },
    );

    test(
      'in-flight save completed before queued clearAndDisable is wiped and later queued saves are rejected',
      () async {
        final kv = _GatedRecommendKv();
        final store = RecommendStore(kv: kv, nowMs: () => 1700000200000);
        await store.setEnabled(true);
        final seeded = await store.setFeedback(
          workId: 1,
          vote: TagFeedbackVote.like,
          tags: const <String>['纯爱'],
        );

        final saveBlock = kv.blockNextWrite();
        final slowSave = store.setFeedback(
          workId: 2,
          vote: TagFeedbackVote.like,
          tags: const <String>['奇幻'],
        );
        await saveBlock.started.future;
        final writesWhileSaveBlocked = kv.writeCalls;

        final clearFuture = store.clearAndDisable();
        final feedbackExpect = expectLater(
          store.setFeedback(
            workId: 3,
            vote: TagFeedbackVote.like,
            tags: const <String>['日常'],
          ),
          throwsA(isA<StateError>()),
        );
        final undoExpect = expectLater(
          store.undoFeedbackMutation(seeded),
          throwsA(isA<StateError>()),
        );
        final importExpect = expectLater(
          store.saveImportedTags(
            orderedTags: const <String>['后续标签'],
            excludedTags: const <String>[],
          ),
          throwsA(isA<StateError>()),
        );

        saveBlock.release.complete();
        final saved = await slowSave;
        expect(saved.state.feedback.keys, equals(const <int>[1, 2]));
        final cleared = await clearFuture;
        await feedbackExpect;
        await undoExpect;
        await importExpect;

        expect(cleared.enabled, isFalse);
        expect(cleared.hasAnyData, isFalse);
        expect(kv.values[labTagRecommendPropertyKey] ?? '', isEmpty);
        // Only the blocked save already counted plus the clear write and its
        // explicit clearedAt tombstone.
        expect(kv.writeCalls, writesWhileSaveBlocked + 2);
        expect(
          kv.values['${recommendTombstonesKeyPrefix}guest'],
          contains('"clearedAt":1700000200000'),
        );
        expect((await store.inspectState()).state.hasAnyData, isFalse);

        final reenabled = await store.setEnabled(true);
        expect(reenabled.enabled, isTrue);
        expect(reenabled.feedback, isEmpty);
        expect(reenabled.importedTags.isEmpty, isTrue);
      },
    );

    test(
      'setEnabled(false) holding the lock rejects queued saves without clobbering retained data; re-enable restores it',
      () async {
        final kv = _GatedRecommendKv();
        final store = RecommendStore(kv: kv, nowMs: () => 1700000300000);
        await store.setEnabled(true);
        final seeded = await store.setFeedback(
          workId: 1,
          vote: TagFeedbackVote.like,
          tags: const <String>['纯爱'],
        );
        await store.saveImportedTags(
          orderedTags: const <String>['奇幻'],
          excludedTags: const <String>['重口'],
        );

        final disableBlock = kv.blockNextWrite();
        final disableFuture = store.setEnabled(false);
        await disableBlock.started.future;
        final writesWhileDisableBlocked = kv.writeCalls;

        final feedbackExpect = expectLater(
          store.setFeedback(
            workId: 2,
            vote: TagFeedbackVote.dislike,
            tags: const <String>['机甲'],
          ),
          throwsA(isA<StateError>()),
        );
        final undoExpect = expectLater(
          store.undoFeedbackMutation(seeded),
          throwsA(isA<StateError>()),
        );
        final importExpect = expectLater(
          store.saveImportedTags(
            orderedTags: const <String>['新优先'],
            excludedTags: const <String>[],
          ),
          throwsA(isA<StateError>()),
        );
        final folderExpect = expectLater(
          store.saveFolderSnapshot(
            const RecommendFolderSnapshot(
              folderId: 5,
              folderName: '停用目录',
              taggedWorkIds: <int>[1],
              missingTagCount: 0,
            ),
          ),
          throwsA(isA<StateError>()),
        );

        disableBlock.release.complete();
        final disabled = await disableFuture;
        await feedbackExpect;
        await undoExpect;
        await importExpect;
        await folderExpect;

        expect(disabled.enabled, isFalse);
        expect(disabled.feedback[1]?.vote, TagFeedbackVote.like);
        expect(disabled.importedTags.orderedTags, equals(const <String>['奇幻']));
        expect(disabled.folderSnapshot, isNull);
        expect(kv.writeCalls, writesWhileDisableBlocked);

        final persisted = (await store.inspectState()).state;
        expect(persisted.enabled, isFalse);
        expect(persisted.feedback.keys, equals(const <int>[1]));
        expect(
          persisted.importedTags.orderedTags,
          equals(const <String>['奇幻']),
        );

        final reenabled = await store.setEnabled(true);
        expect(reenabled.enabled, isTrue);
        expect(reenabled.feedback.keys, equals(const <int>[1]));
        expect(reenabled.feedback[1]?.vote, TagFeedbackVote.like);
        expect(
          reenabled.importedTags.orderedTags,
          equals(const <String>['奇幻']),
        );
        expect(reenabled.folderSnapshot, isNull);
      },
    );
  });
}
