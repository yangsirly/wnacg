import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/storage.dart' as storage;
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';

class _MemoryKv implements RecommendKvStore {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String> read(String key) async => values[key] ?? '';

  @override
  Future<void> write(String key, String value) async {
    if (value.isEmpty) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }
}

void main() {
  const origin = 'https://www.wnacg.buzz';
  const retiredOrigin = 'https://www.wn01.shop';
  const accountScopeA =
      'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
  const accountScopeB =
      'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';

  String v2LegacyPayload({bool enabled = true}) => jsonEncode(<String, Object?>{
    'v': 2,
    'enabled': enabled,
    'activeStyleId': 'default',
    'seq': 3,
    'rev': 5,
    'at': 1700000000100,
    'styles': <Map<String, Object?>>[
      <String, Object?>{
        'id': 'default',
        'name': '综合',
        'feedback': <String, Object?>{
          '101': <String, Object?>{
            'v': 1,
            'tags': <String>['纯爱', '全彩'],
            'at': 1700000000010,
          },
          '202': <String, Object?>{
            'v': -1,
            'tags': <String>['猎奇'],
            'at': 1700000000020,
          },
        },
        'imported': <String, Object?>{
          'ord': <String>['甜'],
          'exc': <String>['恐怖'],
          'at': 1700000000030,
        },
        'at': 1700000000040,
      },
      <String, Object?>{
        'id': 's2',
        'name': '深夜',
        'feedback': <String, Object?>{
          '303': <String, Object?>{
            'v': 1,
            'tags': <String>['科幻'],
            'at': 1700000000050,
          },
        },
        'at': 1700000000060,
      },
    ],
  });

  group('v1.2.0 -> v1.3.0 reading preference upgrade recovery', () {
    test(
      'restores switch state, feedback, imported tags, and styles from legacy origin scope without deleting legacy data',
      () async {
        final kv = _MemoryKv();
        final legacyScope = recommendLegacyOriginScopeId(origin);
        final legacyKey = '${labTagRecommendPropertyKey}_$legacyScope';
        final rawLegacy = v2LegacyPayload(enabled: true);
        kv.values[legacyKey] = rawLegacy;

        final store = RecommendStore(
          kv: kv,
          scopeProvider: () => accountScopeA,
          legacyOriginScopesProvider: () => <String>[legacyScope],
        );

        final restored = await store.loadState();
        expect(restored.enabled, isTrue);
        expect(restored.feedback[101]?.vote, TagFeedbackVote.like);
        expect(restored.feedback[202]?.vote, TagFeedbackVote.dislike);
        expect(restored.importedTags.orderedTags, <String>['甜']);
        expect(restored.importedTags.excludedTags, <String>['恐怖']);
        expect(restored.styleNames['s2'], '深夜');
        expect(
          restored.otherStyles['s2']?.feedback[303]?.vote,
          TagFeedbackVote.like,
        );

        // Legacy payload stays intact and claim flag records the claiming scope.
        expect(kv.values[legacyKey], rawLegacy);
        expect(
          kv.values['$recommendLegacyOriginClaimedKeyPrefix$legacyScope'],
          recommendAccountScopeId(accountScopeA),
        );
      },
    );

    test(
      'still restores legacy records when user already toggled switch back ON under new empty scope',
      () async {
        final kv = _MemoryKv();
        final legacyScope = recommendLegacyOriginScopeId(origin);
        final legacyKey = '${labTagRecommendPropertyKey}_$legacyScope';
        kv.values[legacyKey] = v2LegacyPayload(enabled: true);

        final newKey = recommendStorageKeyForScope(accountScopeA);
        kv.values[newKey] = jsonEncode(<String, Object?>{
          'v': 1,
          'enabled': true,
          'at': 1700000999999,
        });

        final store = RecommendStore(
          kv: kv,
          scopeProvider: () => accountScopeA,
          legacyOriginScopesProvider: () => <String>[legacyScope],
        );

        final restored = await store.loadState();
        expect(restored.enabled, isTrue);
        expect(restored.feedback[101]?.vote, TagFeedbackVote.like);
        expect(restored.feedback[202]?.vote, TagFeedbackVote.dislike);
        expect(restored.styleNames['s2'], '深夜');
      },
    );

    test(
      'second account cannot steal a claimed legacy bucket and reset stays idempotent',
      () async {
        final kv = _MemoryKv();
        final legacyScope = recommendLegacyOriginScopeId(origin);
        kv.values['${labTagRecommendPropertyKey}_$legacyScope'] =
            v2LegacyPayload(enabled: true);

        var activeScope = accountScopeA;
        final store = RecommendStore(
          kv: kv,
          scopeProvider: () => activeScope,
          legacyOriginScopesProvider: () => <String>[legacyScope],
        );

        expect((await store.loadState()).feedback.containsKey(101), isTrue);

        // Account A clears all data; reloading must NOT re-import legacy data.
        await store.clearAndDisable();
        store.invalidateMemoryCache();
        final afterClear = await store.loadState();
        expect(afterClear.enabled, isFalse);
        expect(afterClear.feedback, isEmpty);

        // Account B must stay clean and cannot claim Account A's legacy bucket.
        activeScope = accountScopeB;
        store.invalidateMemoryCache();
        final stateB = await store.loadState();
        expect(stateB.enabled, isFalse);
        expect(stateB.feedback, isEmpty);
      },
    );

    test(
      'losslessly merges legacy records when new scope already has user data without overwriting newer entries',
      () async {
        final kv = _MemoryKv();
        final legacyScope = recommendLegacyOriginScopeId(origin);
        final legacyKey = '${labTagRecommendPropertyKey}_$legacyScope';
        kv.values[legacyKey] = v2LegacyPayload(enabled: true);

        final newKey = recommendStorageKeyForScope(accountScopeA);
        kv.values[newKey] = jsonEncode(<String, Object?>{
          'v': 1,
          'enabled': true,
          'feedback': <String, Object?>{
            '999': <String, Object?>{
              'v': 1,
              'tags': <String>['新作'],
              'at': 1700001000000,
            },
            '101': <String, Object?>{
              'v': -1,
              'tags': <String>['新踩覆盖'],
              'at': 1700001000010,
            },
          },
          'at': 1700001000010,
        });

        final store = RecommendStore(
          kv: kv,
          scopeProvider: () => accountScopeA,
          legacyOriginScopesProvider: () => <String>[legacyScope],
        );

        final loaded = await store.loadState();
        // Existing new entry 999 is preserved; newer conflict on 101 wins.
        expect(loaded.feedback[999]?.vote, TagFeedbackVote.like);
        expect(loaded.feedback[101]?.vote, TagFeedbackVote.dislike);
        expect(loaded.feedback[101]?.tags, <String>['新踩覆盖']);
        // Legacy-only feedback, imported tags, and styles are merged in.
        expect(loaded.feedback[202]?.vote, TagFeedbackVote.dislike);
        expect(loaded.importedTags.orderedTags, <String>['甜']);
        expect(loaded.importedTags.excludedTags, <String>['恐怖']);
        expect(loaded.styleNames['s2'], '深夜');
        expect(
          loaded.otherStyles['s2']?.feedback[303]?.vote,
          TagFeedbackVote.like,
        );

        // Reloading stays idempotent and does not duplicate or overwrite data.
        store.invalidateMemoryCache();
        final reloaded = await store.loadState();
        expect(reloaded.feedback.keys.toSet(), <int>{101, 202, 999});
        expect(reloaded.styleNames['s2'], '深夜');
      },
    );

    test('never auto-migrates guest key into a logged-in account', () async {
      final kv = _MemoryKv();
      kv.values[labTagRecommendPropertyKey] = v2LegacyPayload(enabled: true);
      final legacyScope = recommendLegacyOriginScopeId(origin);

      final store = RecommendStore(
        kv: kv,
        scopeProvider: () => accountScopeA,
        legacyOriginScopesProvider: () => <String>[legacyScope],
      );

      final loaded = await store.loadState();
      expect(loaded.enabled, isFalse);
      expect(loaded.feedback, isEmpty);
    });

    test(
      'defaultLegacyRecommendOriginScopes includes retired preset hosts',
      () {
        host_config.host = origin;
        final scopes = defaultLegacyRecommendOriginScopes();
        expect(scopes.first, recommendLegacyOriginScopeId(origin));
        expect(scopes, contains(recommendLegacyOriginScopeId(retiredOrigin)));
      },
    );

    test(
      'setEnabled(true) recovers legacy state instead of overwriting with empty shell',
      () async {
        final kv = _MemoryKv();
        final legacyScope = recommendLegacyOriginScopeId(origin);
        kv.values['${labTagRecommendPropertyKey}_$legacyScope'] =
            v2LegacyPayload(enabled: false);

        final store = RecommendStore(
          kv: kv,
          scopeProvider: () => accountScopeA,
          legacyOriginScopesProvider: () => <String>[legacyScope],
        );

        final updated = await store.setEnabled(true);
        expect(updated.enabled, isTrue);
        expect(updated.feedback[101]?.vote, TagFeedbackVote.like);
        expect(updated.feedback[202]?.vote, TagFeedbackVote.dislike);
        expect(updated.styleNames['s2'], '深夜');
      },
    );

    test(
      'recovers SQLite recommend_feedback overlay rows from legacy origin scope into v1.3.0 scope',
      () async {
        final dir = await Directory.systemTemp.createTemp('wnacg-v120-rec-');
        addTearDown(() async {
          await storage.closeStorage();
          if (dir.existsSync()) {
            await dir.delete(recursive: true);
          }
        });
        await storage.initStorage(root: dir.path);
        host_config.host = origin;

        final legacyScope = recommendLegacyOriginScopeId(retiredOrigin);
        final legacyKey = '${labTagRecommendPropertyKey}_$legacyScope';
        await storage.writeProperty(legacyKey, v2LegacyPayload(enabled: true));
        await storage.replaceRecommendFeedbackScope(
          legacyScope,
          <storage.RecommendFeedbackRow>[
            storage.RecommendFeedbackRow(
              accountScope: legacyScope,
              styleId: 'default',
              workId: 101,
              vote: 1,
              tagsJson: jsonEncode(<String>['纯爱', '全彩']),
              updatedAt: 1700000000010,
            ),
            storage.RecommendFeedbackRow(
              accountScope: legacyScope,
              styleId: 'default',
              workId: 505,
              vote: -1,
              tagsJson: jsonEncode(<String>['SQLite独有']),
              updatedAt: 1700000000999,
            ),
          ],
        );

        final store = RecommendStore(scopeProvider: () => accountScopeA);
        final restored = await store.loadState();
        expect(restored.enabled, isTrue);
        expect(restored.feedback[101]?.vote, TagFeedbackVote.like);
        expect(restored.feedback[505]?.vote, TagFeedbackVote.dislike);
        expect(restored.feedback[505]?.tags, <String>['SQLite独有']);

        final newScopeId = recommendAccountScopeId(accountScopeA);
        expect(
          await storage.readProperty(
            '${storage.recommendFeedbackMigratedKeyPrefix}$newScopeId',
          ),
          '1',
        );
        final newRows = await storage.readRecommendFeedbackRows(newScopeId);
        expect(newRows.map((r) => r.workId).toSet(), <int>{101, 505});

        // Legacy KV and SQLite rows remain intact.
        expect(await storage.readProperty(legacyKey), isNotEmpty);
        final oldRows = await storage.readRecommendFeedbackRows(legacyScope);
        expect(oldRows.map((r) => r.workId).toSet(), <int>{101, 505});
      },
    );

    test(
      'merges legacy folder snapshot, imported tags, feedback, and colliding style IDs when v1.3.0 already started a partial new analysis',
      () async {
        final kv = _MemoryKv();
        final legacyScope = recommendLegacyOriginScopeId(origin);
        final legacyKey = '${labTagRecommendPropertyKey}_$legacyScope';
        kv.values[legacyKey] = jsonEncode(<String, Object?>{
          'v': 2,
          'enabled': true,
          'activeStyleId': 'default',
          'seq': 3,
          'rev': 5,
          'at': 1700000000100,
          'styles': <Map<String, Object?>>[
            <String, Object?>{
              'id': 'default',
              'name': '综合',
              'feedback': <String, Object?>{
                '101': <String, Object?>{
                  'v': 1,
                  'tags': <String>['纯爱'],
                  'at': 1700000000010,
                },
                '202': <String, Object?>{
                  'v': -1,
                  'tags': <String>['猎奇'],
                  'at': 1700000000020,
                },
              },
              'folder': <String, Object?>{
                'fid': 12,
                'name': '常用',
                'ids': <int>[10, 20, 30],
                'uids': <int>[90],
                'miss': 1,
                'fp': 3,
                'mp': 5,
                'at': 1700000000030,
                'whole': true,
                'lim': 100,
                'ftags': <String, Object?>{
                  '10': <String>['旧标签10'],
                  '20': <String>['旧标签20'],
                },
              },
              'imported': <String, Object?>{
                'ord': <String>['甜', '旧优先'],
                'exc': <String>['恐怖'],
                'at': 1700000000030,
              },
              'at': 1700000000040,
            },
            <String, Object?>{
              'id': 's2',
              'name': '深夜',
              'feedback': <String, Object?>{
                '303': <String, Object?>{
                  'v': 1,
                  'tags': <String>['科幻'],
                  'at': 1700000000050,
                },
              },
              'at': 1700000000060,
            },
          ],
        });

        final newKey = recommendStorageKeyForScope(accountScopeA);
        kv.values[newKey] = jsonEncode(<String, Object?>{
          'v': 2,
          'enabled': true,
          'activeStyleId': 'default',
          'seq': 3,
          'rev': 2,
          'at': 1700001000500,
          'styles': <Map<String, Object?>>[
            <String, Object?>{
              'id': 'default',
              'name': '综合',
              'feedback': <String, Object?>{
                '101': <String, Object?>{
                  'v': -1,
                  'tags': <String>['新踩'],
                  'at': 1700001000010,
                },
                '999': <String, Object?>{
                  'v': 1,
                  'tags': <String>['新赞'],
                  'at': 1700001000020,
                },
              },
              'folder': <String, Object?>{
                'fid': 12,
                'name': '常用',
                'ids': <int>[20, 40],
                'uids': <int>[20, 91],
                'miss': 0,
                'fp': 1,
                'mp': 5,
                'at': 1700001000030,
                'whole': true,
                'lim': 100,
                'ftags': <String, Object?>{
                  '20': <String>['新标签20'],
                  '40': <String>['新标签40'],
                },
              },
              'imported': <String, Object?>{
                'ord': <String>['新优先', '恐怖'],
                'exc': <String>['重口'],
                'at': 1700001000030,
              },
              'at': 1700001000040,
            },
            <String, Object?>{
              'id': 's2',
              'name': '周末',
              'feedback': <String, Object?>{
                '888': <String, Object?>{
                  'v': 1,
                  'tags': <String>['治愈'],
                  'at': 1700001000050,
                },
              },
              'at': 1700001000060,
            },
          ],
        });

        final store = RecommendStore(
          kv: kv,
          scopeProvider: () => accountScopeA,
          legacyOriginScopesProvider: () => <String>[legacyScope],
        );

        final merged = await store.loadState();
        expect(merged.enabled, isTrue);
        // Feedback merged with newer timestamp winning on conflict (101).
        expect(merged.feedback[101]?.vote, TagFeedbackVote.dislike);
        expect(merged.feedback[202]?.vote, TagFeedbackVote.dislike);
        expect(merged.feedback[999]?.vote, TagFeedbackVote.like);

        // Folder snapshot unioned without dropping old or new IDs/tags.
        final folder = merged.folderSnapshot!;
        expect(folder.taggedWorkIds, <int>[10, 20, 30, 40]);
        expect(folder.untaggedWorkIds, <int>[90, 91]);
        expect(folder.fetchedTags[10], <String>['旧标签10']);
        expect(folder.fetchedTags[20], <String>['新标签20']);
        expect(folder.fetchedTags[40], <String>['新标签40']);
        expect(folder.fetchedPages, 3);

        // Imported tags merged: exclusions unioned and take precedence over ordered.
        expect(merged.importedTags.excludedTags, <String>['重口', '恐怖']);
        expect(merged.importedTags.orderedTags, <String>['新优先', '甜', '旧优先']);

        // Colliding style ID `s2` with different name is preserved under a new ID.
        expect(merged.styleNames['s2'], '周末');
        expect(
          merged.otherStyles['s2']?.feedback[888]?.vote,
          TagFeedbackVote.like,
        );
        final legacyStyleEntry = merged.styleNames.entries.singleWhere(
          (e) => e.value == '深夜',
        );
        expect(legacyStyleEntry.key, isNot('s2'));
        expect(
          merged.otherStyles[legacyStyleEntry.key]?.feedback[303]?.vote,
          TagFeedbackVote.like,
        );
      },
    );

    test(
      'merges multiple unclaimed legacy origin buckets into the active account scope',
      () async {
        final kv = _MemoryKv();
        final legacyScope1 = recommendLegacyOriginScopeId(origin);
        final legacyScope2 = recommendLegacyOriginScopeId(retiredOrigin);
        kv.values['${labTagRecommendPropertyKey}_$legacyScope1'] = jsonEncode(
          <String, Object?>{
            'v': 1,
            'enabled': true,
            'feedback': <String, Object?>{
              '111': <String, Object?>{
                'v': 1,
                'tags': <String>['源1'],
                'at': 1700000000010,
              },
            },
          },
        );
        kv.values['${labTagRecommendPropertyKey}_$legacyScope2'] = jsonEncode(
          <String, Object?>{
            'v': 1,
            'enabled': true,
            'feedback': <String, Object?>{
              '222': <String, Object?>{
                'v': -1,
                'tags': <String>['源2'],
                'at': 1700000000020,
              },
            },
          },
        );

        final store = RecommendStore(
          kv: kv,
          scopeProvider: () => accountScopeA,
          legacyOriginScopesProvider: () => <String>[
            legacyScope1,
            legacyScope2,
          ],
        );

        final restored = await store.loadState();
        expect(restored.feedback.keys.toSet(), <int>{111, 222});
        expect(
          kv.values['$recommendLegacyOriginClaimedKeyPrefix$legacyScope1'],
          recommendAccountScopeId(accountScopeA),
        );
        expect(
          kv.values['$recommendLegacyOriginClaimedKeyPrefix$legacyScope2'],
          recommendAccountScopeId(accountScopeA),
        );
      },
    );

    test(
      'merges SQLite recommend_feedback rows from legacy origin scope even when v1.3.0 scope already has new SQLite feedback and folder snapshot',
      () async {
        final dir = await Directory.systemTemp.createTemp('wnacg-v120-merge-');
        addTearDown(() async {
          await storage.closeStorage();
          if (dir.existsSync()) {
            await dir.delete(recursive: true);
          }
        });
        await storage.initStorage(root: dir.path);
        host_config.host = origin;

        final legacyScope = recommendLegacyOriginScopeId(retiredOrigin);
        final legacyKey = '${labTagRecommendPropertyKey}_$legacyScope';
        await storage.writeProperty(legacyKey, v2LegacyPayload(enabled: true));
        await storage.replaceRecommendFeedbackScope(
          legacyScope,
          <storage.RecommendFeedbackRow>[
            storage.RecommendFeedbackRow(
              accountScope: legacyScope,
              styleId: 'default',
              workId: 101,
              vote: 1,
              tagsJson: jsonEncode(<String>['旧赞101']),
              updatedAt: 1700000000010,
            ),
            storage.RecommendFeedbackRow(
              accountScope: legacyScope,
              styleId: 'default',
              workId: 505,
              vote: -1,
              tagsJson: jsonEncode(<String>['旧SQLite505']),
              updatedAt: 1700000000090,
            ),
          ],
        );

        final newScopeId = recommendAccountScopeId(accountScopeA);
        final newKey = recommendStorageKeyForScope(accountScopeA);
        await storage.writeProperty(
          newKey,
          jsonEncode(<String, Object?>{
            'v': 1,
            'enabled': true,
            'feedback': <String, Object?>{
              '777': <String, Object?>{
                'v': 1,
                'tags': <String>['新分析777'],
                'at': 1700001000010,
              },
            },
            'at': 1700001000010,
          }),
        );
        await storage.replaceRecommendFeedbackScope(
          newScopeId,
          <storage.RecommendFeedbackRow>[
            storage.RecommendFeedbackRow(
              accountScope: newScopeId,
              styleId: 'default',
              workId: 101,
              vote: -1,
              tagsJson: jsonEncode(<String>['新踩101']),
              updatedAt: 1700001000020,
            ),
            storage.RecommendFeedbackRow(
              accountScope: newScopeId,
              styleId: 'default',
              workId: 777,
              vote: 1,
              tagsJson: jsonEncode(<String>['新分析777']),
              updatedAt: 1700001000010,
            ),
          ],
        );

        final store = RecommendStore(scopeProvider: () => accountScopeA);
        final restored = await store.loadState();
        expect(restored.enabled, isTrue);
        expect(restored.feedback[101]?.vote, TagFeedbackVote.dislike);
        expect(restored.feedback[101]?.tags, <String>['新踩101']);
        expect(restored.feedback[505]?.vote, TagFeedbackVote.dislike);
        expect(restored.feedback[505]?.tags, <String>['旧SQLite505']);
        expect(restored.feedback[777]?.vote, TagFeedbackVote.like);
        expect(restored.styleNames['s2'], '深夜');

        final newRows = await storage.readRecommendFeedbackRows(newScopeId);
        expect(newRows.map((r) => r.workId).toSet(), <int>{101, 505, 777});

        // Reload stays idempotent; clearing stays cleared.
        store.invalidateMemoryCache();
        final reloaded = await store.loadState();
        expect(reloaded.feedback.keys.toSet(), <int>{101, 505, 777});
        await store.clearAndDisable();
        store.invalidateMemoryCache();
        final afterClear = await store.loadState();
        expect(afterClear.enabled, isFalse);
        expect(afterClear.feedback, isEmpty);
      },
    );

    test(
      'recovers SQLite-only legacy recommend_feedback rows when legacy KV is empty',
      () async {
        final dir = await Directory.systemTemp.createTemp(
          'wnacg-v120-sqlonly-',
        );
        addTearDown(() async {
          await storage.closeStorage();
          if (dir.existsSync()) {
            await dir.delete(recursive: true);
          }
        });
        await storage.initStorage(root: dir.path);
        host_config.host = origin;

        final legacyScope = recommendLegacyOriginScopeId(retiredOrigin);
        await storage.replaceRecommendFeedbackScope(
          legacyScope,
          <storage.RecommendFeedbackRow>[
            storage.RecommendFeedbackRow(
              accountScope: legacyScope,
              styleId: 'default',
              workId: 606,
              vote: 1,
              tagsJson: jsonEncode(<String>['仅SQLite']),
              updatedAt: 1700000000500,
            ),
          ],
        );

        final newKey = recommendStorageKeyForScope(accountScopeA);
        await storage.writeProperty(
          newKey,
          jsonEncode(<String, Object?>{
            'v': 1,
            'enabled': true,
            'feedback': <String, Object?>{
              '707': <String, Object?>{
                'v': 1,
                'tags': <String>['新记录'],
                'at': 1700001000500,
              },
            },
          }),
        );

        final store = RecommendStore(scopeProvider: () => accountScopeA);
        final restored = await store.loadState();
        expect(restored.feedback.keys.toSet(), <int>{606, 707});
        expect(restored.feedback[606]?.tags, <String>['仅SQLite']);
      },
    );
  });
}
