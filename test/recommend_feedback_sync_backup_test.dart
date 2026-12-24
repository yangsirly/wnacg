import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_store.dart';
import 'package:wnacg/backend/local_backup.dart';
import 'package:wnacg/backend/portable_property_registry.dart';
import 'package:wnacg/backend/storage.dart' as storage;
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp(
      'wnacg_recommend_feedback_sync_backup_',
    );
    await storage.closeStorage();
    await storage.initStorage(root: tempDir.path);
  });

  tearDown(() async {
    await storage.closeStorage();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('storage.readBackupProperties SQLite feedback overlay', () {
    test(
      'overlays SQLite feedback for both guest and logged-in scoped keys independently',
      () async {
        const accountA = 'https://example.invalid::uid=alice';
        const accountB = 'https://example.invalid::uid=bob';
        final guestStore = RecommendStore(
          scopeProvider: () => null,
          legacyOriginScopesProvider: () => const <String>[],
          nowMs: () => 1000,
        );
        final aliceStore = RecommendStore(
          scopeProvider: () => accountA,
          legacyOriginScopesProvider: () => const <String>[],
          nowMs: () => 2000,
        );
        final bobStore = RecommendStore(
          scopeProvider: () => accountB,
          legacyOriginScopesProvider: () => const <String>[],
          nowMs: () => 3000,
        );

        await guestStore.setEnabled(true);
        await guestStore.setFeedback(
          workId: 101,
          vote: TagFeedbackVote.like,
          tags: const <String>['纯爱'],
        );

        await aliceStore.setEnabled(true);
        await aliceStore.setFeedback(
          workId: 202,
          vote: TagFeedbackVote.dislike,
          tags: const <String>['NTR'],
        );

        await bobStore.setEnabled(true);
        await bobStore.setFeedback(
          workId: 303,
          vote: TagFeedbackVote.like,
          tags: const <String>['科幻'],
        );

        final guestKey = recommendStorageKeyForScope(null);
        final aliceKey = recommendStorageKeyForScope(accountA);
        final bobKey = recommendStorageKeyForScope(accountB);

        // Verify raw properties blobs do not contain post-migration feedback.
        final rawAlice =
            jsonDecode(await storage.readProperty(aliceKey)) as Map;
        expect(rawAlice['feedback'], isNull);

        // Verify readBackupProperties overlays each scope's own SQLite rows.
        final props = await storage.readBackupProperties(<String>{
          guestKey,
          aliceKey,
          bobKey,
        });

        final guestJson = jsonDecode(props[guestKey]!) as Map;
        final aliceJson = jsonDecode(props[aliceKey]!) as Map;
        final bobJson = jsonDecode(props[bobKey]!) as Map;

        expect((guestJson['feedback'] as Map).keys, equals(<String>['101']));
        expect((guestJson['feedback'] as Map)['101']['v'], equals(1));

        expect((aliceJson['feedback'] as Map).keys, equals(<String>['202']));
        expect((aliceJson['feedback'] as Map)['202']['v'], equals(-1));

        expect((bobJson['feedback'] as Map).keys, equals(<String>['303']));
        expect((bobJson['feedback'] as Map)['303']['v'], equals(1));
      },
    );
  });

  group('StorageCloudSyncLocalStore SQLite feedback round-trip', () {
    for (final accountScope in <String?>[
      null,
      'https://example.invalid::uid=sync_user',
    ]) {
      final scopeLabel = accountScope == null ? 'guest' : 'logged-in';

      test(
        '$scopeLabel: read exports migrated SQLite votes and writeProperties syncs remote votes into SQLite and invalidates cached RecommendStore',
        () async {
          final scopeId = recommendAccountScopeId(accountScope);
          final store = RecommendStore(
            scopeProvider: () => accountScope,
            legacyOriginScopesProvider: () => const <String>[],
            nowMs: () => 5000,
          );
          final localSync = StorageCloudSyncLocalStore(
            scopeProvider: () => accountScope,
          );

          await store.setEnabled(true);
          await store.setFeedback(
            workId: 11,
            vote: TagFeedbackVote.like,
            tags: const <String>['校园'],
          );
          await store.setFeedback(
            workId: 12,
            vote: TagFeedbackVote.dislike,
            tags: const <String>['恐怖'],
          );

          expect(
            await storage.readProperty(
              '${storage.recommendFeedbackMigratedKeyPrefix}$scopeId',
            ),
            equals('1'),
          );

          // 1. Export through StorageCloudSyncLocalStore.read().
          final exported = await localSync.read();
          final exportedRecommend =
              jsonDecode(exported.properties[portableRecommendKey]!) as Map;
          final exportedFeedback = exportedRecommend['feedback'] as Map;
          expect(exportedFeedback.keys, containsAll(<String>['11', '12']));
          expect(exportedFeedback['11']['v'], equals(1));
          expect(exportedFeedback['12']['v'], equals(-1));

          // Warm the in-memory cache on `store` before Cloud Sync writes.
          final beforeSync = await store.loadState();
          expect(beforeSync.feedback.keys, containsAll(<int>[11, 12]));

          // 2. Write a merged remote recommendation document via Cloud Sync.
          final remoteDoc = jsonEncode(<String, Object?>{
            'v': 2,
            'enabled': true,
            'activeStyleId': 'default',
            'seq': 2,
            'styles': <Map<String, Object?>>[
              <String, Object?>{
                'id': 'default',
                'name': '综合',
                'feedback': <String, Object?>{
                  '11': <String, Object?>{
                    'v': 1,
                    'tags': <String>['校园'],
                    'at': 5000,
                  },
                  '99': <String, Object?>{
                    'v': -1,
                    'tags': <String>['机甲'],
                    'at': 9000,
                  },
                },
              },
              <String, Object?>{
                'id': 's1',
                'name': '夜间',
                'feedback': <String, Object?>{
                  '77': <String, Object?>{
                    'v': 1,
                    'tags': <String>['奇幻'],
                    'at': 9500,
                  },
                },
              },
            ],
          });
          await localSync.writeProperties(<String, String>{
            portableRecommendKey: remoteDoc,
          });

          // SQLite table must reflect the synced remote votes for this scope.
          final rows = await storage.readRecommendFeedbackRows(scopeId);
          expect(rows.length, equals(3));
          expect(
            rows.map((r) => '${r.styleId}:${r.workId}:${r.vote}').toSet(),
            equals(<String>{'default:11:1', 'default:99:-1', 's1:77:1'}),
          );

          // The ALREADY-CACHED RecommendStore instance must immediately read
          // the remote votes without requiring manual invalidation.
          final afterSyncCached = await store.loadState();
          expect(afterSyncCached.feedback.keys, equals(<int>[11, 99]));
          expect(afterSyncCached.feedback[11]?.vote, TagFeedbackVote.like);
          expect(afterSyncCached.feedback[99]?.vote, TagFeedbackVote.dislike);
          expect(
            afterSyncCached.otherStyles['s1']?.feedback[77]?.vote,
            TagFeedbackVote.like,
          );

          // A fresh RecommendStore instance must also read the remote votes.
          final freshStore = RecommendStore(
            scopeProvider: () => accountScope,
            legacyOriginScopesProvider: () => const <String>[],
          );
          final afterSyncFresh = await freshStore.loadState();
          expect(afterSyncFresh.feedback.keys, equals(<int>[11, 99]));
          expect(
            afterSyncFresh.otherStyles['s1']?.feedback[77]?.vote,
            TagFeedbackVote.like,
          );
        },
      );
    }
  });

  group('LocalBackupEngine restore preserves migrated SQLite feedback', () {
    for (final accountScope in <String?>[
      null,
      'https://example.invalid::uid=backup_user',
    ]) {
      final scopeLabel = accountScope == null ? 'guest' : 'logged-in';

      test(
        '$scopeLabel: export strips feedback and restoreBackup preserves every migrated SQLite row while merging styles',
        () async {
          final scopeId = recommendAccountScopeId(accountScope);
          final store = RecommendStore(
            scopeProvider: () => accountScope,
            legacyOriginScopesProvider: () => const <String>[],
            nowMs: () => 10000,
          );
          final backupEngine = LocalBackupEngine(
            scopeProvider: () => accountScope,
          );

          // Create initial v2 styles and export a local backup containing `s1`.
          await store.setEnabled(true);
          await store.createStyle('轻松');
          await store.switchStyle('default');
          await store.setFeedback(
            workId: 501,
            vote: TagFeedbackVote.like,
            tags: const <String>['日常'],
          );

          final backupBytes = await backupEngine.exportBackup(
            categories: const <LocalBackupCategory>{
              LocalBackupCategory.recommendStyles,
            },
          );

          // Guardrail: exported local backup must strip feedback.
          final exportedMap =
              jsonDecode(utf8.decode(backupBytes)) as Map<String, Object?>;
          final exportedProps =
              exportedMap['properties'] as Map<String, Object?>;
          final exportedRec =
              jsonDecode(exportedProps[portableRecommendKey] as String)
                  as Map<String, Object?>;
          for (final style in (exportedRec['styles'] as List).cast<Map>()) {
            expect(style.containsKey('feedback'), isFalse);
          }

          // Simulate deleting `s1` locally and recording additional migrated
          // SQLite feedback votes (which are NOT in the properties blob).
          await store.deleteStyle('s1');
          await store.setFeedback(
            workId: 502,
            vote: TagFeedbackVote.dislike,
            tags: const <String>['悬疑'],
          );
          await store.setFeedback(
            workId: 503,
            vote: TagFeedbackVote.like,
            tags: const <String>['喜剧'],
          );

          // Confirm migration flag is set and SQLite holds all 3 votes.
          expect(
            await storage.readProperty(
              '${storage.recommendFeedbackMigratedKeyPrefix}$scopeId',
            ),
            equals('1'),
          );
          expect(
            (await storage.readRecommendFeedbackRows(scopeId)).length,
            equals(3),
          );

          // Preview and restore the local backup.
          final preview = await backupEngine.previewBackup(backupBytes);
          await backupEngine.restoreBackup(
            preview,
            confirmed: true,
            categories: const <LocalBackupCategory>{
              LocalBackupCategory.recommendStyles,
            },
          );

          // SQLite must still contain all 3 votes for this scope.
          final restoredRows = await storage.readRecommendFeedbackRows(scopeId);
          expect(
            restoredRows
                .map((r) => '${r.styleId}:${r.workId}:${r.vote}')
                .toSet(),
            equals(<String>{
              'default:501:1',
              'default:502:-1',
              'default:503:1',
            }),
          );

          // Both cached and fresh RecommendStore instances must see the
          // restored style `s1` AND all 3 preserved votes.
          for (final target in <RecommendStore>[
            store,
            RecommendStore(
              scopeProvider: () => accountScope,
              legacyOriginScopesProvider: () => const <String>[],
            ),
          ]) {
            final state = await target.loadState();
            expect(state.styleNames['s1'], equals('轻松'));
            expect(state.feedback.keys, containsAll(<int>[501, 502, 503]));
            expect(state.feedback[501]?.vote, TagFeedbackVote.like);
            expect(state.feedback[502]?.vote, TagFeedbackVote.dislike);
            expect(state.feedback[503]?.vote, TagFeedbackVote.like);
          }
        },
      );

      test(
        '$scopeLabel: restoreBackup does not wipe recommend_feedback when _mergeRecommendForRestore returns null on style conflict',
        () async {
          final scopeId = recommendAccountScopeId(accountScope);
          final store = RecommendStore(
            scopeProvider: () => accountScope,
            legacyOriginScopesProvider: () => const <String>[],
            nowMs: () => 20000,
          );
          final backupEngine = LocalBackupEngine(
            scopeProvider: () => accountScope,
          );

          await store.setEnabled(true);
          await store.createStyle('风格甲');
          await store.switchStyle('default');
          await store.setFeedback(
            workId: 601,
            vote: TagFeedbackVote.like,
            tags: const <String>['恋爱'],
          );

          final backupBytes = await backupEngine.exportBackup(
            categories: const <LocalBackupCategory>{
              LocalBackupCategory.recommendStyles,
            },
          );

          // Rename `s1` locally so backup style `s1` ('风格甲') conflicts with
          // local `s1` ('风格乙'), causing _mergeRecommendForRestore to return null.
          await store.renameStyle('s1', '风格乙');
          await store.setFeedback(
            workId: 602,
            vote: TagFeedbackVote.dislike,
            tags: const <String>['恐怖'],
          );

          final preview = await backupEngine.previewBackup(backupBytes);
          await backupEngine.restoreBackup(
            preview,
            confirmed: true,
            categories: const <LocalBackupCategory>{
              LocalBackupCategory.recommendStyles,
            },
          );

          // Local style name and all SQLite feedback rows must survive intact.
          final rows = await storage.readRecommendFeedbackRows(scopeId);
          expect(
            rows.map((r) => '${r.styleId}:${r.workId}:${r.vote}').toSet(),
            equals(<String>{'default:601:1', 'default:602:-1'}),
          );

          final reloaded = await RecommendStore(
            scopeProvider: () => accountScope,
            legacyOriginScopesProvider: () => const <String>[],
          ).loadState();
          expect(reloaded.styleNames['s1'], equals('风格乙'));
          expect(reloaded.feedback.keys, containsAll(<int>[601, 602]));
        },
      );
    }
  });

  group('RecommendStore.undoFeedbackMutation SQLite eviction cleanup', () {
    for (final accountScope in <String?>[
      null,
      'https://example.invalid::uid=undo_user',
    ]) {
      final scopeLabel = accountScope == null ? 'guest' : 'logged-in';

      test(
        '$scopeLabel: deletes SQLite rows evicted by _cleanFeedbackMap at the feedback cap',
        () async {
          final scopeId = recommendAccountScopeId(accountScope);
          var clock = 100000;
          final store = RecommendStore(
            scopeProvider: () => accountScope,
            legacyOriginScopesProvider: () => const <String>[],
            nowMs: () => ++clock,
          );

          await store.setEnabled(true);
          // Seed workId 1 with a recent timestamp, then mutate it to neutral
          // so we have a valid undo mutation restoring workId 1.
          await store.setFeedback(
            workId: 1,
            vote: TagFeedbackVote.like,
            tags: const <String>['标签A'],
          );
          final clearMutation = await store.setFeedback(
            workId: 1,
            vote: TagFeedbackVote.neutral,
            tags: const <String>['标签A'],
          );
          expect(clearMutation.previousEntry?.workId, equals(1));

          // Fill SQLite `recommend_feedback` to the cap (500 entries) with
          // workIds 2..501, where workId 2 is the oldest (updatedAt = 1) and
          // workIds 3..501 are newer than workId 1's previousEntry.
          await storage.db.transaction((txn) async {
            await txn.delete(
              storage.recommendFeedbackTable,
              where: 'account_scope = ?',
              whereArgs: <Object?>[scopeId],
            );
            for (var id = 2; id <= maxRecommendFeedbackEntries + 1; id++) {
              final updatedAt = id == 2 ? 1 : 200000 + id;
              await txn.insert(
                storage.recommendFeedbackTable,
                <String, Object?>{
                  'account_scope': scopeId,
                  'style_id': 'default',
                  'work_id': id,
                  'vote': 1,
                  'tags_json': jsonEncode(const <String>['标签B']),
                  'updated_at': updatedAt,
                },
              );
            }
          });
          store.invalidateMemoryCache();

          // Undo restores workId 1 (updatedAt = 100001), which is newer than
          // workId 2 (updatedAt = 1), so _cleanFeedbackMap evicts workId 2.
          final afterUndo = await store.undoFeedbackMutation(clearMutation);
          expect(
            afterUndo.feedback.length,
            equals(maxRecommendFeedbackEntries),
          );
          expect(afterUndo.feedback.containsKey(1), isTrue);
          expect(afterUndo.feedback.containsKey(2), isFalse);

          // Verify workId 2 was actually deleted from SQLite `recommend_feedback`
          // and does not revive on a cold load.
          final rows = await storage.readRecommendFeedbackRows(scopeId);
          expect(rows.length, equals(maxRecommendFeedbackEntries));
          expect(rows.any((r) => r.workId == 2), isFalse);
          expect(rows.any((r) => r.workId == 1), isTrue);

          final coldState = await RecommendStore(
            scopeProvider: () => accountScope,
            legacyOriginScopesProvider: () => const <String>[],
          ).loadState();
          expect(
            coldState.feedback.length,
            equals(maxRecommendFeedbackEntries),
          );
          expect(coldState.feedback.containsKey(2), isFalse);
          expect(coldState.feedback.containsKey(1), isTrue);
        },
      );
    }
  });
}
