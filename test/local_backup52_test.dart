import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/local_backup.dart';
import 'package:wnacg/backend/storage.dart' as storage;

void main() {
  late Directory sourceRoot;
  late Directory restoreRoot;

  setUp(() async {
    sourceRoot = await Directory.systemTemp.createTemp(
      'wnacg-backup52-source-',
    );
    restoreRoot = await Directory.systemTemp.createTemp(
      'wnacg-backup52-restore-',
    );
    await storage.initStorage(root: sourceRoot.path);
  });

  tearDown(() async {
    await storage.closeStorage();
    if (sourceRoot.existsSync()) {
      await sourceRoot.delete(recursive: true);
    }
    if (restoreRoot.existsSync()) {
      await restoreRoot.delete(recursive: true);
    }
  });

  test('rejects malformed backup without mutating storage', () async {
    await storage.writeProperty('appearance.simple_mode', 'true');
    final engine = const LocalBackupEngine();

    await expectLater(
      engine.previewBackup(
        utf8.encode(
          '{"format":"wnacg-local-backup","v":1,"createdAt":0,'
          '"history":[],"properties":{"unknown":"danger"}}',
        ),
      ),
      throwsA(isA<FormatException>()),
    );
    expect(await storage.readProperty('appearance.simple_mode'), 'true');
  });

  test('exports, previews and restores the bounded local snapshot', () async {
    await storage.writeProperty('appearance.simple_mode', 'true');
    await storage.db.insert('view_log', <String, Object?>{
      'comic_id': 42,
      'title': '本地历史',
      'cover': 'https://not-in-backup.example/cover.jpg',
      'favourite_id': 99,
      'last_page': 7,
      'viewed_at': 100,
    });
    final engine = const LocalBackupEngine();
    final bytes = await engine.exportBackup();
    final preview = await engine.previewBackup(bytes);

    expect(preview.formatVersion, 1);
    expect(preview.counts['history'], 1);
    expect(preview.counts['properties'], 1);
    expect(preview.replacementScope, contains('本地'));

    await storage.closeStorage();
    await storage.initStorage(root: restoreRoot.path);
    final result = await engine.restoreBackup(preview, confirmed: true);

    expect(result.historyImported, 1);
    expect(await storage.readProperty('appearance.simple_mode'), 'true');
    final restoredRows = await storage.db.query(
      'view_log',
      columns: const <String>['last_page'],
      where: 'comic_id = ?',
      whereArgs: const <Object?>[42],
    );
    expect(restoredRows.single['last_page'], 7);
  });

  test('sanitizes recommend v1 and v2 before restore', () async {
    final engine = const LocalBackupEngine();
    await expectLater(
      engine.previewBackup(
        utf8.encode(
          _backupJson(<String, Object?>{
            'v': 1,
            'enabled': true,
            'feedback': <String, Object?>{'secret': 'x'},
          }),
        ),
      ),
      throwsA(isA<FormatException>()),
    );
    final v1 = await engine.previewBackup(
      utf8.encode(
        _backupJson(<String, Object?>{
          'v': 1,
          'enabled': true,
          'folder': <String, Object?>{
            'fid': 1,
            'ids': <int>[1],
          },
          'feedback': <String, Object?>{
            '12': <String, Object?>{
              'v': 1,
              'tags': <String>['校园'],
              'at': 500,
            },
          },
          'imported': <String, Object?>{
            'ord': <String>['恋爱'],
            'at': 500,
          },
        }),
      ),
    );
    await storage.closeStorage();
    await storage.initStorage(root: restoreRoot.path);
    await engine.restoreBackup(v1, confirmed: true);
    final legacy =
        jsonDecode((await storage.readProperty('lab_tag_recommend_v1'))) as Map;
    expect(legacy, <String, Object?>{
      'v': 1,
      'enabled': true,
      'feedback': <String, Object?>{
        '12': <String, Object?>{
          'v': 1,
          'tags': <String>['校园'],
          'at': 500,
        },
      },
      'imported': <String, Object?>{
        'ord': <String>['恋爱'],
        'at': 500,
      },
    });

    await expectLater(
      engine.previewBackup(
        utf8.encode(
          _backupJson(<String, Object?>{
            'v': 2,
            'enabled': true,
            'activeStyleId': 'missing',
            'styles': <Object?>[
              <String, Object?>{'id': 'default', 'name': '综合'},
            ],
          }),
        ),
      ),
      throwsA(isA<FormatException>()),
    );
    // Malformed feedback/imported payloads in v2 must be rejected.
    await expectLater(
      engine.previewBackup(
        utf8.encode(
          _backupJson(<String, Object?>{
            'v': 2,
            'enabled': true,
            'activeStyleId': 'default',
            'styles': <Object?>[
              <String, Object?>{
                'id': 'default',
                'name': '综合',
                'folder': <String, Object?>{'fid': 'remote'},
                'feedback': <String, Object?>{'remote': true},
                'imported': <String, Object?>{'x': 1},
              },
            ],
          }),
        ),
      ),
      throwsA(isA<FormatException>()),
    );
    final v2 = await engine.previewBackup(
      utf8.encode(
        _backupJson(<String, Object?>{
          'v': 2,
          'enabled': true,
          'activeStyleId': 'default',
          'styles': <Object?>[
            <String, Object?>{
              'id': 'default',
              'name': '综合',
              'folder': <String, Object?>{'fid': 'remote'},
              'feedback': <String, Object?>{
                '101': <String, Object?>{
                  'v': 1,
                  'tags': <String>['纯爱'],
                  'at': 1000,
                },
              },
              'imported': <String, Object?>{
                'ord': <String>['奇幻'],
                'exc': <String>['重口'],
                'at': 1000,
              },
            },
          ],
        }),
      ),
    );
    await engine.restoreBackup(v2, confirmed: true);
    final safe =
        jsonDecode((await storage.readProperty('lab_tag_recommend_v1'))) as Map;
    final defaultStyle = (safe['styles'] as List).cast<Map>().single;
    expect(defaultStyle['id'], 'default');
    expect(defaultStyle['name'], '综合');
    expect(defaultStyle.containsKey('folder'), isFalse);
    expect(defaultStyle['feedback'], <String, Object?>{
      '12': <String, Object?>{
        'v': 1,
        'tags': <String>['校园'],
        'at': 500,
      },
      '101': <String, Object?>{
        'v': 1,
        'tags': <String>['纯爱'],
        'at': 1000,
      },
    });
    expect(defaultStyle['imported'], <String, Object?>{
      'ord': <String>['恋爱', '奇幻'],
      'exc': <String>['重口'],
      'at': 1000,
    });
    expect(
      safe.keys,
      containsAll(<String>['v', 'enabled', 'activeStyleId', 'styles']),
    );
    expect(safe.containsKey('folder'), isFalse);
  });

  test(
    'accepts discover targets and counts shelf marker map entries',
    () async {
      final engine = const LocalBackupEngine();
      final bytes = utf8.encode(
        jsonEncode(<String, Object?>{
          'format': 'wnacg-local-backup',
          'v': 1,
          'createdAt': 0,
          'history': <Object?>[],
          'properties': <String, String>{
            'lab_discover_rules_v1:updates': jsonEncode(<String, Object?>{
              'v': 1,
              'rules': <Object?>[
                <String, Object?>{
                  'id': 'tag-rule',
                  'kind': 'subscribe',
                  'keyword': '奇幻',
                  'target': 'tag',
                },
              ],
            }),
            'lab_shelf_markers_v1': jsonEncode(<String, Object?>{
              'v': 1,
              'items': <String, Object?>{
                '10': <String, Object?>{'rl': true},
                '11': <String, Object?>{'la': 3},
              },
            }),
          },
        }),
      );
      final preview = await engine.previewBackup(bytes);

      expect(preview.counts['discoverRules'], 1);
      expect(preview.counts['shelfItems'], 2);
    },
  );
}

String _backupJson(Map<String, Object?> recommend) =>
    jsonEncode(<String, Object?>{
      'format': 'wnacg-local-backup',
      'v': 1,
      'createdAt': 0,
      'history': <Object?>[],
      'properties': <String, String>{
        'lab_tag_recommend_v1': jsonEncode(recommend),
      },
    });
