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
        expect(restored.otherStyles['s2']?.feedback[303]?.vote, TagFeedbackVote.like);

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

    test('never overwrites real user data already saved under new scope', () async {
      final kv = _MemoryKv();
      final legacyScope = recommendLegacyOriginScopeId(origin);
      kv.values['${labTagRecommendPropertyKey}_$legacyScope'] =
          v2LegacyPayload(enabled: true);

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
        },
        'at': 1700001000000,
      });

      final store = RecommendStore(
        kv: kv,
        scopeProvider: () => accountScopeA,
        legacyOriginScopesProvider: () => <String>[legacyScope],
      );

      final loaded = await store.loadState();
      expect(loaded.feedback.keys, <int>[999]);
      expect(loaded.feedback.containsKey(101), isFalse);
    });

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

    test('defaultLegacyRecommendOriginScopes includes retired preset hosts', () {
      host_config.host = origin;
      final scopes = defaultLegacyRecommendOriginScopes();
      expect(scopes.first, recommendLegacyOriginScopeId(origin));
      expect(scopes, contains(recommendLegacyOriginScopeId(retiredOrigin)));
    });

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
  });
}
