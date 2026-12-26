import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';

const int _nowMs = 1700005000000;
const String _key = labTagRecommendPropertyKey;

class _FaultyMemoryKv implements RecommendKvStore {
  final Map<String, String> values = <String, String>{};
  int readCalls = 0;
  int writeCalls = 0;
  bool failReads = false;
  bool failNextWrite = false;
  bool failNextWriteAfterStore = false;

  @override
  Future<String> read(String key) async {
    readCalls++;
    if (failReads) {
      throw StateError('synthetic read failure');
    }
    return values[key] ?? '';
  }

  @override
  Future<void> write(String key, String value) async {
    writeCalls++;
    if (failNextWrite) {
      failNextWrite = false;
      throw StateError('synthetic write failure');
    }
    if (failNextWriteAfterStore) {
      failNextWriteAfterStore = false;
      values[key] = value;
      throw StateError('synthetic post-store write failure');
    }
    values[key] = value;
  }
}

RecommendStore _store(_FaultyMemoryKv kv, {int now = _nowMs}) =>
    RecommendStore(kv: kv, nowMs: () => now);

Map<String, Object?> _feedbackJson(
  int vote,
  List<String> tags, {
  int at = 1700000000000,
}) {
  return <String, Object?>{'v': vote, 'tags': tags, 'at': at};
}

Map<String, Object?> _bulkFeedback(int count) {
  return <String, Object?>{
    for (var workId = 1; workId <= count; workId++)
      '$workId': _feedbackJson(1, const <String>[
        '纯爱',
      ], at: 1700000000000 + workId),
  };
}

Map<String, Object?> _styleJson(
  String id,
  String name, {
  Map<String, Object?>? feedback,
}) {
  return <String, Object?>{
    'id': id,
    'name': name,
    if (feedback != null && feedback.isNotEmpty) 'feedback': feedback,
  };
}

Map<String, Object?> _v2Payload({
  required List<Map<String, Object?>> styles,
  String activeStyleId = recommendDefaultStyleId,
  int rev = 1,
  int seq = 1,
  bool enabled = true,
}) {
  return <String, Object?>{
    'v': 2,
    'enabled': enabled,
    'activeStyleId': activeStyleId,
    'styles': styles,
    'at': 1700001000000,
    'rev': rev,
    'seq': seq,
  };
}

