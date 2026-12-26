import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';

class _MemoryRecommendKv implements RecommendKvStore {
  final Map<String, String> values = <String, String>{};
  int writeCalls = 0;

  @override
  Future<String> read(String key) async => values[key] ?? '';

  @override
  Future<void> write(String key, String value) async {
    writeCalls++;
    values[key] = value;
  }
}

const int _nowMs = 1700005000000;

RecommendStore _store(_MemoryRecommendKv kv) =>
    RecommendStore(kv: kv, nowMs: () => _nowMs);

Map<String, Object?> _feedbackJson(
  int voteCode,
  List<String> tags, {
  int at = 1700000000000,
}) {
  return <String, Object?>{'v': voteCode, 'tags': tags, 'at': at};
}

Map<String, Object?> _folderJson({
  int id = 7,
  String name = '默认目录',
  List<int> ids = const <int>[11],
}) {
  return <String, Object?>{
    'fid': id,
    'name': name,
    'ids': ids,
    'miss': 1,
    'fp': 1,
    'mp': 2,
    'at': 1700000000000,
  };
}

Map<String, Object?> _importedJson({
  List<String> ordered = const <String>['纯爱'],
  List<String> excluded = const <String>['重口'],
}) {
  return <String, Object?>{
    'ord': ordered,
    'exc': excluded,
    'at': 1700000000000,
  };
}

Map<String, Object?> _healthyDefaultStyle() {
  return <String, Object?>{
    'id': 'default',
    'name': '综合',
    'feedback': <String, Object?>{
      '11': _feedbackJson(1, const <String>['纯爱']),
    },
    'folder': _folderJson(),
    'imported': _importedJson(),
    'at': 1700000000000,
  };
}

Map<String, Object?> _healthyNamedStyle() {
  return <String, Object?>{
    'id': 's1',
    'name': '奇幻',
    'feedback': <String, Object?>{
      '22': _feedbackJson(-1, const <String>['奇幻']),
    },
    'at': 1700000000000,
  };
}

Map<String, Object?> _v2Payload({
  required List<Map<String, Object?>> styles,
  String activeStyleId = 'default',
  bool enabled = true,
  int rev = 3,
  int seq = 2,
  int at = 1700001000000,
}) {
  return <String, Object?>{
    'v': 2,
    'enabled': enabled,
    'activeStyleId': activeStyleId,
    'styles': styles,
    'at': at,
    'rev': rev,
    'seq': seq,
  };
}

Future<RecommendStorageException> _expectStorageError(
  Future<dynamic> Function() action,
) async {
  try {
    await Future<dynamic>.sync(action);
  } on RecommendStorageException catch (error) {
    return error;
  }
  fail('expected RecommendStorageException');
}

Future<void> _expectAllMutationsBlocked(
  RecommendStore store,
  _MemoryRecommendKv kv,
  String raw,
  RecommendStorageErrorKind expectedKind, {
  int? corruptedEntryCount,
}) async {
  final snapshot = kv.values[labTagRecommendPropertyKey];
  expect(snapshot, raw);
  final writesBefore = kv.writeCalls;
  final inspected = await store.inspectState();
  final expectedMutation = RecommendFeedbackMutationResult(
    workId: 11,
    previousEntry: null,
    currentEntry: null,
    state: inspected.state,
  );

  final actions = <Future<dynamic> Function()>[
    () => store.setEnabled(true),
    () => store.setEnabled(false),
    () => store.setFeedback(
      workId: 12,
      vote: TagFeedbackVote.like,
      tags: const <String>['纯爱'],
    ),
    () => store.undoFeedbackMutation(expectedMutation),
    () => store.saveFolderSnapshot(
      const RecommendFolderSnapshot(
        folderId: 9,
        folderName: '新目录',
        taggedWorkIds: <int>[11],
        missingTagCount: 0,
      ),
    ),
    () => store.clearFolderSnapshot(),
    () => store.saveImportedTags(
      orderedTags: const <String>['纯爱'],
      excludedTags: const <String>['重口'],
    ),
    () => store.clearImportedTags(),
    () => store.createStyle('新风格'),
    () => store.switchStyle('s1'),
    () => store.renameStyle('s1', '改名'),
    () => store.deleteStyle('s1'),
  ];

  for (final action in actions) {
    final error = await _expectStorageError(action);
    expect(error.kind, expectedKind);
    if (corruptedEntryCount != null) {
      expect(error.corruptedEntryCount, corruptedEntryCount);
    }
  }
  expect(kv.writeCalls, writesBefore);
  expect(kv.values[labTagRecommendPropertyKey], raw);
  final after = await store.inspectState();
  expect(after.state.enabled, inspected.state.enabled);
  expect(after.state.activeStyleId, inspected.state.activeStyleId);
  expect(after.state.feedback, equals(inspected.state.feedback));
  expect(
    after.state.otherStyles.keys,
    equals(inspected.state.otherStyles.keys),
  );
  for (final key in inspected.state.otherStyles.keys) {
    expect(
      after.state.otherStyles[key]?.feedback,
      equals(inspected.state.otherStyles[key]?.feedback),
    );
  }
  expect(after.state.styleNames, equals(inspected.state.styleNames));
  expect(after.issue?.kind, expectedKind);
}

