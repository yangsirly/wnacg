import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';

const int _nowMs = 1700005000000;
const String _key = labTagRecommendPropertyKey;
const int _largeChars = 128 * 1024;

class _MemoryKv implements RecommendKvStore {
  final Map<String, String> values = <String, String>{};
  int readCalls = 0;
  int writeCalls = 0;
  bool failReads = false;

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
    values[key] = value;
  }
}

String _largeV2Payload({int entries = 500, String activeId = 'default'}) {
  final feedback = <String, Object?>{};
  for (var workId = 1; workId <= entries; workId++) {
    feedback['$workId'] = <String, Object?>{
      'v': workId.isEven ? 1 : -1,
      'tags': <String>[
        for (var tagIndex = 0; tagIndex < 20; tagIndex++)
          'large_tag_${workId}_${tagIndex}_padding',
      ],
      'at': 1700000000000 + workId,
    };
  }
  return jsonEncode(<String, Object?>{
    'v': 2,
    'enabled': true,
    'activeStyleId': activeId,
    'styles': <Map<String, Object?>>[
      <String, Object?>{
        'id': recommendDefaultStyleId,
        'name': recommendDefaultStyleName,
        'feedback': feedback,
      },
    ],
    'at': 1700001000000,
    'rev': 3,
    'seq': 1,
  });
}

void main() {
  test(
    'large cold payload parses off-thread and warmed read skips parse',
    () async {
      final raw = _largeV2Payload();
      expect(raw.length, greaterThanOrEqualTo(_largeChars));
      final kv = _MemoryKv()..values[_key] = raw;
      final store = RecommendStore(kv: kv, nowMs: () => _nowMs);

      final first = await store.inspectState();
      expect(first.isHealthy, isTrue);
      expect(first.issue, isNull);
      expect(first.state.feedback.length, 500);
      expect(first.state.feedback[1]?.vote, TagFeedbackVote.dislike);
      expect(first.state.feedback[2]?.vote, TagFeedbackVote.like);
      expect(first.state.activeStyleId, recommendDefaultStyleId);

      final readsBefore = kv.readCalls;
      final second = await store.inspectState();
      expect(kv.readCalls, readsBefore + 1);
      expect(identical(first.state, second.state), isTrue);
      expect(
        identical((await store.inspectState()).state, first.state),
        isTrue,
      );

      // Exact raw mismatch (trailing whitespace) forces a fresh cold parse.
      kv.values[_key] = '$raw ';
      final reparsed = await store.inspectState();
      expect(reparsed.isHealthy, isTrue);
      expect(identical(reparsed.state, first.state), isFalse);
      expect(reparsed.state.feedback.length, 500);
      expect(reparsed.state.feedback[2], equals(first.state.feedback[2]));
    },
  );

  test(
    'large malformed and unsupported payloads keep errors and write guard',
    () async {
      final corruptRaw = '{broken${'x' * (_largeChars + 16)}';
      final corruptKv = _MemoryKv()..values[_key] = corruptRaw;
      final corruptStore = RecommendStore(kv: corruptKv, nowMs: () => _nowMs);
      final corrupt = await corruptStore.inspectState();
      expect(corrupt.isHealthy, isFalse);
      expect(corrupt.issue?.kind, RecommendStorageErrorKind.corruptJson);
      expect(corrupt.state.hasAnyData, isFalse);
      await expectLater(
        corruptStore.setFeedback(
          workId: 1,
          vote: TagFeedbackVote.like,
          tags: const <String>['纯爱'],
        ),
        throwsA(isA<RecommendStorageException>()),
      );
      expect(corruptKv.writeCalls, 0);
      expect(corruptKv.values[_key], corruptRaw);

      final unsupportedRaw = jsonEncode(<String, Object?>{
        'v': 99,
        'pad': 'x' * (_largeChars + 16),
      });
      final unsupportedKv = _MemoryKv()..values[_key] = unsupportedRaw;
      final unsupportedStore = RecommendStore(
        kv: unsupportedKv,
        nowMs: () => _nowMs,
      );
      final unsupported = await unsupportedStore.inspectState();
      expect(unsupported.isHealthy, isFalse);
      expect(
        unsupported.issue?.kind,
        RecommendStorageErrorKind.unsupportedVersion,
      );
      expect(unsupported.issue?.foundVersion, 99);
      await expectLater(
        unsupportedStore.setEnabled(true),
        throwsA(isA<RecommendStorageException>()),
      );
      expect(unsupportedKv.writeCalls, 0);
      expect(unsupportedKv.values[_key], unsupportedRaw);

      final invalidRaw = _largeV2Payload(activeId: 'missing');
      expect(invalidRaw.length, greaterThanOrEqualTo(_largeChars));
      final invalidKv = _MemoryKv()..values[_key] = invalidRaw;
      final invalidStore = RecommendStore(kv: invalidKv, nowMs: () => _nowMs);
      final invalid = await invalidStore.inspectState();
      expect(invalid.isHealthy, isFalse);
      expect(invalid.issue?.kind, RecommendStorageErrorKind.invalidStructure);
      expect(invalid.state.hasAnyData, isFalse);
      await expectLater(
        invalidStore.setFeedback(
          workId: 1,
          vote: TagFeedbackVote.like,
          tags: const <String>['纯爱'],
        ),
        throwsA(isA<RecommendStorageException>()),
      );
      expect(invalidKv.writeCalls, 0);
      expect(invalidKv.values[_key], invalidRaw);
    },
  );

  test(
    'large payload read error propagates and does not poison cache',
    () async {
      final raw = _largeV2Payload();
      final kv = _MemoryKv()..values[_key] = raw;
      final store = RecommendStore(kv: kv, nowMs: () => _nowMs);

      final warm = await store.inspectState();
      expect(warm.isHealthy, isTrue);

      kv.failReads = true;
      await expectLater(store.inspectState(), throwsA(isA<StateError>()));
      kv.failReads = false;

      final recovered = await store.inspectState();
      expect(recovered.isHealthy, isTrue);
      expect(identical(recovered.state, warm.state), isFalse);
      expect(recovered.state.feedback.length, 500);
    },
  );
}
