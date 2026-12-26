import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';

class _MemoryRecommendKv implements RecommendKvStore {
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

const int _nowMs = 1700005000000;

RecommendStore _store(_MemoryRecommendKv kv) =>
    RecommendStore(kv: kv, nowMs: () => _nowMs);

RecommendFolderSnapshot _folder({
  required int id,
  required List<int> ids,
  String name = '目录',
}) {
  return RecommendFolderSnapshot(
    folderId: id,
    folderName: name,
    taggedWorkIds: ids,
    missingTagCount: 1,
    fetchedPages: 1,
    maxPage: 2,
    capturedAtMs: 1700000000000,
  );
}

void _expectSafeChineseError(Object? error, {String reason = ''}) {
  expect(
    error,
    anyOf(isA<StateError>(), isA<ArgumentError>()),
    reason: reason.isEmpty ? 'expected StateError or ArgumentError' : reason,
  );
  final dynamic rawMessage = error is StateError
      ? error.message
      : (error as ArgumentError).message;
  final String message = rawMessage?.toString() ?? error.toString();
  expect(message, isNotEmpty, reason: reason);
  expect(
    RegExp(r'[\u4e00-\u9fff]').hasMatch(message),
    isTrue,
    reason: 'expected short Chinese message, got "$message" ($reason)',
  );
  expect(
    message.runes.length,
    lessThanOrEqualTo(48),
    reason: 'expected short message, got "$message" ($reason)',
  );
}

Future<void> _expectStyleError(
  Future<Object?> Function() action, {
  String reason = '',
}) async {
  Object? caught;
  try {
    await Future<Object?>.sync(action);
  } catch (error) {
    caught = error;
  }
  expect(caught, isNotNull, reason: reason);
  _expectSafeChineseError(caught, reason: reason);
}

Future<void> _expectStorageError(Future<Object?> Function() action) async {
  await expectLater(
    Future<Object?>.sync(action),
    throwsA(isA<RecommendStorageException>()),
  );
}

void main() {
  group('RecommendStoredState style metadata defaults and copyWith', () {
    test('legacy constructor uses default style and immutable styleNames', () {
      const fresh = RecommendStoredState();
      expect(fresh.activeStyleId, 'default');
      expect(fresh.styleNames, equals(const <String, String>{'default': '综合'}));
      expect(fresh.styleNames[fresh.activeStyleId], '综合');
      expect(() => fresh.styleNames['default'] = '改名', throwsUnsupportedError);

      final legacy = RecommendStoredState(
        enabled: true,
        feedback: const <int, RecommendFeedbackEntry>{
          1: RecommendFeedbackEntry(
            workId: 1,
            vote: TagFeedbackVote.like,
            tags: <String>['纯爱'],
            updatedAtMs: 1700000000000,
          ),
        },
        folderSnapshot: _folder(id: 4, ids: const <int>[1], name: '旧目录'),
        importedTags: RecommendImportedTags.normalized(
          orderedTags: const <String>['纯爱'],
          excludedTags: const <String>['重口'],
          updatedAtMs: 1700000000000,
        ),
        updatedAtMs: 9,
      );
      expect(legacy.enabled, isTrue);
      expect(legacy.activeStyleId, 'default');
      expect(legacy.styleNames['default'], '综合');
      expect(legacy.styleNames[legacy.activeStyleId], '综合');
      expect(() => legacy.styleNames['x'] = 'y', throwsUnsupportedError);
    });

    test('copyWith preserves active style and style names metadata', () async {
      final kv = _MemoryRecommendKv();
      final store = _store(kv);
      await store.setEnabled(true);
      await store.setFeedback(
        workId: 3,
        vote: TagFeedbackVote.like,
        tags: const <String>['纯爱'],
      );
      final created = await store.createStyle('奇幻');
      final id = created.activeStyleId;
      expect(id, isNot('default'));
      expect(created.styleNames[id], '奇幻');
      expect(created.styleNames[created.activeStyleId], '奇幻');
      expect(created.otherStyles.keys, contains('default'));
      expect(
        created.otherStyles['default']?.feedback[3]?.vote,
        TagFeedbackVote.like,
      );
      expect(created.usesStyleProfiles, isTrue);
      expect(created.styleSequence, greaterThan(1));
      expect(created.rev, greaterThan(0));

      final copied = created.copyWith(enabled: false, updatedAtMs: 12345);
      expect(copied.enabled, isFalse);
      expect(copied.updatedAtMs, 12345);
      expect(copied.activeStyleId, id);
      expect(copied.styleNames, equals(created.styleNames));
      expect(copied.styleNames[copied.activeStyleId], '奇幻');
      expect(() => copied.styleNames[id] = '改', throwsUnsupportedError);
      expect(copied.otherStyles, equals(created.otherStyles));
      expect(
        copied.otherStyles['default']?.feedback[3]?.vote,
        TagFeedbackVote.like,
      );
      expect(copied.styleSequence, created.styleSequence);
      expect(copied.rev, created.rev);
      expect(copied.usesStyleProfiles, isTrue);
    });
  });

  group('RecommendStore legacy default-style operations', () {
    test(
      'legacy methods stay source-compatible and operate on default style',
      () async {
        final kv = _MemoryRecommendKv();
        final store = _store(kv);
        final initial = (await store.inspectState()).state;
        expect(initial.activeStyleId, 'default');
        expect(initial.styleNames['default'], '综合');

        final enabled = await store.setEnabled(true);
        expect(enabled.enabled, isTrue);
        final mutation = await store.setFeedback(
          workId: 5,
          vote: TagFeedbackVote.like,
          tags: const <String>['纯爱'],
        );
        expect(mutation.currentEntry?.vote, TagFeedbackVote.like);
        expect(mutation.state.activeStyleId, 'default');
        expect(mutation.state.feedback[5]?.vote, TagFeedbackVote.like);

        final savedFolder = await store.saveFolderSnapshot(
          _folder(id: 6, ids: const <int>[5], name: '默认目录'),
        );
        expect(savedFolder.folderSnapshot?.folderId, 6);
        final savedImported = await store.saveImportedTags(
          orderedTags: const <String>['奇幻'],
          excludedTags: const <String>['重口'],
        );
        expect(savedImported.importedTags.orderedTags, equals(<String>['奇幻']));

        final undone = await store.undoFeedbackMutation(mutation);
        expect(undone.feedback[5], isNull);
        expect(undone.folderSnapshot?.folderId, 6);
        expect(undone.importedTags.orderedTags, equals(<String>['奇幻']));

        final folderCleared = await store.clearFolderSnapshot();
        expect(folderCleared.folderSnapshot, isNull);
        expect(folderCleared.importedTags.orderedTags, equals(<String>['奇幻']));
        final importedCleared = await store.clearImportedTags();
        expect(importedCleared.importedTags.isEmpty, isTrue);

        final cleared = await store.clearAndDisable();
        expect(cleared.enabled, isFalse);
        expect(cleared.activeStyleId, 'default');
        expect(cleared.styleNames.keys.toList(), equals(<String>['default']));
        expect(cleared.hasAnyData, isFalse);
        expect(kv.values[labTagRecommendPropertyKey] ?? '', isEmpty);
      },
    );
  });

  group('RecommendStore v1 migration and style persistence', () {
    test(
      'existing v1 payload is preserved through first created style',
      () async {
        final kv = _MemoryRecommendKv();
        final entry = const RecommendFeedbackEntry(
          workId: 11,
          vote: TagFeedbackVote.like,
          tags: <String>['纯爱'],
          updatedAtMs: 1700000000000,
        );
        final v1Folder = _folder(id: 7, ids: const <int>[11], name: '旧目录');
        final v1Imported = RecommendImportedTags.normalized(
          orderedTags: const <String>['纯爱'],
          excludedTags: const <String>['重口'],
          updatedAtMs: 1700000000000,
        );
        final rawV1 = jsonEncode(<String, Object?>{
          'v': 1,
          'enabled': true,
          'feedback': <String, Object?>{'11': entry.toJson()},
          'folder': v1Folder.toJson(),
          'imported': v1Imported.toJson(),
          'at': 1700000000000,
        });
        kv.values[labTagRecommendPropertyKey] = rawV1;
        final store = _store(kv);

        final inspected = await store.inspectState();
        expect(inspected.isHealthy, isTrue);
        expect(inspected.state.activeStyleId, 'default');
        expect(inspected.state.styleNames['default'], '综合');
        final loaded = (await store.inspectState()).state;
        expect(loaded.feedback[11], equals(entry));
        expect(loaded.folderSnapshot, equals(v1Folder));
        expect(loaded.importedTags, equals(v1Imported));
        // Read-only migration must not rewrite the v1 bytes before a mutation.
        expect(kv.writeCalls, 0);
        expect(kv.values[labTagRecommendPropertyKey], rawV1);

        final created = await store.createStyle('  新风格  ');
        final newId = created.activeStyleId;
        expect(newId, isNot('default'));
        expect(created.activeStyleId, newId);
        expect(created.enabled, isTrue);
        expect(created.styleNames['default'], '综合');
        expect(created.styleNames[newId], '新风格');
        expect(created.styleNames[created.activeStyleId], '新风格');
        expect(created.feedback, isEmpty);
        expect(created.folderSnapshot, isNull);
        expect(created.importedTags.isEmpty, isTrue);
        expect(kv.writeCalls, greaterThan(0));

        final reloadedCreated = (await _store(kv).inspectState()).state;
        expect(reloadedCreated.activeStyleId, newId);
        expect(reloadedCreated.styleNames, equals(created.styleNames));
        expect(reloadedCreated.enabled, isTrue);
        expect(reloadedCreated.feedback, isEmpty);
        expect(reloadedCreated.folderSnapshot, isNull);
        expect(reloadedCreated.importedTags.isEmpty, isTrue);

        final backToDefault = await store.switchStyle('default');
        expect(backToDefault.activeStyleId, 'default');
        expect(backToDefault.enabled, isTrue);
        expect(backToDefault.feedback[11], equals(entry));
        expect(backToDefault.folderSnapshot, equals(v1Folder));
        expect(backToDefault.importedTags, equals(v1Imported));
        expect(backToDefault.styleNames[newId], '新风格');

        final reloadedDefault = (await _store(kv).inspectState()).state;
        expect(reloadedDefault.activeStyleId, 'default');
        expect(reloadedDefault.feedback[11], equals(entry));
        expect(reloadedDefault.folderSnapshot, equals(v1Folder));
        expect(reloadedDefault.importedTags, equals(v1Imported));
      },
    );

    test(
      'empty named style persists across restart even when disabled',
      () async {
        final kv = _MemoryRecommendKv();
        final store = _store(kv);
        await store.setEnabled(true);
        final created = await store.createStyle('  空风格  ');
        final id = created.activeStyleId;
        expect(created.styleNames[id], '空风格');
        expect(created.feedback, isEmpty);
        expect(created.folderSnapshot, isNull);
        expect(created.importedTags.isEmpty, isTrue);

        final enabledRestart = (await _store(kv).inspectState()).state;
        expect(enabledRestart.enabled, isTrue);
        expect(enabledRestart.activeStyleId, id);
        expect(enabledRestart.styleNames[id], '空风格');
        expect(enabledRestart.styleNames.length, 2);
        expect(enabledRestart.feedback, isEmpty);
        expect(enabledRestart.folderSnapshot, isNull);
        expect(enabledRestart.importedTags.isEmpty, isTrue);

        final disabled = await store.setEnabled(false);
        expect(disabled.enabled, isFalse);
        expect(disabled.activeStyleId, id);
        final disabledRestart = (await _store(kv).inspectState()).state;
        expect(disabledRestart.enabled, isFalse);
        expect(disabledRestart.activeStyleId, id);
        expect(disabledRestart.styleNames[id], '空风格');
        expect(disabledRestart.styleNames.length, 2);
        expect(disabledRestart.feedback, isEmpty);
        expect(disabledRestart.folderSnapshot, isNull);
        expect(disabledRestart.importedTags.isEmpty, isTrue);
      },
    );

    test(
      'per-style feedback, imports, and folder snapshots stay isolated',
      () async {
        final kv = _MemoryRecommendKv();
        final store = _store(kv);
        await store.setEnabled(true);
        await store.setFeedback(
          workId: 1,
          vote: TagFeedbackVote.like,
          tags: const <String>['纯爱'],
        );
        await store.saveFolderSnapshot(
          _folder(id: 7, ids: const <int>[1], name: '默认目录'),
        );
        await store.saveImportedTags(
          orderedTags: const <String>['纯爱'],
          excludedTags: const <String>['重口'],
        );

        final created = await store.createStyle('奇幻');
        final idB = created.activeStyleId;
        expect(idB, isNot('default'));
        expect(created.enabled, isTrue);
        expect(created.feedback, isEmpty);
        expect(created.folderSnapshot, isNull);
        expect(created.importedTags.isEmpty, isTrue);

        await store.setFeedback(
          workId: 2,
          vote: TagFeedbackVote.dislike,
          tags: const <String>['奇幻'],
        );
        await store.saveFolderSnapshot(
          _folder(id: 8, ids: const <int>[2], name: '奇幻目录'),
        );
        await store.saveImportedTags(
          orderedTags: const <String>['奇幻'],
          excludedTags: const <String>['机甲'],
        );

        final a = await store.switchStyle('default');
        expect(a.feedback.keys.toList(), equals(<int>[1]));
        expect(a.feedback[2], isNull);
        expect(a.feedback[1]?.vote, TagFeedbackVote.like);
        expect(a.folderSnapshot?.folderId, 7);
        expect(a.folderSnapshot?.taggedWorkIds, equals(<int>[1]));
        expect(a.importedTags.orderedTags, equals(<String>['纯爱']));
        expect(a.importedTags.excludedTags, equals(<String>['重口']));

        final b = await store.switchStyle(idB);
        expect(b.feedback.keys.toList(), equals(<int>[2]));
        expect(b.feedback[1], isNull);
        expect(b.feedback[2]?.vote, TagFeedbackVote.dislike);
        expect(b.folderSnapshot?.folderId, 8);
        expect(b.folderSnapshot?.taggedWorkIds, equals(<int>[2]));
        expect(b.importedTags.orderedTags, equals(<String>['奇幻']));
        expect(b.importedTags.excludedTags, equals(<String>['机甲']));

        final renamed = await store.renameStyle(idB, '  奇幻二  ');
        expect(renamed.activeStyleId, idB);
        expect(renamed.styleNames[idB], '奇幻二');
        expect(renamed.styleNames['default'], '综合');
        expect(renamed.feedback[2]?.vote, TagFeedbackVote.dislike);
        expect(renamed.folderSnapshot?.folderId, 8);
        expect(renamed.importedTags.orderedTags, equals(<String>['奇幻']));

        final reloaded = (await _store(kv).inspectState()).state;
        expect(reloaded.activeStyleId, idB);
        expect(reloaded.styleNames[idB], '奇幻二');
        expect(reloaded.feedback.keys.toList(), equals(<int>[2]));
        expect(reloaded.folderSnapshot?.folderId, 8);
        expect(reloaded.importedTags.orderedTags, equals(<String>['奇幻']));
      },
    );
  });

  group('RecommendStore style names and lifecycle validation', () {
    test(
      'user names are trimmed and validated by code point, control, duplicate',
      () async {
        final kv = _MemoryRecommendKv();
        final store = _store(kv);
        await store.setEnabled(true);
        final created = await store.createStyle('  正确名称  ');
        final id = created.activeStyleId;
        expect(created.styleNames[id], '正确名称');
        final second = await store.createStyle('第二个');
        final id2 = second.activeStyleId;
        expect(second.activeStyleId, id2);

        final emoji24 = List<String>.filled(24, '😀').join();
        expect(emoji24.runes.length, 24);
        expect(emoji24.length, 48); // UTF-16 units differ from code points.
        final renamed = await store.renameStyle(id, emoji24);
        expect(renamed.styleNames[id], emoji24);

        final baseline = (await store.inspectState()).state;
        await _expectStyleError(
          () => store.createStyle('   '),
          reason: 'blank create',
        );
        await _expectStyleError(
          () => store.createStyle('第二个'),
          reason: 'duplicate create',
        );
        await _expectStyleError(
          () => store.createStyle('综合'),
          reason: 'duplicate reserved default name',
        );
        await _expectStyleError(
          () => store.createStyle('a\u0007b'),
          reason: 'control char create',
        );
        await _expectStyleError(
          () => store.createStyle('a\nb'),
          reason: 'newline create',
        );
        await _expectStyleError(
          () => store.renameStyle(id, '  '),
          reason: 'blank rename',
        );
        await _expectStyleError(
          () => store.renameStyle(id, '第二个'),
          reason: 'duplicate rename',
        );
        await _expectStyleError(
          () => store.renameStyle(id, '综合'),
          reason: 'duplicate default name rename',
        );
        await _expectStyleError(
          () => store.renameStyle(id, 'a\u0000b'),
          reason: 'control char rename',
        );
        await _expectStyleError(
          () => store.renameStyle(id, List<String>.filled(25, '😀').join()),
          reason: '25 code points rename',
        );
        await _expectStyleError(
          () => store.renameStyle('default', '改名'),
          reason: 'default rename',
        );
        await _expectStyleError(
          () => store.deleteStyle('default'),
          reason: 'default delete',
        );

        final afterInvalid = (await store.inspectState()).state;
        expect(afterInvalid.activeStyleId, baseline.activeStyleId);
        expect(afterInvalid.styleNames, equals(baseline.styleNames));
      },
    );

    test(
      'caps total styles at 12 including default and rejects overflow',
      () async {
        final kv = _MemoryRecommendKv();
        final store = _store(kv);
        await store.setEnabled(true);
        for (var i = 0; i < 11; i++) {
          final state = await store.createStyle('风格$i');
          expect(state.styleNames.length, i + 2);
          expect(state.activeStyleId, isNot('default'));
          expect(state.styleNames[state.activeStyleId], '风格$i');
        }
        final atCap = (await store.inspectState()).state;
        expect(atCap.styleNames.length, 12);
        final anyId = atCap.styleNames.keys.firstWhere(
          (key) => key != 'default',
        );
        await _expectStyleError(
          () => store.createStyle('第十二个'),
          reason: 'style cap exceeded',
        );
        expect((await store.inspectState()).state.styleNames.length, 12);

        final renamed = await store.renameStyle(anyId, '上限改名');
        expect(renamed.styleNames.length, 12);
        expect(renamed.styleNames[anyId], '上限改名');

        await store.deleteStyle(anyId);
        expect((await store.inspectState()).state.styleNames.length, 11);
        final recreated = await store.createStyle('补位');
        expect(recreated.styleNames.length, 12);
        expect(recreated.activeStyleId, isNot('default'));
      },
    );

    test(
      'delete active style returns to default; unknown ids are rejected',
      () async {
        final kv = _MemoryRecommendKv();
        final store = _store(kv);
        await store.setEnabled(true);
        await store.setFeedback(
          workId: 5,
          vote: TagFeedbackVote.like,
          tags: const <String>['纯爱'],
        );
        final a = await store.createStyle('A');
        final idA = a.activeStyleId;
        await store.saveFolderSnapshot(
          _folder(id: 10, ids: const <int>[5], name: 'A目录'),
        );
        final b = await store.createStyle('B');
        final idB = b.activeStyleId;
        await store.setFeedback(
          workId: 6,
          vote: TagFeedbackVote.dislike,
          tags: const <String>['奇幻'],
        );

        await _expectStyleError(
          () => store.switchStyle('missing-style'),
          reason: 'unknown switch',
        );
        await _expectStyleError(
          () => store.renameStyle('missing-style', '新名'),
          reason: 'unknown rename',
        );
        await _expectStyleError(
          () => store.deleteStyle('missing-style'),
          reason: 'unknown delete',
        );
        final untouched = (await store.inspectState()).state;
        expect(untouched.activeStyleId, idB);
        expect(untouched.feedback.keys.toList(), equals(<int>[6]));

        final deleted = await store.deleteStyle(idB);
        expect(deleted.activeStyleId, 'default');
        expect(deleted.styleNames.containsKey(idB), isFalse);
        expect(deleted.styleNames.containsKey(idA), isTrue);
        expect(deleted.feedback.keys.toList(), equals(<int>[5]));
        expect(deleted.feedback[5]?.vote, TagFeedbackVote.like);
        expect(deleted.feedback[6], isNull);

        final aState = await store.switchStyle(idA);
        expect(aState.activeStyleId, idA);
        expect(aState.folderSnapshot?.folderId, 10);
        expect(aState.feedback, isEmpty);
        await store.switchStyle('default');
        await _expectStyleError(
          () => store.switchStyle(idB),
          reason: 'deleted style id not switchable',
        );

        final deletedInactive = await store.deleteStyle(idA);
        expect(deletedInactive.activeStyleId, 'default');
        expect(
          deletedInactive.styleNames.keys.toList(),
          equals(<String>['default']),
        );
      },
    );

    test(
      'deleted style ids are never reused and old data never resurrects',
      () async {
        final kv = _MemoryRecommendKv();
        final store = _store(kv);
        await store.setEnabled(true);
        final first = await store.createStyle('旧风格');
        final oldId = first.activeStyleId;
        await store.setFeedback(
          workId: 7,
          vote: TagFeedbackVote.like,
          tags: const <String>['纯爱'],
        );
        await store.saveFolderSnapshot(
          _folder(id: 21, ids: const <int>[7], name: '旧目录'),
        );
        await store.saveImportedTags(
          orderedTags: const <String>['纯爱'],
          excludedTags: const <String>['重口'],
        );

        final deleted = await store.deleteStyle(oldId);
        expect(deleted.activeStyleId, 'default');
        expect(deleted.styleNames.containsKey(oldId), isFalse);
        expect(deleted.feedback, isEmpty);
        expect(deleted.folderSnapshot, isNull);
        expect(deleted.importedTags.isEmpty, isTrue);

        final recreated = await store.createStyle('旧风格');
        final newId = recreated.activeStyleId;
        expect(newId, isNot(oldId));
        expect(newId, isNot('default'));
        expect(recreated.styleNames.length, 2);
        expect(recreated.styleNames[newId], '旧风格');
        expect(recreated.feedback, isEmpty);
        expect(recreated.folderSnapshot, isNull);
        expect(recreated.importedTags.isEmpty, isTrue);

        await _expectStyleError(
          () => store.switchStyle(oldId),
          reason: 'old style id rejected after deletion',
        );
        final backDefault = await store.switchStyle('default');
        expect(backDefault.activeStyleId, 'default');
        expect(backDefault.feedback, isEmpty);
        expect(backDefault.folderSnapshot, isNull);
        expect(backDefault.importedTags.isEmpty, isTrue);
      },
    );

    test(
      'deleting an inactive style keeps another named style active and intact',
      () async {
        final kv = _MemoryRecommendKv();
        final store = _store(kv);
        await store.setEnabled(true);
        await store.setFeedback(
          workId: 1,
          vote: TagFeedbackVote.like,
          tags: const <String>['纯爱'],
        );
        final a = await store.createStyle('A');
        final idA = a.activeStyleId;
        await store.setFeedback(
          workId: 2,
          vote: TagFeedbackVote.dislike,
          tags: const <String>['奇幻'],
        );
        await store.saveFolderSnapshot(
          _folder(id: 30, ids: const <int>[2], name: 'A目录'),
        );
        final b = await store.createStyle('B');
        final idB = b.activeStyleId;
        await store.setFeedback(
          workId: 3,
          vote: TagFeedbackVote.like,
          tags: const <String>['机甲'],
        );
        await store.saveImportedTags(
          orderedTags: const <String>['机甲'],
          excludedTags: const <String>['重口'],
        );

        final deleted = await store.deleteStyle(idA);
        expect(deleted.activeStyleId, idB);
        expect(deleted.styleNames[idB], 'B');
        expect(deleted.styleNames.containsKey(idA), isFalse);
        expect(
          deleted.styleNames.keys.toList(),
          unorderedEquals(<String>['default', idB]),
        );
        expect(deleted.feedback.keys.toList(), equals(<int>[3]));
        expect(deleted.feedback[3]?.vote, TagFeedbackVote.like);
        expect(deleted.folderSnapshot, isNull);
        expect(deleted.importedTags.orderedTags, equals(<String>['机甲']));
        expect(deleted.otherStyles.containsKey(idA), isFalse);
        expect(deleted.otherStyles.containsKey('default'), isTrue);

        final reloaded = (await _store(kv).inspectState()).state;
        expect(reloaded.activeStyleId, idB);
        expect(reloaded.styleNames[idB], 'B');
        expect(reloaded.styleNames.containsKey(idA), isFalse);
        expect(reloaded.feedback.keys.toList(), equals(<int>[3]));
        expect(reloaded.importedTags.orderedTags, equals(<String>['机甲']));
        await _expectStyleError(
          () => store.switchStyle(idA),
          reason: 'deleted inactive style id rejected',
        );

        final backToDefault = await store.switchStyle('default');
        expect(backToDefault.activeStyleId, 'default');
        expect(backToDefault.feedback.keys.toList(), equals(<int>[1]));
        expect(backToDefault.feedback[1]?.vote, TagFeedbackVote.like);
        final backToB = await store.switchStyle(idB);
        expect(backToB.activeStyleId, idB);
        expect(backToB.feedback.keys.toList(), equals(<int>[3]));
        expect(backToB.feedback[3]?.vote, TagFeedbackVote.like);
        expect(backToB.importedTags.orderedTags, equals(<String>['机甲']));
      },
    );
  });

  group('RecommendStore opt-in, clearing, and corruption safety', () {
    test(
      'opt-in is global across styles while clear wipes all styles',
      () async {
        final kv = _MemoryRecommendKv();
        final store = _store(kv);
        await store.setEnabled(true);
        final created = await store.createStyle('持久');
        final id = created.activeStyleId;
        await store.setFeedback(
          workId: 8,
          vote: TagFeedbackVote.like,
          tags: const <String>['机甲'],
        );

        final disabled = await store.setEnabled(false);
        expect(disabled.enabled, isFalse);
        expect(disabled.activeStyleId, id);
        expect(disabled.styleNames[id], '持久');
        expect(disabled.feedback[8]?.vote, TagFeedbackVote.like);

        final writesBefore = kv.writeCalls;
        await _expectStyleError(
          () => store.setFeedback(
            workId: 9,
            vote: TagFeedbackVote.like,
            tags: const <String>['奇幻'],
          ),
          reason: 'disabled opt-in blocks named style feedback',
        );
        expect(kv.writeCalls, writesBefore);
        expect(
          (await store.inspectState()).state.feedback.containsKey(9),
          isFalse,
        );

        final disabledRestart = (await _store(kv).inspectState()).state;
        expect(disabledRestart.enabled, isFalse);
        expect(disabledRestart.activeStyleId, id);
        expect(disabledRestart.styleNames[id], '持久');
        expect(disabledRestart.feedback[8]?.vote, TagFeedbackVote.like);

        final reenabled = await store.setEnabled(true);
        expect(reenabled.enabled, isTrue);
        expect(reenabled.activeStyleId, id);
        expect(reenabled.feedback[8]?.vote, TagFeedbackVote.like);

        final cleared = await store.clearAndDisable();
        expect(cleared.enabled, isFalse);
        expect(cleared.activeStyleId, 'default');
        expect(cleared.styleNames.keys.toList(), equals(<String>['default']));
        expect(cleared.styleNames['default'], '综合');
        expect(cleared.feedback, isEmpty);
        expect(cleared.folderSnapshot, isNull);
        expect(cleared.importedTags.isEmpty, isTrue);
        expect(kv.values[labTagRecommendPropertyKey] ?? '', isEmpty);

        final clearedRestart = (await _store(kv).inspectState()).state;
        expect(clearedRestart.enabled, isFalse);
        expect(clearedRestart.activeStyleId, 'default');
        expect(
          clearedRestart.styleNames.keys.toList(),
          equals(<String>['default']),
        );
        await _expectStyleError(
          () => store.switchStyle(id),
          reason: 'cleared style id rejected',
        );

        final fresh = await store.setEnabled(true);
        expect(fresh.enabled, isTrue);
        expect(fresh.activeStyleId, 'default');
        expect(fresh.styleNames.keys.toList(), equals(<String>['default']));
        expect(fresh.feedback, isEmpty);
      },
    );

    test(
      'corrupt or future payloads block style mutations without overwrite',
      () async {
        final kv = _MemoryRecommendKv();
        final store = _store(kv);
        const corrupt = '{broken json';
        kv.values[labTagRecommendPropertyKey] = corrupt;

        await _expectStorageError(() => store.createStyle('新'));
        await _expectStorageError(() => store.switchStyle('some'));
        await _expectStorageError(() => store.renameStyle('some', '新名'));
        await _expectStorageError(() => store.deleteStyle('some'));
        expect(kv.values[labTagRecommendPropertyKey], corrupt);
        expect(kv.writeCalls, 0);

        final futurePayload = jsonEncode(<String, Object?>{
          'v': 99,
          'enabled': true,
        });
        kv.values[labTagRecommendPropertyKey] = futurePayload;
        await _expectStorageError(() => store.createStyle('新'));
        expect(kv.values[labTagRecommendPropertyKey], futurePayload);
        expect(kv.writeCalls, 0);

        // Explicit full clear remains the confirmed recovery path.
        final cleared = await store.clearAndDisable();
        expect(cleared.enabled, isFalse);
        expect(cleared.activeStyleId, 'default');
        expect(kv.values[labTagRecommendPropertyKey] ?? '', isEmpty);
        expect((await store.inspectState()).state.hasAnyData, isFalse);
      },
    );

    test(
      'stale undo from another style is rejected without leak or write',
      () async {
        final kv = _MemoryRecommendKv();
        final store = _store(kv);
        await store.setEnabled(true);
        await store.setFeedback(
          workId: 7,
          vote: TagFeedbackVote.like,
          tags: const <String>['纯爱'],
        );
        final staleDefault = await store.setFeedback(
          workId: 8,
          vote: TagFeedbackVote.like,
          tags: const <String>['奇幻'],
        );
        expect(staleDefault.state.activeStyleId, 'default');

        final created = await store.createStyle('奇幻');
        final namedId = created.activeStyleId;
        await store.setFeedback(
          workId: 8,
          vote: TagFeedbackVote.dislike,
          tags: const <String>['重口'],
        );
        final before = (await store.inspectState()).state;
        final writesBefore = kv.writeCalls;

        await _expectStyleError(
          () => store.undoFeedbackMutation(staleDefault),
          reason: 'stale undo from default rejected in named style',
        );
        expect(kv.writeCalls, writesBefore);
        final afterReject = (await store.inspectState()).state;
        expect(afterReject.activeStyleId, namedId);
        expect(afterReject.feedback[8]?.vote, TagFeedbackVote.dislike);
        expect(afterReject.feedback[8]?.tags, equals(<String>['重口']));
        expect(afterReject.feedback[7], isNull);
        expect(afterReject.feedback, equals(before.feedback));
        expect(
          afterReject.otherStyles['default']?.feedback[7]?.vote,
          TagFeedbackVote.like,
        );

        final reloaded = (await _store(kv).inspectState()).state;
        expect(reloaded.activeStyleId, namedId);
        expect(reloaded.feedback[8]?.vote, TagFeedbackVote.dislike);
        expect(reloaded.feedback[8]?.tags, equals(<String>['重口']));
        expect(reloaded.feedback[7], isNull);
        expect(
          reloaded.otherStyles['default']?.feedback[7]?.vote,
          TagFeedbackVote.like,
        );

        // Normal undo in the active style still works.
        final namedMutation = await store.setFeedback(
          workId: 9,
          vote: TagFeedbackVote.like,
          tags: const <String>['机甲'],
        );
        expect(namedMutation.state.activeStyleId, namedId);
        final undone = await store.undoFeedbackMutation(namedMutation);
        expect(undone.activeStyleId, namedId);
        expect(undone.feedback[9], isNull);
        expect(undone.feedback[8]?.vote, TagFeedbackVote.dislike);

        // Undo of that named-style mutation is rejected back in default style.
        await store.switchStyle('default');
        final writesBeforeBack = kv.writeCalls;
        await _expectStyleError(
          () => store.undoFeedbackMutation(namedMutation),
          reason: 'stale undo from named style rejected in default',
        );
        expect(kv.writeCalls, writesBeforeBack);
        final defaultState = (await store.inspectState()).state;
        expect(defaultState.activeStyleId, 'default');
        expect(defaultState.feedback[7]?.vote, TagFeedbackVote.like);
        expect(defaultState.feedback[8]?.vote, TagFeedbackVote.like);
        expect(defaultState.feedback[9], isNull);

        // Global opt-in still gates undo even for the active style.
        final activeMutation = await store.setFeedback(
          workId: 10,
          vote: TagFeedbackVote.like,
          tags: const <String>['纯爱'],
        );
        await store.setEnabled(false);
        final writesWhileDisabled = kv.writeCalls;
        await _expectStyleError(
          () => store.undoFeedbackMutation(activeMutation),
          reason: 'disabled opt-in blocks undo',
        );
        expect(kv.writeCalls, writesWhileDisabled);
        final disabledState = (await _store(kv).inspectState()).state;
        expect(disabledState.enabled, isFalse);
        expect(disabledState.feedback[10]?.vote, TagFeedbackVote.like);

        await store.setEnabled(true);
        final reenabledUndo = await store.undoFeedbackMutation(activeMutation);
        expect(reenabledUndo.feedback[10], isNull);
        expect(reenabledUndo.feedback[7]?.vote, TagFeedbackVote.like);
      },
    );

    test('corrupt or future payloads block undo without overwrite', () async {
      final kv = _MemoryRecommendKv();
      final store = _store(kv);
      await store.setEnabled(true);
      final mutation = await store.setFeedback(
        workId: 4,
        vote: TagFeedbackVote.like,
        tags: const <String>['纯爱'],
      );
      final writesBefore = kv.writeCalls;

      const corrupt = '{broken undo payload';
      kv.values[labTagRecommendPropertyKey] = corrupt;
      await _expectStorageError(() => store.undoFeedbackMutation(mutation));
      expect(kv.values[labTagRecommendPropertyKey], corrupt);
      expect(kv.writeCalls, writesBefore);

      final futurePayload = jsonEncode(<String, Object?>{
        'v': 99,
        'enabled': true,
      });
      kv.values[labTagRecommendPropertyKey] = futurePayload;
      await _expectStorageError(() => store.undoFeedbackMutation(mutation));
      expect(kv.values[labTagRecommendPropertyKey], futurePayload);
      expect(kv.writeCalls, writesBefore);

      final cleared = await store.clearAndDisable();
      expect(cleared.enabled, isFalse);
      expect(cleared.activeStyleId, 'default');
      expect(kv.values[labTagRecommendPropertyKey] ?? '', isEmpty);
      expect((await _store(kv).inspectState()).state.hasAnyData, isFalse);
    });
  });
}
