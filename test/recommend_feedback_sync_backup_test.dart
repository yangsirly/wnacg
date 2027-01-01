import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_buckets.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_store.dart';
import 'package:wnacg/backend/local_backup.dart';
import 'package:wnacg/backend/portable_property_registry.dart';
import 'package:wnacg/backend/storage.dart' as storage;
import 'package:wnacg/lab/recommend/discovery_state_store.dart';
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

  group('recommend sync data loss', () {
    test(
      'a clear older than a SQLite-only like cannot disable and purge it',
      () async {
        var now = 100;
        final store = RecommendStore(nowMs: () => now);
        final sync = StorageCloudSyncLocalStore(scopeProvider: () => null);
        await store.setEnabled(true);
        now = 300;
        await store.setFeedback(
          workId: 42,
          vote: TagFeedbackVote.like,
          tags: ['tag'],
        );
        final snapshot = await sync.read(buckets: {'recommend'});
        final doc = splitRecommendDocument(
          snapshot.properties[portableRecommendKey],
        ).document;
        expect(doc['at'], 100);
        final merged = mergeCloudSyncBucket('recommend', doc, {
          'cleared': true,
          'clearedAt': 200,
        });
        final result = materializeCloudSyncBuckets(
          currentProperties: snapshot.properties,
          buckets: {'recommend': merged.document},
        );
        await sync.writeProperties(result.properties);
        final state = (await store.inspectState()).state;
        expect(state.enabled, isTrue);
        expect(state.feedback.keys, contains(42));
        expect(
          await storage.readRecommendFeedbackRows(store.currentAccountScope),
          hasLength(1),
        );
        expect(
          mergeCloudSyncBucket('recommend', doc, {
            'cleared': true,
            'clearedAt': 400,
          }).document['cleared'],
          isTrue,
        );
      },
    );

    test(
      'missing or invalid clear does not synthesize a disabled property',
      () {
        const raw = '{"v":1,"enabled":true,"at":100}';
        for (final doc in <Map<String, Object?>>[
          {},
          {'cleared': true},
          {'cleared': true, 'clearedAt': 0},
        ]) {
          final result = materializeCloudSyncBuckets(
            currentProperties: {portableRecommendKey: raw},
            buckets: {'recommend': doc},
          );
          expect(result.properties[portableRecommendKey] ?? raw, raw);
        }
        expect(
          materializeCloudSyncBuckets(
            currentProperties: {},
            buckets: {'recommend_folder': {}},
          ).properties,
          isNot(contains(portableRecommendKey)),
        );
      },
    );

    test(
      'recover migrated rows for missing or bare-empty metadata in own scope, but respect explicit clear tombstone',
      () async {
        var scope = 'a';
        var now = 500;
        final store = RecommendStore(
          scopeProvider: () => scope,
          legacyOriginScopesProvider: () => [],
          nowMs: () => now,
        );
        final id = store.currentAccountScope;
        await storage.replaceRecommendFeedbackScope(id, [
          for (final style in ['default', 's3'])
            storage.RecommendFeedbackRow(
              accountScope: id,
              styleId: style,
              workId: 42,
              vote: 1,
              tagsJson: '["tag"]',
              updatedAt: 300,
            ),
        ]);
        final state = (await store.inspectState()).state;
        expect(state.enabled, isFalse);
        expect(state.feedback.keys, contains(42));
        expect(state.otherStyles['s3']!.feedback.keys, contains(42));
        scope = 'b';
        expect((await store.inspectState()).state.feedback, isEmpty);
        scope = 'a';
        // Bare empty string without an explicit clear tombstone still recovers
        // same-scope SQLite feedback rows.
        await storage.writeProperty(store.currentStorageKey, '');
        store.invalidateMemoryCache();
        final recoveredBareEmpty = (await store.inspectState()).state;
        expect(recoveredBareEmpty.enabled, isFalse);
        expect(recoveredBareEmpty.feedback.keys, contains(42));
        expect(recoveredBareEmpty.otherStyles['s3']!.feedback.keys, contains(42));

        // Explicit clear tombstone blocks SQLite reconstruction even if rows exist.
        await storage.writeProperty(
          '$recommendTombstonesKeyPrefix$id',
          jsonEncode(<String, Object?>{'v': 1, 'clearedAt': 600}),
        );
        store.invalidateMemoryCache();
        expect((await store.inspectState()).state.feedback, isEmpty);

        // User-triggered clearAndDisable writes explicit clearedAt and blocks
        // resurrection, while re-enabling clears the stale clearedAt marker.
        await store.clearAndDisable();
        final rawTombstone = await storage.readProperty(
          '$recommendTombstonesKeyPrefix$id',
        );
        expect(parseRecommendExplicitClearedAt(rawTombstone), 500);
        expect((await store.inspectState()).state.feedback, isEmpty);

        now = 700;
        await store.setEnabled(true);
        final afterReEnableTombstone = await storage.readProperty(
          '$recommendTombstonesKeyPrefix$id',
        );
        expect(parseRecommendExplicitClearedAt(afterReEnableTombstone), 0);
      },
    );

    test(
      'newer partial v2 documents cannot implicitly disable preferences',
      () {
        final local = <String, Object?>{
          'v': 2,
          'enabled': true,
          'styles': [
            {
              'id': 'default',
              'name': '综合',
              'feedback': {
                '42': {
                  'at': 300,
                  'v': 1,
                  'tags': ['tag'],
                },
              },
            },
          ],
        };
        expect(
          mergeCloudSyncBucket('recommend', local, {
            'cleared': true,
            'clearedAt': 200,
          }).document['enabled'],
          isTrue,
        );
        expect(
          mergeCloudSyncBucket('recommend', local, {
            'v': 2,
            'styles': [
              {'id': 'default', 'name': '综合', 'at': 400},
            ],
          }).document['enabled'],
          isTrue,
        );
      },
    );

    test(
      'an in-flight clear cannot follow a switch to another account',
      () async {
        var scope = 'b';
        final store = RecommendStore(
          scopeProvider: () => scope,
          legacyOriginScopesProvider: () => [],
        );
        await store.setEnabled(true);
        await store.setFeedback(
          workId: 42,
          vote: TagFeedbackVote.like,
          tags: ['tag'],
        );
        scope = 'a';
        final clear = store.clearAndDisable();
        scope = 'b';
        await clear;
        final state = (await store.inspectState()).state;
        expect(state.enabled, isTrue);
        expect(state.feedback.keys, contains(42));
      },
    );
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
          final beforeSync = (await store.inspectState()).state;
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
          final afterSyncCached = (await store.inspectState()).state;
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
          final afterSyncFresh = (await freshStore.inspectState()).state;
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

          // Exported local backup preserves validated feedback while stripping folder snapshots.
          final exportedMap =
              jsonDecode(utf8.decode(backupBytes)) as Map<String, Object?>;
          final exportedProps =
              exportedMap['properties'] as Map<String, Object?>;
          final exportedRec =
              jsonDecode(exportedProps[portableRecommendKey] as String)
                  as Map<String, Object?>;
          final exportedDefault = (exportedRec['styles'] as List)
              .cast<Map>()
              .firstWhere((s) => s['id'] == 'default');
          expect(exportedDefault['feedback'], isA<Map>());
          expect(
            (exportedDefault['feedback'] as Map).containsKey('501'),
            isTrue,
          );
          for (final style in (exportedRec['styles'] as List).cast<Map>()) {
            expect(style.containsKey('folder'), isFalse);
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
            final state = (await target.inspectState()).state;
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

          final reloaded = (await RecommendStore(
            scopeProvider: () => accountScope,
            legacyOriginScopesProvider: () => const <String>[],
          ).inspectState()).state;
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

          final coldState = (await RecommendStore(
            scopeProvider: () => accountScope,
            legacyOriginScopesProvider: () => const <String>[],
          ).inspectState()).state;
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

  group('Scoped StorageCloudSyncLocalStore.read', () {
    test(
      'skips view_log history and unrequested properties when reading settings only',
      () async {
        await storage.writeProperty('readerDirection', 'vertical');
        await storage.writeProperty(portableThemeModeKey, 'dark');
        await storage.writeProperty(
          portableRecommendKey,
          jsonEncode(<String, Object?>{'v': 1, 'enabled': true}),
        );
        await storage.applyBackup(
          history: const <storage.StorageBackupHistoryEntry>[
            storage.StorageBackupHistoryEntry(
              comicId: 501,
              title: 'History Entry',
              lastPage: 10,
              viewedAt: 1000,
            ),
          ],
          properties: const <String, String>{},
        );

        final localSync = StorageCloudSyncLocalStore(scopeProvider: () => null);
        final settingsOnly = await localSync.read(
          buckets: const <String>{'settings'},
        );
        expect(settingsOnly.properties['readerDirection'], 'vertical');
        expect(
          settingsOnly.properties.containsKey(portableThemeModeKey),
          isFalse,
        );
        expect(
          settingsOnly.properties.containsKey(portableRecommendKey),
          isFalse,
        );
        expect(settingsOnly.history, isEmpty);

        final withHistory = await localSync.read(
          buckets: const <String>{'history'},
        );
        expect(withHistory.properties, isEmpty);
        expect(withHistory.history.length, 1);
        expect(withHistory.history.single.id, 501);
      },
    );
  });

  group('LocalBackupEngine imp and restore fallback hardening', () {
    test(
      'retains SQLite recommend_feedback, folder snapshots, imported tags, and imp toggles across local backup restore',
      () async {
        const accountScope = 'https://example.invalid::uid=imp_user';
        final scopeId = recommendAccountScopeId(accountScope);
        final recommendKey = recommendStorageKeyForScope(accountScope);
        final store = RecommendStore(
          scopeProvider: () => accountScope,
          legacyOriginScopesProvider: () => const <String>[],
          nowMs: () => 20000,
        );
        final engine = LocalBackupEngine(scopeProvider: () => accountScope);

        await store.setEnabled(true);
        await store.setIncludeImplicitHistory(false);
        await store.setFeedback(
          workId: 301,
          vote: TagFeedbackVote.like,
          tags: const <String>['纯爱'],
        );
        await store.createStyle('夜间');
        await store.setIncludeImplicitHistory(true);
        await store.setFeedback(
          workId: 302,
          vote: TagFeedbackVote.dislike,
          tags: const <String>['恐怖'],
        );

        // Attach folder snapshot and imported tags on default style directly.
        final currentMap =
            jsonDecode(await storage.readProperty(recommendKey))
                as Map<String, Object?>;
        final currentStyles = (currentMap['styles'] as List).cast<Map>();
        final defaultStyle = currentStyles.firstWhere(
          (s) => s['id'] == 'default',
        );
        defaultStyle['folder'] = <String, Object?>{
          'fid': 7,
          'name': 'Fav',
          'ids': <int>[10, 20],
          'miss': 0,
        };
        defaultStyle['imported'] = <String, Object?>{
          'ord': <String>['纯爱'],
          'exc': <String>['NTR'],
          'at': 20000,
        };
        await storage.writeProperty(recommendKey, jsonEncode(currentMap));

        // Export strips folder while preserving validated feedback, imported, and imp.
        final bytes = await engine.exportBackup(
          categories: const <LocalBackupCategory>{
            LocalBackupCategory.recommendStyles,
          },
        );
        final exportedJson =
            jsonDecode(utf8.decode(bytes)) as Map<String, Object?>;
        final exportedRec =
            jsonDecode(
                  (exportedJson['properties'] as Map)[portableRecommendKey]
                      as String,
                )
                as Map<String, Object?>;
        final exportedStyles = (exportedRec['styles'] as List).cast<Map>();
        final exportedDefault = exportedStyles.firstWhere(
          (s) => s['id'] == 'default',
        );
        expect(exportedDefault['imp'], isFalse);
        expect(exportedDefault['folder'], isNull);
        expect((exportedDefault['feedback'] as Map)['301'], isNotNull);
        expect(exportedDefault['imported'], isNotNull);
        expect(
          exportedStyles.firstWhere((s) => s['name'] == '夜间')['imp'],
          isTrue,
        );

        // Restore back into the same local store: must preserve all SQLite
        // feedback, folder snapshot, imported tags, and imp toggles.
        final preview = await engine.previewBackup(bytes);
        await engine.restoreBackup(
          preview,
          confirmed: true,
          categories: const <LocalBackupCategory>{
            LocalBackupCategory.recommendStyles,
          },
        );

        final rows = await storage.readRecommendFeedbackRows(scopeId);
        expect(rows.length, 2);
        expect(rows.map((r) => r.workId).toSet(), <int>{301, 302});

        final restoredRaw =
            jsonDecode(await storage.readProperty(recommendKey))
                as Map<String, Object?>;
        final restoredStyles = (restoredRaw['styles'] as List).cast<Map>();
        final restoredDefault = restoredStyles.firstWhere(
          (s) => s['id'] == 'default',
        );
        expect(restoredDefault['imp'], isFalse);
        expect((restoredDefault['folder'] as Map)['ids'], <int>[10, 20]);
        expect((restoredDefault['imported'] as Map)['ord'], <String>['纯爱']);
        expect(
          restoredStyles.firstWhere((s) => s['name'] == '夜间')['imp'],
          isTrue,
        );
      },
    );

    test(
      'does not wipe SQLite recommend_feedback when local storage contains an unrecognized future style key',
      () async {
        const accountScope = 'https://example.invalid::uid=future_key_user';
        final scopeId = recommendAccountScopeId(accountScope);
        final recommendKey = recommendStorageKeyForScope(accountScope);
        final store = RecommendStore(
          scopeProvider: () => accountScope,
          legacyOriginScopesProvider: () => const <String>[],
          nowMs: () => 30000,
        );
        final engine = LocalBackupEngine(scopeProvider: () => accountScope);

        await store.setEnabled(true);
        await store.createStyle('自定义');
        await store.setFeedback(
          workId: 401,
          vote: TagFeedbackVote.like,
          tags: const <String>['日常'],
        );

        final backupBytes = await engine.exportBackup(
          categories: const <LocalBackupCategory>{
            LocalBackupCategory.recommendStyles,
          },
        );

        // Simulate a newer app version writing an unrecognized future key on a
        // local style.
        final localMap =
            jsonDecode(await storage.readProperty(recommendKey))
                as Map<String, Object?>;
        ((localMap['styles'] as List).first as Map)['futureFlag'] = 'v3';
        await storage.writeProperty(recommendKey, jsonEncode(localMap));

        final preview = await engine.previewBackup(backupBytes);
        await engine.restoreBackup(
          preview,
          confirmed: true,
          categories: const <LocalBackupCategory>{
            LocalBackupCategory.recommendStyles,
          },
        );

        // Local SQLite feedback and local future key must both remain intact.
        final rows = await storage.readRecommendFeedbackRows(scopeId);
        expect(rows.length, 1);
        expect(rows.single.workId, 401);

        final afterMap =
            jsonDecode(await storage.readProperty(recommendKey))
                as Map<String, Object?>;
        expect(((afterMap['styles'] as List).first as Map)['futureFlag'], 'v3');
      },
    );

    test(
      'exports, validates, and merges portableDiscoveryStateKey under discoverRules category within caps',
      () async {
        const accountScope = 'https://example.invalid::uid=disc_user';
        final physicalKey = physicalPropertyKeyForLogical(
          portableDiscoveryStateKey,
          accountScope: accountScope,
        );
        final engine = LocalBackupEngine(scopeProvider: () => accountScope);

        // Seed source discovery state and export.
        await storage.writeProperty(
          physicalKey,
          jsonEncode(<String, Object?>{
            'v': 1,
            'seen': <int>[10, 20],
            'dismissed': <int>[100, 200],
          }),
        );
        final bytes = await engine.exportBackup(
          categories: const <LocalBackupCategory>{
            LocalBackupCategory.discoverRules,
          },
        );
        final exported = jsonDecode(utf8.decode(bytes)) as Map<String, Object?>;
        final exportedProps = (exported['properties'] as Map)
            .cast<String, String>();
        expect(exportedProps.containsKey(portableDiscoveryStateKey), isTrue);

        // Replace local state with different IDs and restore to verify merge.
        await storage.writeProperty(
          physicalKey,
          jsonEncode(<String, Object?>{
            'v': 1,
            'seen': <int>[1, 10],
            'dismissed': <int>[50],
          }),
        );
        final preview = await engine.previewBackup(bytes);
        await engine.restoreBackup(
          preview,
          confirmed: true,
          categories: const <LocalBackupCategory>{
            LocalBackupCategory.discoverRules,
          },
        );

        final merged =
            jsonDecode(await storage.readProperty(physicalKey))
                as Map<String, Object?>;
        expect(merged['v'], 1);
        expect(merged['seen'], <int>[1, 10, 20]);
        expect(merged['dismissed'], <int>[50, 100, 200]);

        // Reject malformed or over-cap discovery state payloads on preview.
        final overCap = utf8.encode(
          jsonEncode(<String, Object?>{
            'format': 'wnacg-local-backup',
            'v': localBackupFormatVersion,
            'createdAt': 1700000000000,
            'history': const <Object?>[],
            'properties': <String, String>{
              portableDiscoveryStateKey: jsonEncode(<String, Object?>{
                'v': 1,
                'seen': List<int>.generate(
                  maxDiscoverySeenIds + 1,
                  (i) => i + 1,
                ),
                'dismissed': const <int>[],
              }),
            },
          }),
        );
        await expectLater(
          engine.previewBackup(overCap),
          throwsA(isA<FormatException>()),
        );

        final badValue = utf8.encode(
          jsonEncode(<String, Object?>{
            'format': 'wnacg-local-backup',
            'v': localBackupFormatVersion,
            'createdAt': 1700000000000,
            'history': const <Object?>[],
            'properties': <String, String>{
              portableDiscoveryStateKey: jsonEncode(<String, Object?>{
                'v': 1,
                'seen': const <int>[0],
                'dismissed': const <int>[],
              }),
            },
          }),
        );
        await expectLater(
          engine.previewBackup(badValue),
          throwsA(isA<FormatException>()),
        );
      },
    );

    test(
      'preserves empty-tag dislikes while rejecting empty-tag likes in Cloud Sync writeProperties and Local Backup restore',
      () async {
        const accountScope = 'https://example.invalid::uid=untagged_dislike';
        final scopeId = recommendAccountScopeId(accountScope);
        final recommendKey = recommendStorageKeyForScope(accountScope);
        final cloudStore = StorageCloudSyncLocalStore(
          scopeProvider: () => accountScope,
        );

        // Cloud Sync writeProperties accepts valid untagged dislikes alongside
        // tagged likes and syncs them into SQLite recommend_feedback.
        await cloudStore.writeProperties(<String, String>{
          portableRecommendKey: jsonEncode(<String, Object?>{
            'v': 2,
            'enabled': true,
            'activeStyleId': 'default',
            'styles': <Map<String, Object?>>[
              <String, Object?>{
                'id': 'default',
                'name': '综合',
                'feedback': <String, Object?>{
                  '501': <String, Object?>{
                    'v': -1,
                    'tags': const <Object?>[],
                    'at': 1700000000501,
                  },
                  '503': <String, Object?>{
                    'v': 1,
                    'tags': const <String>['纯爱'],
                    'at': 1700000000503,
                  },
                },
              },
            ],
            'seq': 1,
          }),
        });

        final cloudSyncedRows = await storage.readRecommendFeedbackRows(
          scopeId,
        );
        final cloudById = <int, storage.RecommendFeedbackRow>{
          for (final row in cloudSyncedRows) row.workId: row,
        };
        expect(cloudById.keys, unorderedEquals(<int>[501, 503]));
        expect(cloudById[501]!.vote, -1);
        expect(cloudById[501]!.tagsJson, '[]');
        expect(cloudById[503]!.vote, 1);

        // Direct SQLite feedback sync also filters out untagged likes and
        // coerces non-string tag elements on dislikes to '[]'.
        await storage.writeRecommendPropertyAndSyncFeedback(
          propertyKey: recommendKey,
          accountScope: scopeId,
          value: jsonEncode(<String, Object?>{
            'v': 2,
            'enabled': true,
            'activeStyleId': 'default',
            'styles': <Map<String, Object?>>[
              <String, Object?>{
                'id': 'default',
                'name': '综合',
                'feedback': <String, Object?>{
                  '501': <String, Object?>{
                    'v': -1,
                    'tags': const <Object?>[],
                    'at': 1700000000501,
                  },
                  '502': <String, Object?>{
                    'v': 1,
                    'tags': const <Object?>[],
                    'at': 1700000000502,
                  },
                  '503': <String, Object?>{
                    'v': 1,
                    'tags': const <String>['纯爱'],
                    'at': 1700000000503,
                  },
                  '504': <String, Object?>{
                    'v': -1,
                    'tags': const <Object?>[123, null],
                    'at': 1700000000504,
                  },
                },
              },
            ],
            'seq': 2,
          }),
        );

        final syncedRows = await storage.readRecommendFeedbackRows(scopeId);
        final byId = <int, storage.RecommendFeedbackRow>{
          for (final row in syncedRows) row.workId: row,
        };
        expect(byId.keys, containsAll(<int>[501, 503, 504]));
        expect(byId.containsKey(502), isFalse);
        expect(byId[501]!.vote, -1);
        expect(byId[501]!.tagsJson, '[]');
        expect(byId[504]!.vote, -1);
        expect(byId[504]!.tagsJson, '[]');
        expect(byId[503]!.vote, 1);

        // Local Backup restore (same-device sanitized restore) preserves the
        // untagged dislikes in SQLite recommend_feedback.
        final engine = LocalBackupEngine(scopeProvider: () => accountScope);
        final backupBytes = await engine.exportBackup(
          categories: const <LocalBackupCategory>{
            LocalBackupCategory.recommendStyles,
          },
        );
        final preview = await engine.previewBackup(backupBytes);
        await engine.restoreBackup(
          preview,
          confirmed: true,
          categories: const <LocalBackupCategory>{
            LocalBackupCategory.recommendStyles,
          },
        );

        final restoredRows = await storage.readRecommendFeedbackRows(scopeId);
        final restoredById = <int, storage.RecommendFeedbackRow>{
          for (final row in restoredRows) row.workId: row,
        };
        expect(restoredById.keys, containsAll(<int>[501, 503, 504]));
        expect(restoredById.containsKey(502), isFalse);
        expect(restoredById[501]!.vote, -1);
        expect(restoredById[501]!.tagsJson, '[]');
        expect(await storage.readProperty(recommendKey), isNotEmpty);
      },
    );
  });

  group('writeRecommendPropertyAndSyncFeedback chunked batching', () {
    String buildRecommendDoc(int count) {
      final feedback = <String, Object?>{};
      for (var i = 1; i <= count; i++) {
        feedback['$i'] = <String, Object?>{
          'v': i.isEven ? 1 : -1,
          'tags': <String>['标签_$i'],
          'at': 1700000000000 + i,
        };
      }
      return jsonEncode(<String, Object?>{
        'v': 2,
        'enabled': true,
        'activeStyleId': 'default',
        'seq': 1,
        'styles': <Map<String, Object?>>[
          <String, Object?>{
            'id': 'default',
            'name': '综合',
            'feedback': feedback,
          },
        ],
      });
    }

    for (final count in const <int>[0, 1, 150, 151]) {
      test(
        'syncs $count feedback row(s) with exact migration-flag semantics, epoch bump, and scope isolation',
        () async {
          const accountA = 'https://example.invalid::uid=batch_a';
          const accountB = 'https://example.invalid::uid=batch_b';
          final scopeA = recommendAccountScopeId(accountA);
          final scopeB = recommendAccountScopeId(accountB);
          final propKeyA = recommendStorageKeyForScope(accountA);

          // Seed unrelated scope B.
          await storage.replaceRecommendFeedbackScope(
            scopeB,
            <storage.RecommendFeedbackRow>[
              storage.RecommendFeedbackRow(
                accountScope: scopeB,
                styleId: 'default',
                workId: 7777,
                vote: 1,
                tagsJson: '["isolated"]',
                updatedAt: 5555,
              ),
            ],
          );

          // Seed prior row + migration flag in scope A so count == 0 verifies
          // both row deletion and migration-flag deletion.
          await storage.replaceRecommendFeedbackScope(
            scopeA,
            <storage.RecommendFeedbackRow>[
              storage.RecommendFeedbackRow(
                accountScope: scopeA,
                styleId: 'default',
                workId: 6666,
                vote: 1,
                tagsJson: '["old"]',
                updatedAt: 4444,
              ),
            ],
          );

          final epochBefore = storage.recommendFeedbackSyncEpoch;
          await storage.writeRecommendPropertyAndSyncFeedback(
            propertyKey: propKeyA,
            value: buildRecommendDoc(count),
            accountScope: scopeA,
          );

          expect(storage.recommendFeedbackSyncEpoch, epochBefore + 1);
          final syncedA = await storage.readRecommendFeedbackRows(scopeA);
          expect(syncedA, hasLength(count));
          expect(syncedA.any((r) => r.workId == 6666), isFalse);

          final flagA = await storage.readProperty(
            '${storage.recommendFeedbackMigratedKeyPrefix}$scopeA',
          );
          expect(flagA, count == 0 ? '' : '1');

          // Scope B remains untouched.
          final syncedB = await storage.readRecommendFeedbackRows(scopeB);
          expect(syncedB, hasLength(1));
          expect(syncedB.single.workId, 7777);
        },
      );
    }
  });

  group('Empty sync payload purges SQLite recommend_feedback', () {
    for (final accountScope in <String?>[
      null,
      'https://example.invalid::uid=clear_sync_user',
    ]) {
      final scopeLabel = accountScope == null ? 'guest' : 'logged-in';

      test(
        '$scopeLabel: Cloud Sync clear payload purges SQLite feedback, clears migration flag, prevents resurrection on re-enable/backup, and preserves other scopes',
        () async {
          const otherAccount = 'https://example.invalid::uid=other_scope_user';
          final scopeId = recommendAccountScopeId(accountScope);
          final otherScopeId = recommendAccountScopeId(otherAccount);
          final recommendKey = recommendStorageKeyForScope(accountScope);

          final store = RecommendStore(
            scopeProvider: () => accountScope,
            legacyOriginScopesProvider: () => const <String>[],
            nowMs: () => 50000,
          );
          final otherStore = RecommendStore(
            scopeProvider: () => otherAccount,
            legacyOriginScopesProvider: () => const <String>[],
            nowMs: () => 51000,
          );
          final localSync = StorageCloudSyncLocalStore(
            scopeProvider: () => accountScope,
          );

          // Seed feedback in target scope and an unrelated scope.
          await store.setEnabled(true);
          await store.setFeedback(
            workId: 801,
            vote: TagFeedbackVote.like,
            tags: const <String>['纯爱'],
          );
          await store.setFeedback(
            workId: 802,
            vote: TagFeedbackVote.dislike,
            tags: const <String>['恐怖'],
          );

          await otherStore.setEnabled(true);
          await otherStore.setFeedback(
            workId: 901,
            vote: TagFeedbackVote.like,
            tags: const <String>['科幻'],
          );

          final flagKey =
              '${storage.recommendFeedbackMigratedKeyPrefix}$scopeId';
          final otherFlagKey =
              '${storage.recommendFeedbackMigratedKeyPrefix}$otherScopeId';
          expect(await storage.readProperty(flagKey), equals('1'));
          expect(
            await storage.readRecommendFeedbackRows(scopeId),
            hasLength(2),
          );

          // Warm in-memory cache on `store` before Cloud Sync clears it.
          final beforeClear = (await store.inspectState()).state;
          expect(beforeClear.feedback.keys, containsAll(<int>[801, 802]));

          // Cloud Sync propagates a cleared recommend bucket as `value: ''`.
          final epochBefore = storage.recommendFeedbackSyncEpoch;
          await localSync.writeProperties(<String, String>{
            portableRecommendKey: '',
          });

          // Scoped SQLite rows and migration flag must be purged, epoch bumped.
          expect(storage.recommendFeedbackSyncEpoch, greaterThan(epochBefore));
          expect(await storage.readRecommendFeedbackRows(scopeId), isEmpty);
          expect(await storage.readProperty(flagKey), equals(''));
          expect(await storage.readProperty(recommendKey), equals(''));

          // Cached and fresh RecommendStore instances both see empty state.
          final afterClearCached = (await store.inspectState()).state;
          expect(afterClearCached.enabled, isFalse);
          expect(afterClearCached.feedback, isEmpty);

          final afterClearFresh = (await RecommendStore(
            scopeProvider: () => accountScope,
            legacyOriginScopesProvider: () => const <String>[],
          ).inspectState()).state;
          expect(afterClearFresh.enabled, isFalse);
          expect(afterClearFresh.feedback, isEmpty);

          // Re-enabling recommendations must stay empty and not resurrect rows.
          await store.setEnabled(true);
          final afterReenableCached = (await store.inspectState()).state;
          expect(afterReenableCached.enabled, isTrue);
          expect(afterReenableCached.feedback, isEmpty);

          final afterReenableFresh = (await RecommendStore(
            scopeProvider: () => accountScope,
            legacyOriginScopesProvider: () => const <String>[],
          ).inspectState()).state;
          expect(afterReenableFresh.enabled, isTrue);
          expect(afterReenableFresh.feedback, isEmpty);

          // readBackupProperties must not resurrect deleted feedback.
          final backupProps = await storage.readBackupProperties(<String>{
            recommendKey,
          });
          final backupJson =
              jsonDecode(backupProps[recommendKey]!) as Map<String, Object?>;
          expect(backupJson['feedback'], isNull);

          // Unrelated scope must remain completely untouched.
          final otherRows = await storage.readRecommendFeedbackRows(
            otherScopeId,
          );
          expect(otherRows, hasLength(1));
          expect(otherRows.single.workId, equals(901));
          expect(await storage.readProperty(otherFlagKey), equals('1'));
        },
      );
    }

    test(
      'merge-mode applyBackup preserves existing SQLite feedback on empty merged payload while authoritative applyBackup purges it',
      () async {
        const accountScope = 'https://example.invalid::uid=apply_backup_empty';
        final scopeId = recommendAccountScopeId(accountScope);
        final recommendKey = recommendStorageKeyForScope(accountScope);
        final flagKey = '${storage.recommendFeedbackMigratedKeyPrefix}$scopeId';

        final store = RecommendStore(
          scopeProvider: () => accountScope,
          legacyOriginScopesProvider: () => const <String>[],
          nowMs: () => 60000,
        );
        await store.setEnabled(true);
        await store.setFeedback(
          workId: 911,
          vote: TagFeedbackVote.like,
          tags: const <String>['日常'],
        );
        expect(await storage.readRecommendFeedbackRows(scopeId), hasLength(1));
        expect(await storage.readProperty(flagKey), equals('1'));

        // Merge-mode applyBackup sets preserveExistingIfNoFeedback: true, so
        // an empty recommend payload must leave existing SQLite rows and flag intact.
        final epochBeforeMerge = storage.recommendFeedbackSyncEpoch;
        await storage.applyBackup(
          history: const <storage.StorageBackupHistoryEntry>[],
          properties: <String, String>{recommendKey: ''},
          mergeProperties: <String, String? Function(String?, String)>{
            recommendKey: (existing, incoming) => '',
          },
          recommendPropertyKey: recommendKey,
          recommendAccountScope: scopeId,
        );

        expect(storage.recommendFeedbackSyncEpoch, equals(epochBeforeMerge));
        final rowsAfterMerge = await storage.readRecommendFeedbackRows(scopeId);
        expect(rowsAfterMerge, hasLength(1));
        expect(rowsAfterMerge.single.workId, equals(911));
        expect(await storage.readProperty(flagKey), equals('1'));

        // Authoritative (non-merge) applyBackup sets preserveExistingIfNoFeedback: false,
        // so an empty recommend payload must purge SQLite rows and clear the migration flag.
        final epochBeforeReplace = storage.recommendFeedbackSyncEpoch;
        await storage.applyBackup(
          history: const <storage.StorageBackupHistoryEntry>[],
          properties: <String, String>{recommendKey: ''},
          recommendPropertyKey: recommendKey,
          recommendAccountScope: scopeId,
        );

        expect(
          storage.recommendFeedbackSyncEpoch,
          equals(epochBeforeReplace + 1),
        );
        expect(await storage.readRecommendFeedbackRows(scopeId), isEmpty);
        expect(await storage.readProperty(flagKey), equals(''));
      },
    );

    test(
      'merge-mode restore overlays SQLite feedback when local lab_tag_recommend_v1 property is empty and no tombstone exists',
      () async {
        const accountScope =
            'https://example.invalid::uid=empty_prop_sqlite_overlay';
        final scopeId = recommendAccountScopeId(accountScope);
        final recommendKey = recommendStorageKeyForScope(accountScope);
        final backupEngine = LocalBackupEngine(
          scopeProvider: () => accountScope,
        );

        // Build a valid backup containing feedback for workId 702.
        final seedStore = RecommendStore(
          scopeProvider: () => accountScope,
          legacyOriginScopesProvider: () => const <String>[],
          nowMs: () => 70000,
        );
        await seedStore.setEnabled(true);
        await seedStore.setFeedback(
          workId: 702,
          vote: TagFeedbackVote.like,
          tags: const <String>['科幻'],
        );
        final backupBytes = await backupEngine.exportBackup(
          categories: const <LocalBackupCategory>{
            LocalBackupCategory.recommendStyles,
          },
        );

        // Simulate local state where recommend_feedback SQLite has migrated
        // same-scope record (workId 701) while lab_tag_recommend_v1 is empty
        // and no explicit clear tombstone exists.
        await storage.writeProperty(recommendKey, '');
        await storage.replaceRecommendFeedbackScope(scopeId, <
          storage.RecommendFeedbackRow
        >[
          storage.RecommendFeedbackRow(
            accountScope: scopeId,
            styleId: 'default',
            workId: 701,
            vote: -1,
            tagsJson: jsonEncode(const <String>['恐怖']),
            updatedAt: 71000,
          ),
        ]);

        final preview = await backupEngine.previewBackup(backupBytes);
        await backupEngine.restoreBackup(
          preview,
          confirmed: true,
          categories: const <LocalBackupCategory>{
            LocalBackupCategory.recommendStyles,
          },
        );

        // Both the pre-existing SQLite feedback (701) and the imported
        // backup feedback (702) must be preserved and merged.
        final mergedRows = await storage.readRecommendFeedbackRows(scopeId);
        expect(
          mergedRows
              .map((r) => '${r.styleId}:${r.workId}:${r.vote}')
              .toSet(),
          equals(<String>{'default:701:-1', 'default:702:1'}),
        );

        final reloaded = (await RecommendStore(
          scopeProvider: () => accountScope,
          legacyOriginScopesProvider: () => const <String>[],
        ).inspectState()).state;
        expect(reloaded.feedback.keys, containsAll(<int>[701, 702]));
        expect(reloaded.feedback[701]?.vote, TagFeedbackVote.dislike);
        expect(reloaded.feedback[702]?.vote, TagFeedbackVote.like);
      },
    );

    test(
      'merge-mode applyBackup respects explicit clear tombstone and overwrite mode still replaces SQLite feedback when property is empty',
      () async {
        const accountScope =
            'https://example.invalid::uid=empty_prop_tombstone_and_overwrite';
        final scopeId = recommendAccountScopeId(accountScope);
        final recommendKey = recommendStorageKeyForScope(accountScope);
        final incomingDoc = jsonEncode(<String, Object?>{
          'v': 2,
          'enabled': true,
          'activeStyleId': 'default',
          'styles': <Map<String, Object?>>[
            <String, Object?>{
              'id': 'default',
              'name': '综合',
              'feedback': <String, Object?>{
                '802': <String, Object?>{
                  'v': 1,
                  'tags': <String>['恋爱'],
                  'at': 80000,
                },
              },
            },
          ],
        });

        // 1. Empty property + explicit clear tombstone -> existing SQLite row
        // must NOT be overlaid into mergeProperty's `existing` argument.
        await storage.writeProperty(recommendKey, '');
        await storage.writeProperty(
          'recommend_tombstones_v1_$scopeId',
          jsonEncode(<String, Object?>{'v': 1, 'clearedAt': 79000}),
        );
        await storage.replaceRecommendFeedbackScope(scopeId, <
          storage.RecommendFeedbackRow
        >[
          storage.RecommendFeedbackRow(
            accountScope: scopeId,
            styleId: 'default',
            workId: 801,
            vote: 1,
            tagsJson: jsonEncode(const <String>['校园']),
            updatedAt: 78000,
          ),
        ]);

        String? seenExistingWithTombstone;
        await storage.applyBackup(
          history: const <storage.StorageBackupHistoryEntry>[],
          properties: <String, String>{recommendKey: incomingDoc},
          mergeProperties: <String, String? Function(String?, String)>{
            recommendKey: (existing, incoming) {
              seenExistingWithTombstone = existing;
              return incoming;
            },
          },
          recommendPropertyKey: recommendKey,
          recommendAccountScope: scopeId,
        );
        expect(seenExistingWithTombstone, equals(''));
        final rowsAfterTombstone = await storage.readRecommendFeedbackRows(
          scopeId,
        );
        expect(
          rowsAfterTombstone.map((r) => r.workId).toSet(),
          equals(<int>{802}),
        );

        // 2. Overwrite mode (no mergeProperties) without tombstone -> replaces
        // existing SQLite feedback with incoming backup payload.
        await storage.writeProperty('recommend_tombstones_v1_$scopeId', '');
        await storage.writeProperty(recommendKey, '');
        await storage.replaceRecommendFeedbackScope(scopeId, <
          storage.RecommendFeedbackRow
        >[
          storage.RecommendFeedbackRow(
            accountScope: scopeId,
            styleId: 'default',
            workId: 803,
            vote: -1,
            tagsJson: jsonEncode(const <String>['悬疑']),
            updatedAt: 81000,
          ),
        ]);

        await storage.applyBackup(
          history: const <storage.StorageBackupHistoryEntry>[],
          properties: <String, String>{recommendKey: incomingDoc},
          recommendPropertyKey: recommendKey,
          recommendAccountScope: scopeId,
        );
        final rowsAfterOverwrite = await storage.readRecommendFeedbackRows(
          scopeId,
        );
        expect(
          rowsAfterOverwrite.map((r) => r.workId).toSet(),
          equals(<int>{802}),
        );
      },
    );
  });
}