void main() {
  group('RecommendStore v2 partial corruption', () {
    test(
      'bad active feedback keeps healthy state visible and blocks writes',
      () async {
        final kv = _MemoryRecommendKv();
        final defaultStyle = _healthyDefaultStyle();
        defaultStyle['feedback'] = <String, Object?>{
          '11': _feedbackJson(1, const <String>['纯爱']),
          '12': _feedbackJson(5, const <String>['奇幻']),
        };
        final raw = jsonEncode(
          _v2Payload(
            styles: <Map<String, Object?>>[defaultStyle, _healthyNamedStyle()],
          ),
        );
        kv.values[labTagRecommendPropertyKey] = raw;
        final store = _store(kv);

        final inspected = await store.inspectState();
        expect(inspected.isHealthy, isFalse);
        expect(
          inspected.issue?.kind,
          RecommendStorageErrorKind.partialCorruption,
        );
        expect(inspected.issue?.corruptedEntryCount, 1);
        final state = inspected.state;
        expect(state.enabled, isTrue);
        expect(state.activeStyleId, 'default');
        expect(state.usesStyleProfiles, isTrue);
        expect(state.rev, 3);
        expect(state.styleSequence, 2);
        expect(
          state.styleNames,
          equals(<String, String>{'default': '综合', 's1': '奇幻'}),
        );
        expect(state.feedback.keys.toList(), equals(<int>[11]));
        expect(state.feedback[11]?.vote, TagFeedbackVote.like);
        expect(state.feedback[12], isNull);
        expect(state.folderSnapshot?.folderId, 7);
        expect(state.importedTags.orderedTags, equals(<String>['纯爱']));
        expect(state.otherStyles.containsKey('default'), isFalse);
        expect(
          state.otherStyles['s1']?.feedback.keys.toList(),
          equals(<int>[22]),
        );
        expect(
          state.otherStyles['s1']?.feedback[22]?.vote,
          TagFeedbackVote.dislike,
        );
        expect(state.otherStyles['s1']?.feedback[11], isNull);

        final loaded = (await store.inspectState()).state;
        expect(loaded.feedback, equals(state.feedback));
        expect(loaded.otherStyles.keys, equals(state.otherStyles.keys));
        expect(
          loaded.otherStyles['s1']?.feedback,
          equals(state.otherStyles['s1']?.feedback),
        );
        expect(kv.writeCalls, 0);
        expect(kv.values[labTagRecommendPropertyKey], raw);

        await _expectAllMutationsBlocked(
          store,
          kv,
          raw,
          RecommendStorageErrorKind.partialCorruption,
          corruptedEntryCount: 1,
        );

        final cleared = await store.clearAndDisable();
        expect(cleared.enabled, isFalse);
        expect(cleared.activeStyleId, 'default');
        expect(cleared.styleNames.keys.toList(), equals(<String>['default']));
        expect(cleared.hasAnyData, isFalse);
        expect(kv.values[labTagRecommendPropertyKey] ?? '', isEmpty);
        final reenabled = await store.setEnabled(true);
        expect(reenabled.enabled, isTrue);
      },
    );

    test(
      'bad inactive feedback keeps healthy styles isolated with no leak',
      () async {
        final kv = _MemoryRecommendKv();
        final namedStyle = _healthyNamedStyle();
        namedStyle['feedback'] = <String, Object?>{
          '22': _feedbackJson(-1, const <String>['奇幻']),
          'bad-id': _feedbackJson(1, const <String>['奇幻']),
          '23': <String, Object?>{'v': 1, 'tags': <Object?>[]},
          '24': <String, Object?>{
            'v': 1,
            'tags': <String>['机甲'],
            'extra': 1,
          },
        };
        final raw = jsonEncode(
          _v2Payload(
            styles: <Map<String, Object?>>[_healthyDefaultStyle(), namedStyle],
          ),
        );
        kv.values[labTagRecommendPropertyKey] = raw;
        final store = _store(kv);

        final inspected = await store.inspectState();
        expect(
          inspected.issue?.kind,
          RecommendStorageErrorKind.partialCorruption,
        );
        expect(inspected.issue?.corruptedEntryCount, 3);
        final state = inspected.state;
        expect(state.enabled, isTrue);
        expect(state.activeStyleId, 'default');
        expect(state.feedback.keys.toList(), equals(<int>[11]));
        expect(state.feedback[22], isNull);
        expect(state.feedback[23], isNull);
        expect(state.feedback[24], isNull);
        expect(state.otherStyles.keys.toList(), equals(<String>['s1']));
        expect(
          state.otherStyles['s1']?.feedback.keys.toList(),
          equals(<int>[22]),
        );
        expect(
          state.otherStyles['s1']?.feedback[22]?.tags,
          equals(<String>['奇幻']),
        );
        expect(state.otherStyles['s1']?.feedback[11], isNull);
        expect(state.otherStyles['s1']?.feedback[23], isNull);
        expect(state.otherStyles['s1']?.feedback[24], isNull);
        expect(state.styleNames['s1'], '奇幻');
        expect(state.otherStyles['s1']?.updatedAtMs, 1700000000000);

        await _expectAllMutationsBlocked(
          store,
          kv,
          raw,
          RecommendStorageErrorKind.partialCorruption,
          corruptedEntryCount: 3,
        );
      },
    );

    test(
      'partial v2 payload with global opt-in off stays disabled and blocked',
      () async {
        final kv = _MemoryRecommendKv();
        final defaultStyle = _healthyDefaultStyle();
        defaultStyle['feedback'] = <String, Object?>{
          '11': _feedbackJson(1, const <String>['纯爱']),
          '12': <String, Object?>{
            'v': 1,
            'tags': <Object?>[1],
          },
        };
        final raw = jsonEncode(
          _v2Payload(
            styles: <Map<String, Object?>>[defaultStyle, _healthyNamedStyle()],
            enabled: false,
          ),
        );
        kv.values[labTagRecommendPropertyKey] = raw;
        final store = _store(kv);

        final inspected = await store.inspectState();
        expect(
          inspected.issue?.kind,
          RecommendStorageErrorKind.partialCorruption,
        );
        expect(inspected.issue?.corruptedEntryCount, 1);
        expect(inspected.state.enabled, isFalse);
        expect(inspected.state.feedback.keys.toList(), equals(<int>[11]));
        expect(
          inspected.state.otherStyles['s1']?.feedback.keys.toList(),
          equals(<int>[22]),
        );

        await _expectAllMutationsBlocked(
          store,
          kv,
          raw,
          RecommendStorageErrorKind.partialCorruption,
          corruptedEntryCount: 1,
        );
      },
    );
  });

  group('RecommendStore v2 fail-closed identity and structure', () {
    test(
      'corrupt ids, names, structure, and future version stay fail-closed',
      () async {
        final cases = <String, Map<String, Object?>>{
          'invalid style id': _v2Payload(
            styles: <Map<String, Object?>>[
              _healthyDefaultStyle(),
              <String, Object?>{'id': ' s1', 'name': '奇幻'},
            ],
          ),
          'duplicate style id': _v2Payload(
            styles: <Map<String, Object?>>[
              _healthyDefaultStyle(),
              <String, Object?>{'id': 'default', 'name': '奇幻'},
            ],
          ),
          'invalid style name': _v2Payload(
            styles: <Map<String, Object?>>[
              _healthyDefaultStyle(),
              <String, Object?>{'id': 's1', 'name': '  '},
            ],
          ),
          'duplicate style name': _v2Payload(
            styles: <Map<String, Object?>>[
              _healthyDefaultStyle(),
              <String, Object?>{'id': 's1', 'name': '综合'},
            ],
          ),
          'default renamed': _v2Payload(
            styles: <Map<String, Object?>>[
              <String, Object?>{
                'id': 'default',
                'name': '改名',
                'feedback': <String, Object?>{
                  '11': _feedbackJson(1, const <String>['纯爱']),
                },
              },
            ],
          ),
          'missing default style': _v2Payload(
            styles: <Map<String, Object?>>[
              <String, Object?>{'id': 's1', 'name': '奇幻'},
            ],
          ),
          'unknown active style': _v2Payload(
            styles: <Map<String, Object?>>[
              _healthyDefaultStyle(),
              _healthyNamedStyle(),
            ],
            activeStyleId: 's2',
          ),
          'style unknown key': _v2Payload(
            styles: <Map<String, Object?>>[
              <String, Object?>{'id': 'default', 'name': '综合', 'extra': 1},
            ],
          ),
          'seq does not exceed serials': _v2Payload(
            styles: <Map<String, Object?>>[
              _healthyDefaultStyle(),
              _healthyNamedStyle(),
            ],
            seq: 1,
          ),
          'feedback not object': _v2Payload(
            styles: <Map<String, Object?>>[
              <String, Object?>{
                'id': 'default',
                'name': '综合',
                'feedback': <Object?>[],
              },
            ],
          ),
        };

        final expectedKinds = <String, RecommendStorageErrorKind>{
          for (final name in cases.keys)
            name: RecommendStorageErrorKind.invalidStructure,
        };
        for (final entry in expectedKinds.entries) {
          final raw = jsonEncode(cases[entry.key]);
          final kv = _MemoryRecommendKv();
          kv.values[labTagRecommendPropertyKey] = raw;
          final store = _store(kv);

          final inspected = await store.inspectState();
          expect(inspected.isHealthy, isFalse, reason: entry.key);
          expect(inspected.issue?.kind, entry.value, reason: entry.key);
          expect(inspected.state.enabled, isFalse, reason: entry.key);
          expect(inspected.state.feedback, isEmpty, reason: entry.key);
          expect(inspected.state.otherStyles, isEmpty, reason: entry.key);
          expect(inspected.state.usesStyleProfiles, isFalse, reason: entry.key);
          expect(inspected.state.activeStyleId, 'default', reason: entry.key);

          await _expectAllMutationsBlocked(store, kv, raw, entry.value);
        }

        final futureRaw = jsonEncode(<String, Object?>{
          'v': 99,
          'enabled': true,
          'activeStyleId': 'default',
          'styles': <Object?>[],
        });
        final futureKv = _MemoryRecommendKv();
        futureKv.values[labTagRecommendPropertyKey] = futureRaw;
        final futureStore = _store(futureKv);
        final futureInspected = await futureStore.inspectState();
        expect(
          futureInspected.issue?.kind,
          RecommendStorageErrorKind.unsupportedVersion,
        );
        expect(futureInspected.issue?.foundVersion, 99);
        expect(futureInspected.state.hasAnyData, isFalse);
        await _expectAllMutationsBlocked(
          futureStore,
          futureKv,
          futureRaw,
          RecommendStorageErrorKind.unsupportedVersion,
        );
      },
    );
  });
}
