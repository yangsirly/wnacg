import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/local_backup.dart';
import 'package:wnacg/backend/portable_property_registry.dart';
import 'package:wnacg/backend/storage.dart' as storage;

const _key = 'lab_tag_recommend_v1';
const _feedback = <String, Object?>{
  '42': <String, Object?>{
    'v': 1,
    'tags': <String>['private-like'],
    'at': 1700000000001,
  },
};
const _folder = <String, Object?>{
  'fid': 'private-folder-id',
  'name': '本机文件夹',
  'ids': <int>[11],
  'at': 1700000000002,
};
const _imported = <String, Object?>{
  'ord': <String>['private-import'],
  'exc': <String>['private-exclusion'],
  'at': 1700000000003,
};

void main() {
  late Directory root;
  const engine = LocalBackupEngine();

  setUp(() async {
    root = await Directory.systemTemp.createTemp('wnacg-backup54-');
    await storage.initStorage(root: root.path);
  });

  tearDown(() async {
    await storage.closeStorage();
    if (root.existsSync()) await root.delete(recursive: true);
  });

  test(
    'export preserves validated recommend rules while stripping folder and seq; same-device restore keeps local folder',
    () async {
      final live = _recommend(
        <Object?>[
          _style(
            'default',
            '综合',
            feedback: _feedback,
            folder: _folder,
            imported: _imported,
            at: 1700000000004,
          ),
          _style('local-only', '本机样式', feedback: _feedback),
        ],
        seq: 9,
        at: 1700000000009,
      );
      await _writeRecommend(live);

      final bytes = await engine.exportBackup();
      final exported = utf8.decode(bytes);
      for (final strippedValue in <String>[
        'folder',
        'private-folder-id',
        '"seq"',
      ]) {
        expect(exported, isNot(contains(strippedValue)), reason: strippedValue);
      }
      for (final preservedValue in <String>[
        'feedback',
        'imported',
        'private-like',
        'private-import',
        'private-exclusion',
      ]) {
        expect(exported, contains(preservedValue), reason: preservedValue);
      }
      final preview = await engine.previewBackup(bytes);
      await engine.restoreBackup(preview, confirmed: true);

      final after = await _stored();
      expect(after['enabled'], true);
      expect(after['activeStyleId'], 'default');
      expect(after['seq'], 9);
      expect(after['at'], 1700000000009);
      expect(_styleIn(after, 'default'), containsPair('feedback', _feedback));
      expect(_styleIn(after, 'default'), containsPair('folder', _folder));
      expect(_styleIn(after, 'default'), containsPair('imported', _imported));
      expect(_styleIn(after, 'default')['at'], 1700000000004);
      expect(_styleIn(after, 'local-only')['feedback'], _feedback);
    },
  );

  test(
    'legacy v1 backup changes enabled and merges valid feedback without collapsing live v2 styles',
    () async {
      await _writeRecommend(
        _recommend(
          <Object?>[
            _style('default', '综合', feedback: _feedback),
            _style('local-only', '本机样式', feedback: _feedback),
          ],
          enabled: true,
          seq: 4,
        ),
      );
      final preview = await engine.previewBackup(
        _backupBytes(<String, Object?>{
          'v': 1,
          'enabled': false,
          'feedback': <String, Object?>{
            '99': <String, Object?>{
              'v': 1,
              'tags': <String>['v1-tag'],
              'at': 1700000000099,
            },
          },
        }),
      );

      await engine.restoreBackup(preview, confirmed: true);

      final after = await _stored();
      expect(after['v'], 2);
      expect(after['enabled'], false);
      expect(after['seq'], 4);
      expect(_styleIn(after, 'default')['feedback'], <String, Object?>{
        ..._feedback,
        '99': <String, Object?>{
          'v': 1,
          'tags': <String>['v1-tag'],
          'at': 1700000000099,
        },
      });
      expect(_styleIn(after, 'local-only')['feedback'], _feedback);
    },
  );

  test(
    'restore merges against current storage, not the state seen at preview',
    () async {
      final preview = await engine.previewBackup(
        _backupBytes(
          _backupV2(
            enabled: false,
            active: 'remote-only',
            styles: <Object?>[
              _style('default', '综合'),
              _style('remote-only', '远端样式'),
            ],
          ),
        ),
      );
      await _writeRecommend(
        _recommend(
          <Object?>[
            _style('default', '综合', feedback: _feedback, folder: _folder),
            _style('added-after-preview', '新本机样式', feedback: _feedback),
          ],
          enabled: true,
          seq: 27,
          at: 1700000000027,
        ),
      );

      final result = await engine.restoreBackup(preview, confirmed: true);

      final after = await _stored();
      expect(result.propertiesReplaced, 1);
      expect(after['enabled'], false);
      expect(after['activeStyleId'], 'remote-only');
      expect(after['seq'], 27);
      expect(after['at'], 1700000000027);
      expect(_styleIn(after, 'default')['name'], '综合');
      expect(_styleIn(after, 'default')['feedback'], _feedback);
      expect(_styleIn(after, 'default')['folder'], _folder);
      expect(_styleIn(after, 'added-after-preview')['feedback'], _feedback);
      expect(_styleIn(after, 'remote-only'), <String, Object?>{
        'id': 'remote-only',
        'name': '远端样式',
      });
    },
  );

  test(
    'same style id with a different name preserves local name and merges rules with warning',
    () async {
      await _writeRecommend(
        _recommend(<Object?>[
          _style('default', '综合'),
          _style('shared-id', '本机名称', feedback: _feedback),
        ], seq: 5),
      );
      final preview = await engine.previewBackup(
        _backupBytes(
          _backupV2(
            enabled: true,
            active: 'shared-id',
            styles: <Object?>[
              _style('default', '综合'),
              _style(
                'shared-id',
                '另一身份',
                imported: const <String, Object?>{
                  'ord': <String>['backup-tag'],
                  'at': 1700000000050,
                },
              ),
            ],
          ),
        ),
      );

      final result = await engine.restoreBackup(preview, confirmed: true);

      final after = await _stored();
      expect(result.propertiesReplaced, 1);
      expect(result.warnings, isNotEmpty);
      expect(result.warnings.first, contains('本机名称'));
      expect(_styleIn(after, 'shared-id')['name'], '本机名称');
      expect(_styleIn(after, 'shared-id')['feedback'], _feedback);
      expect(_styleIn(after, 'shared-id')['imported'], <String, Object?>{
        'ord': <String>['backup-tag'],
        'at': 1700000000050,
      });
      expect(after['activeStyleId'], 'shared-id');
    },
  );

  test(
    'capacity conflict preserves all live styles, skips excess backup styles, and protects activeStyleId',
    () async {
      final localStyles = <Object?>[
        _style('default', '综合', feedback: _feedback),
        for (var i = 1; i < 12; i++)
          _style('local-$i', '本机$i', feedback: _feedback),
      ];
      final live = _recommend(localStyles, enabled: true, seq: 31);
      await _writeRecommend(live);
      final preview = await engine.previewBackup(
        _backupBytes(
          _backupV2(
            enabled: false,
            active: 'backup-only',
            styles: <Object?>[
              _style('default', '综合'),
              _style('backup-only', '备份样式'),
            ],
          ),
        ),
      );

      final result = await engine.restoreBackup(preview, confirmed: true);

      final after = await _stored();
      expect(result.propertiesReplaced, 1);
      expect(result.warnings.join('\n'), contains('12 个上限'));
      expect(after['enabled'], isFalse);
      expect(after['activeStyleId'], 'default');
      expect((after['styles'] as List), hasLength(12));
      expect(
        (after['styles'] as List).cast<Map>().any(
          (s) => s['id'] == 'backup-only',
        ),
        isFalse,
      );
    },
  );

  test('oversized live metadata is preserved rather than truncated', () async {
    final live = _recommend(<Object?>[
      _style(
        'default',
        '综合',
        feedback: <String, Object?>{
          'local-payload': 'x' * LocalBackupEngine.maxBackupBytes,
        },
      ),
    ], seq: 44);
    await _writeRecommend(live);
    final preview = await engine.previewBackup(
      _backupBytes(
        _backupV2(
          enabled: false,
          active: 'default',
          styles: <Object?>[
            _style('default', '综合'),
            _style('backup-only', '备份样式'),
          ],
        ),
      ),
    );

    await engine.restoreBackup(preview, confirmed: true);

    expect(await _stored(), live);
  });

  test(
    'export sanitizes recommend profile over 512 KiB with folder snapshots and hydrated SQLite feedback',
    () async {
      final largeFolder = <String, Object?>{
        'fid': 'huge-folder',
        'name': '大收藏夹',
        'ids': List<int>.generate(100000, (i) => i + 100000),
        'at': 1700000000100,
      };
      final live = _recommend(
        <Object?>[
          _style('default', '综合', folder: largeFolder, at: 1700000000101),
          _style('s1', '夜间风格'),
        ],
        enabled: true,
        active: 's1',
        seq: 12,
      );
      final encodedLive = jsonEncode(live);
      expect(encodedLive.length, greaterThan(512 * 1024));
      await _writeRecommend(live);
      await storage.upsertRecommendFeedbackRow(
        const storage.RecommendFeedbackRow(
          accountScope: 'guest',
          styleId: 'default',
          workId: 5001,
          vote: 1,
          tagsJson: '["纯爱"]',
          updatedAt: 1700000000200,
        ),
      );

      final bytes = await engine.exportBackup(
        categories: const <LocalBackupCategory>{
          LocalBackupCategory.recommendStyles,
        },
      );
      final decoded = jsonDecode(utf8.decode(bytes)) as Map<String, Object?>;
      final props = (decoded['properties'] as Map).cast<String, String>();
      expect(props.containsKey(_key), isTrue);
      final exportedRecommend =
          jsonDecode(props[_key]!) as Map<String, dynamic>;
      expect(exportedRecommend['v'], 2);
      expect(exportedRecommend['enabled'], isTrue);
      expect(exportedRecommend['activeStyleId'], 's1');
      final styles = (exportedRecommend['styles'] as List).cast<Map>();
      expect(styles.map((s) => s['id']).toList(), <String>['default', 's1']);
      expect(styles.first.containsKey('folder'), isFalse);
      expect(styles.first.containsKey('feedback'), isFalse);
    },
  );

  test(
    'restore merges small backup onto local recommend profile over 512 KiB while preserving local folder snapshots',
    () async {
      final largeFolder = <String, Object?>{
        'fid': 'huge-local-folder',
        'name': '本地大收藏夹',
        'ids': List<int>.generate(100000, (i) => i + 200000),
        'at': 1700000000300,
      };
      final live = _recommend(
        <Object?>[
          _style('default', '综合', folder: largeFolder, at: 1700000000301),
        ],
        enabled: true,
        active: 'default',
        seq: 5,
      );
      expect(jsonEncode(live).length, greaterThan(512 * 1024));
      await _writeRecommend(live);

      final preview = await engine.previewBackup(
        _backupBytes(
          _backupV2(
            enabled: false,
            active: 'backup-style',
            styles: <Object?>[
              _style('default', '综合'),
              _style('backup-style', '恢复风格'),
            ],
          ),
        ),
      );

      final result = await engine.restoreBackup(
        preview,
        confirmed: true,
        categories: const <LocalBackupCategory>{
          LocalBackupCategory.recommendStyles,
        },
      );
      expect(result.propertiesReplaced, 1);

      final after = await _stored();
      expect(after['enabled'], isFalse);
      expect(after['activeStyleId'], 'backup-style');
      expect(_styleIn(after, 'default')['folder'], largeFolder);
      expect(_styleIn(after, 'backup-style')['name'], '恢复风格');
    },
  );

  test(
    'discoverRules exports and restores lab_discover_feed_exclusions_enabled_v1 and parses older backups without it',
    () async {
      await storage.writeProperties(<String, String>{
        portableDiscoverEnabledKey: 'true',
        portableDiscoverFeedExclusionsEnabledKey: 'true',
      });

      final bytes = await engine.exportBackup(
        categories: const <LocalBackupCategory>{
          LocalBackupCategory.discoverRules,
        },
      );
      final decoded = jsonDecode(utf8.decode(bytes)) as Map<String, Object?>;
      final props = (decoded['properties'] as Map).cast<String, String>();
      expect(props[portableDiscoverFeedExclusionsEnabledKey], 'true');

      await storage.writeProperty(
        portableDiscoverFeedExclusionsEnabledKey,
        'false',
      );
      final preview = await engine.previewBackup(bytes);
      await engine.restoreBackup(
        preview,
        confirmed: true,
        categories: const <LocalBackupCategory>{
          LocalBackupCategory.discoverRules,
        },
      );
      expect(
        await storage.readProperty(portableDiscoverFeedExclusionsEnabledKey),
        'true',
      );

      // Older backup omitting lab_discover_feed_exclusions_enabled_v1 parses cleanly.
      final legacyBytes = utf8.encode(
        jsonEncode(<String, Object?>{
          'format': 'wnacg-local-backup',
          'v': localBackupFormatVersion,
          'createdAt': 1700000000000,
          'history': const <Object?>[],
          'properties': <String, String>{portableDiscoverEnabledKey: 'true'},
        }),
      );
      final legacyPreview = await engine.previewBackup(legacyBytes);
      expect(legacyPreview.counts['discoverRules'], isNotNull);
    },
  );

  test('v1 live feedback survives a v1 enabled-state restore', () async {
    const live = <String, Object?>{
      'v': 1,
      'enabled': true,
      'feedback': <String, Object?>{'local-signal': 1},
      'at': 1700000000042,
    };
    await _writeRecommend(live);
    final preview = await engine.previewBackup(
      _backupBytes(<String, Object?>{'v': 1, 'enabled': false}),
    );

    await engine.restoreBackup(preview, confirmed: true);

    final after = await _stored();
    expect(after['v'], 1);
    expect(after['enabled'], false);
    expect(after['feedback'], live['feedback']);
    expect(after['at'], 1700000000042);
  });
}