void main() {
  group('RecommendStore cached snapshot', () {
    test(
      'warm snapshot is reused only for exact raw, stays immutable, and external valid/corrupt changes win on read and write',
      () async {
        final kv = _FaultyMemoryKv();
        final store = _store(kv);
        await store.setEnabled(true);
        await store.setFeedback(
          workId: 1,
          vote: TagFeedbackVote.like,
          tags: const <String>['纯爱'],
        );
        await store.saveFolderSnapshot(
          const RecommendFolderSnapshot(
            folderId: 7,
            folderName: '目录',
            taggedWorkIds: <int>[1],
            missingTagCount: 0,
            fetchedPages: 1,
            maxPage: 1,
            capturedAtMs: 1700000000000,
          ),
        );
        await store.saveImportedTags(
          orderedTags: const <String>['纯爱'],
          excludedTags: const <String>['重口'],
        );

        final readsBefore = kv.readCalls;
        final first = await store.inspectState();
        expect(first.isHealthy, isTrue);
        final second = await store.inspectState();
        expect(identical(first.state, second.state), isTrue);
        expect(kv.readCalls, readsBefore + 2);
        expect(
          identical(first.state, (await store.inspectState()).state),
          isTrue,
        );
        expect(() => first.state.feedback.clear(), throwsUnsupportedError);
        expect(
          () => first.state.feedback[1]!.tags.add('x'),
          throwsUnsupportedError,
        );
        expect(
          () => first.state.folderSnapshot!.taggedWorkIds.add(9),
          throwsUnsupportedError,
        );
        expect(
          () => first.state.importedTags.orderedTags.add('x'),
          throwsUnsupportedError,
        );
        expect(() => first.state.styleNames['x'] = 'y', throwsUnsupportedError);

        await store.createStyle('奇幻');
        final v2a = (await store.inspectState()).state;
        final v2b = (await store.inspectState()).state;
        expect(identical(v2a, v2b), isTrue);
        expect(() => v2a.styleNames['x'] = 'y', throwsUnsupportedError);
        expect(() => v2a.otherStyles.clear(), throwsUnsupportedError);
        final defaultStyle = v2a.otherStyles[recommendDefaultStyleId]!;
        expect(() => defaultStyle.feedback.clear(), throwsUnsupportedError);
        expect(
          () => defaultStyle.feedback[1]!.tags.add('x'),
          throwsUnsupportedError,
        );
        expect(
          () => defaultStyle.folderSnapshot!.taggedWorkIds.add(9),
          throwsUnsupportedError,
        );
        expect(
          () => defaultStyle.importedTags.excludedTags.add('x'),
          throwsUnsupportedError,
        );

        // Exact raw mismatch (even whitespace-only) must actually re-read/parse.
        final warmRaw = kv.values[_key]!;
        kv.values[_key] = '$warmRaw ';
        final reparsed = await store.inspectState();
        expect(reparsed.isHealthy, isTrue);
        expect(identical(reparsed.state, v2a), isFalse);
        expect(reparsed.state.styleNames, equals(v2a.styleNames));

        // Externally replaced valid payload with the same schema/rev/seq wins.
        final externalRaw = jsonEncode(
          _v2Payload(
            styles: <Map<String, Object?>>[
              _styleJson(
                recommendDefaultStyleId,
                recommendDefaultStyleName,
                feedback: <String, Object?>{
                  '42': _feedbackJson(1, const <String>['奇幻']),
                },
              ),
            ],
          ),
        );
        kv.values[_key] = externalRaw;
        final replaced = (await store.inspectState()).state;
        expect(replaced.feedback.keys.toList(), equals(<int>[42]));
        expect(replaced.feedback[42]?.vote, TagFeedbackVote.like);
        expect(replaced.feedback[1], isNull);

        final warmedWrite = await store.setFeedback(
          workId: 43,
          vote: TagFeedbackVote.dislike,
          tags: const <String>['纯爱'],
        );
        expect(warmedWrite.state.feedback.keys.toList(), equals(<int>[42, 43]));
        expect(warmedWrite.state.feedback[42]?.vote, TagFeedbackVote.like);

        // External corruption blocks writes and is visible to subsequent reads.
        final writesBeforeCorrupt = kv.writeCalls;
        kv.values[_key] = '{broken';
        final corrupt = await store.inspectState();
        expect(corrupt.isHealthy, isFalse);
        expect(corrupt.issue?.kind, RecommendStorageErrorKind.corruptJson);
        await expectLater(
          store.setFeedback(
            workId: 44,
            vote: TagFeedbackVote.like,
            tags: const <String>['纯爱'],
          ),
          throwsA(isA<RecommendStorageException>()),
        );
        expect(kv.writeCalls, writesBeforeCorrupt);
        expect(kv.values[_key], '{broken');
        expect((await store.inspectState()).state.hasAnyData, isFalse);

        kv.values[_key] = externalRaw;
        final recovered = await store.inspectState();
        expect(recovered.isHealthy, isTrue);
        expect(recovered.state.feedback.keys.toList(), equals(<int>[42]));
      },
    );

    test(
      'fresh store, clear/reset, and read errors never reuse a stale snapshot',
      () async {
        final kv = _FaultyMemoryKv();
        final store = _store(kv);
        await store.setEnabled(true);
        await store.setFeedback(
          workId: 1,
          vote: TagFeedbackVote.like,
          tags: const <String>['纯爱'],
        );
        final raw = kv.values[_key]!;
        final newStore = _store(kv);
        final reloaded = (await newStore.inspectState()).state;
        expect(reloaded.feedback[1]?.tags, equals(const <String>['纯爱']));

        kv.failReads = true;
        await expectLater(store.inspectState(), throwsA(isA<StateError>()));
        kv.failReads = false;

        final externalRaw = jsonEncode(
          _v2Payload(
            styles: <Map<String, Object?>>[
              _styleJson(
                recommendDefaultStyleId,
                recommendDefaultStyleName,
                feedback: <String, Object?>{
                  '7': _feedbackJson(-1, const <String>['奇幻']),
                },
              ),
            ],
            rev: 2,
          ),
        );
        kv.values[_key] = externalRaw;
        final afterReadError = (await store.inspectState()).state;
        expect(afterReadError.feedback[7]?.vote, TagFeedbackVote.dislike);
        expect(afterReadError.feedback[1], isNull);

        final cleared = await store.clearAndDisable();
        expect(cleared.hasAnyData, isFalse);
        expect(kv.values[_key] ?? '', isEmpty);
        expect((await store.inspectState()).state.hasAnyData, isFalse);

        kv.values[_key] = raw;
        final afterReset = (await store.inspectState()).state;
        expect(afterReset.feedback[1]?.tags, equals(const <String>['纯爱']));
      },
    );

    test(
      'failed write does not poison cache for later reads or writes',
      () async {
        final kv = _FaultyMemoryKv();
        final store = _store(kv);
        await store.setEnabled(true);
        await store.setFeedback(
          workId: 1,
          vote: TagFeedbackVote.like,
          tags: const <String>['纯爱'],
        );
        final warm = (await store.inspectState()).state;
        expect(warm.feedback[1]?.vote, TagFeedbackVote.like);
        final rawBefore = kv.values[_key]!;
        final writesBefore = kv.writeCalls;

        kv.failNextWrite = true;
        await expectLater(
          store.setFeedback(
            workId: 2,
            vote: TagFeedbackVote.like,
            tags: const <String>['奇幻'],
          ),
          throwsA(isA<StateError>()),
        );
        expect(kv.writeCalls, writesBefore + 1);
        expect(kv.values[_key], rawBefore);
        final afterFail = (await store.inspectState()).state;
        expect(afterFail.feedback.keys.toList(), equals(<int>[1]));
        expect(afterFail.feedback[2], isNull);

        final next = await store.setFeedback(
          workId: 3,
          vote: TagFeedbackVote.dislike,
          tags: const <String>['机甲'],
        );
        expect(next.state.feedback.keys.toList(), equals(<int>[1, 3]));
        final reloaded = (await _store(kv).inspectState()).state;
        expect(reloaded.feedback.keys.toList(), equals(<int>[1, 3]));

        kv.failNextWriteAfterStore = true;
        await expectLater(
          store.setFeedback(
            workId: 4,
            vote: TagFeedbackVote.like,
            tags: const <String>['日常'],
          ),
          throwsA(isA<StateError>()),
        );
        final afterStoredFailure = (await store.inspectState()).state;
        expect(
          afterStoredFailure.feedback.keys.toList(),
          equals(<int>[1, 3, 4]),
        );
        expect(afterStoredFailure.feedback[4]?.vote, TagFeedbackVote.like);

        final recovered = await store.setFeedback(
          workId: 5,
          vote: TagFeedbackVote.like,
          tags: const <String>['治愈'],
        );
        expect(
          recovered.state.feedback.keys.toList(),
          equals(<int>[1, 3, 4, 5]),
        );
      },
    );

    test(
      'oversized inactive and prior v1 profiles are still cleaned and capped',
      () async {
        final kv = _FaultyMemoryKv();
        kv.values[_key] = jsonEncode(
          _v2Payload(
            styles: <Map<String, Object?>>[
              _styleJson(
                recommendDefaultStyleId,
                recommendDefaultStyleName,
                feedback: <String, Object?>{
                  '900': _feedbackJson(1, const <String>['奇幻']),
                },
              ),
              _styleJson(
                's1',
                '奇幻',
                feedback: _bulkFeedback(maxRecommendFeedbackEntries + 5),
              ),
            ],
            seq: 2,
            rev: 3,
          ),
        );
        final store = _store(kv);
        final mutation = await store.setFeedback(
          workId: 901,
          vote: TagFeedbackVote.like,
          tags: const <String>['纯爱'],
        );
        final capped = mutation.state.otherStyles['s1']!.feedback;
        expect(capped.length, maxRecommendFeedbackEntries);
        expect(capped.keys.first, 6);
        expect(capped.keys.last, 505);
        expect(capped.containsKey(5), isFalse);
        expect(capped[6]?.updatedAtMs, 1700000000006);

        final reloaded = (await _store(kv).inspectState()).state;
        final reloadedCapped = reloaded.otherStyles['s1']!.feedback;
        expect(reloadedCapped.length, maxRecommendFeedbackEntries);
        expect(reloadedCapped.keys.first, 6);
        expect(reloadedCapped.keys.last, 505);

        final v1Kv = _FaultyMemoryKv();
        v1Kv.values[_key] = jsonEncode(<String, Object?>{
          'v': 1,
          'enabled': true,
          'feedback': _bulkFeedback(maxRecommendFeedbackEntries + 5),
          'at': 1700001000000,
        });
        final v1Store = _store(v1Kv);
        final created = await v1Store.createStyle('新风格');
        final migrated = created.otherStyles[recommendDefaultStyleId]!;
        expect(migrated.feedback.length, maxRecommendFeedbackEntries);
        expect(migrated.feedback.keys.first, 6);
        expect(migrated.feedback.keys.last, 505);

        final v1Reloaded = (await _store(v1Kv).inspectState()).state;
        expect(v1Reloaded.activeStyleId, created.activeStyleId);
        final v1Migrated =
            v1Reloaded.otherStyles[recommendDefaultStyleId]!.feedback;
        expect(v1Migrated.length, maxRecommendFeedbackEntries);
        expect(v1Migrated.keys.first, 6);
        expect(v1Migrated.keys.last, 505);
      },
    );

    test(
      'active feedback and folder snapshot caps stay enforced without aliasing caller lists',
      () async {
        final kv = _FaultyMemoryKv();
        kv.values[_key] = jsonEncode(
          _v2Payload(
            styles: <Map<String, Object?>>[
              _styleJson(
                recommendDefaultStyleId,
                recommendDefaultStyleName,
                feedback: _bulkFeedback(maxRecommendFeedbackEntries + 5),
              ),
            ],
          ),
        );
        final store = _store(kv, now: 1700009999999);
        final mutation = await store.setFeedback(
          workId: 900,
          vote: TagFeedbackVote.like,
          tags: const <String>['纯爱'],
        );
        final active = mutation.state.feedback;
        expect(active.length, maxRecommendFeedbackEntries);
        expect(active.containsKey(900), isTrue);
        expect(active.containsKey(1), isFalse);
        expect(active.containsKey(6), isFalse);
        expect(active.containsKey(7), isTrue);
        expect(active.keys.last, 900);
        final activeReloaded = (await _store(kv).inspectState()).state;
        expect(activeReloaded.feedback.length, maxRecommendFeedbackEntries);
        expect(activeReloaded.feedback.containsKey(900), isTrue);
        expect(activeReloaded.feedback.containsKey(1), isFalse);

        final folderKv = _FaultyMemoryKv();
        final folderStore = _store(folderKv);
        await folderStore.setEnabled(true);
        final callerIds = <int>[
          for (var i = maxRecommendFolderWorkIds + 10; i >= 1; i--) i,
        ];
        final saved = await folderStore.saveFolderSnapshot(
          RecommendFolderSnapshot(
            folderId: 7,
            folderName: '目录',
            taggedWorkIds: callerIds,
            missingTagCount: 0,
            fetchedPages: 2,
            maxPage: 3,
            capturedAtMs: 1700000000000,
          ),
        );
        callerIds.clear();
        final savedIds = saved.folderSnapshot!.taggedWorkIds;
        expect(savedIds.length, maxRecommendFolderWorkIds);
        expect(savedIds.first, 1);
        expect(savedIds.last, maxRecommendFolderWorkIds);
        expect(() => savedIds.add(999), throwsUnsupportedError);
        final folderReloaded = (await _store(folderKv).inspectState()).state;
        final reloadedIds = folderReloaded.folderSnapshot!.taggedWorkIds;
        expect(reloadedIds.length, maxRecommendFolderWorkIds);
        expect(reloadedIds.first, 1);
        expect(reloadedIds.last, maxRecommendFolderWorkIds);
      },
    );

    test(
      'non-round-trip folder values are not cached and reload reflects serialized KV',
      () async {
        final kv = _FaultyMemoryKv();
        final store = _store(kv);
        await store.setEnabled(true);
        final saved = await store.saveFolderSnapshot(
          const RecommendFolderSnapshot(
            folderId: 5,
            folderName: '目录',
            taggedWorkIds: <int>[2],
            missingTagCount: 0,
            fetchedPages: 0,
            maxPage: 0,
            capturedAtMs: 1700000000000,
          ),
        );
        // Commit 5b9dbfeb canonicalizes maxPage eagerly against the clamped
        // fetchedPages so saveFolderSnapshot never returns maxPage < fetchedPages.
        expect(saved.folderSnapshot!.fetchedPages, 1);
        expect(saved.folderSnapshot!.maxPage, 1);

        final parsed = (await _store(kv).inspectState()).state;
        expect(parsed.folderSnapshot!.fetchedPages, 1);
        expect(parsed.folderSnapshot!.maxPage, 1);

        final next = await store.setFeedback(
          workId: 2,
          vote: TagFeedbackVote.like,
          tags: const <String>['纯爱'],
        );
        expect(next.state.feedback[2]?.vote, TagFeedbackVote.like);
        final reloaded = (await _store(kv).inspectState()).state;
        expect(reloaded.feedback[2]?.vote, TagFeedbackVote.like);
      },
    );
  });
}