Map<String, Object?> _style(
  String id,
  String name, {
  Object? feedback,
  Object? folder,
  Object? imported,
  int? at,
}) => <String, Object?>{
  'id': id,
  'name': name,
  'feedback': ?feedback,
  'folder': ?folder,
  'imported': ?imported,
  'at': ?at,
};

Map<String, Object?> _recommend(
  List<Object?> styles, {
  bool enabled = true,
  String active = 'default',
  int? seq,
  int? at,
}) => <String, Object?>{
  'v': 2,
  'enabled': enabled,
  'activeStyleId': active,
  'seq': ?seq,
  'at': ?at,
  'styles': styles,
};

Map<String, Object?> _backupV2({
  required bool enabled,
  required String active,
  required List<Object?> styles,
}) => <String, Object?>{
  'v': 2,
  'enabled': enabled,
  'activeStyleId': active,
  'styles': styles,
};

Future<void> _writeRecommend(Map<String, Object?> value) =>
    storage.writeProperty(_key, jsonEncode(value));

Future<Map> _stored() async =>
    jsonDecode(await storage.readProperty(_key)) as Map;

List<int> _backupBytes(Map<String, Object?> recommend) => utf8.encode(
  jsonEncode(<String, Object?>{
    'format': 'wnacg-local-backup',
    'v': 1,
    'createdAt': 0,
    'history': <Object?>[],
    'properties': <String, String>{_key: jsonEncode(recommend)},
  }),
);

Map _styleIn(Map state, String id) =>
    (state['styles'] as List).cast<Map>().firstWhere((s) => s['id'] == id);
