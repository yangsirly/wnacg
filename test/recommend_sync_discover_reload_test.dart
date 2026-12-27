import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_buckets.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_store.dart';
import 'package:wnacg/backend/history.dart' show historyChanges;
import 'package:wnacg/backend/local_backup.dart';
import 'package:wnacg/backend/portable_property_registry.dart';
import 'package:wnacg/backend/storage.dart' as storage;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/config_reload.dart';
import 'package:wnacg/configs/show_viewed_mark.dart';
import 'package:wnacg/lab/discover/creator_watch.dart';
import 'package:wnacg/lab/discover/discover_access.dart';
import 'package:wnacg/lab/discover/discover_models.dart';
import 'package:wnacg/lab/discover/discover_reload.dart';
import 'package:wnacg/lab/discover/feed_exclusions.dart';
import 'package:wnacg/lab/discover/recommend_preference_bridge.dart';
import 'package:wnacg/lab/recommend/discovery_state_store.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';

ComicSimple _comic(int id, String title) => ComicSimple(
  id: id,
  cover: 'https://example.test/$id.jpg',
  title: title,
  favouriteId: 0,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  Future<Directory> initTempStorage(String prefix) async {
    final dir = await Directory.systemTemp.createTemp(prefix);
    addTearDown(() async {
      await storage.closeStorage();
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    });
    await storage.initStorage(root: dir.path);
    return dir;
  }

  group('Solution 1: Recommendation sync/backup validation and merge fixes', () {
    test(
      'stitchRecommendProperty does not synthesize invalid folder when rawFolder is null and remote folder IDs remain',
      () {
        final mergedRecommend = <String, Object?>{
          'v': 2,
          'enabled': true,
          'activeStyleId': 'default',
          'seq': 2,
          'styles': <Map<String, Object?>>[
            <String, Object?>{
              'id': 'default',
              'name': '综合',
              'feedback': <String, Object?>{
                '101': <String, Object?>{
                  'v': 1,
                  'tags': <String>['纯爱'],
                  'at': 1000,
                },
              },
              'at': 2000,
            },
          ],
        };
        final remoteFolderBucket = <String, Object?>{
          'v': 1,
          'styles': <String, Object?>{
            'default': <int>[201, 202, 203],
          },
        };

        final stitched = stitchRecommendProperty(
          currentRaw: jsonEncode(mergedRecommend),
          recommend: mergedRecommend,
          folder: remoteFolderBucket,
        );

        final decoded = jsonDecode(stitched) as Map<String, Object?>;
        final styles = (decoded['styles'] as List).cast<Map<String, Object?>>();
        expect(styles.single.containsKey('folder'), isFalse);
        expect((styles.single['feedback'] as Map).containsKey('101'), isTrue);

        final inspection = inspectRecommendPayload(stitched);
        expect(inspection.issue, isNull);
        expect(inspection.state.feedback.keys, contains(101));
      },
    );

    test(
      'stitchRecommendProperty and mergeCloudSyncBucket recover already-locked synthetic folder payloads without discarding feedback',
      () {
        final lockedPayload = jsonEncode(<String, Object?>{
          'v': 2,
          'enabled': true,
          'activeStyleId': 'default',
          'seq': 2,
          'styles': <Map<String, Object?>>[
            <String, Object?>{
              'id': 'default',
              'name': '综合',
              'feedback': <String, Object?>{
                '55': <String, Object?>{
                  'v': 1,
                  'tags': <String>['校园'],
                  'at': 1234,
                },
              },
              'folder': <String, Object?>{
                'fid': 0,
                'name': '',
                'ids': <int>[301, 302],
                'miss': 0,
              },
              'at': 2000,
            },
          ],
        });

        // Confirm the legacy synthetic payload is rejected by RecommendStore.
        final beforeInspection = inspectRecommendPayload(lockedPayload);
        expect(
          beforeInspection.issue?.kind,
          RecommendStorageErrorKind.invalidStructure,
        );

        final split = splitRecommendDocument(lockedPayload);
        final merged = mergeCloudSyncBucket(
          'recommend',
          split.document,
          split.document,
        );
        final stitched = stitchRecommendProperty(
          currentRaw: lockedPayload,
          recommend: merged.document,
          folder: <String, Object?>{
            'v': 1,
            'styles': <String, Object?>{
              'default': <int>[301, 302],
            },
          },
        );

        final afterInspection = inspectRecommendPayload(stitched);
        expect(afterInspection.issue, isNull);
        expect(afterInspection.state.folderSnapshot, isNull);
        expect(afterInspection.state.feedback.keys, contains(55));
      },
    );

    test(
      'StorageCloudSyncLocalStore.writeProperties rejects invalid recommendation payloads without overwriting local feedback',
      () async {
        await initTempStorage('cloud_sync_validate_');

        final validLocal = jsonEncode(<String, Object?>{
          'v': 2,
          'enabled': true,
          'activeStyleId': 'default',
          'seq': 2,
          'styles': <Map<String, Object?>>[
            <String, Object?>{
              'id': 'default',
              'name': '综合',
              'feedback': <String, Object?>{
                '77': <String, Object?>{
                  'v': 1,
                  'tags': <String>['喜剧'],
                  'at': 1000,
                },
              },
              'at': 1000,
            },
          ],
        });
        await storage.writeRecommendPropertyAndSyncFeedback(
          propertyKey: recommendStorageKeyForScope(null),
          value: validLocal,
          accountScope: recommendAccountScopeId(null),
        );

        final invalidSynthetic = jsonEncode(<String, Object?>{
          'v': 2,
          'enabled': true,
          'activeStyleId': 'default',
          'seq': 2,
          'styles': <Map<String, Object?>>[
            <String, Object?>{
              'id': 'default',
              'name': '综合',
              'folder': <String, Object?>{
                'fid': 0,
                'name': '',
                'ids': <int>[10, 20],
                'miss': 0,
              },
            },
          ],
        });

        final localStore = StorageCloudSyncLocalStore(
          scopeProvider: () => null,
        );
        await expectLater(
          localStore.writeProperties(<String, String>{
            portableRecommendKey: invalidSynthetic,
          }),
          throwsA(
            isA<RecommendStorageException>().having(
              (e) => e.kind,
              'kind',
              RecommendStorageErrorKind.invalidStructure,
            ),
          ),
        );

        // Existing valid local recommendation payload and feedback remain intact.
        final stored = await storage.readProperty(
          recommendStorageKeyForScope(null),
        );
        expect(stored, validLocal);
        final inspection = inspectRecommendPayload(stored);
        expect(inspection.issue, isNull);
        expect(inspection.state.feedback.keys, contains(77));
      },
    );

    test(
      'v2 local backup restore advances seq above maxSerial and preserves restored styles',
      () async {
        await initTempStorage('backup_seq_advance_');

        final localPayload = jsonEncode(<String, Object?>{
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
                  'tags': <String>['纯爱'],
                  'at': 1000,
                },
              },
            },
            <String, Object?>{'id': 's1', 'name': '本地风格'},
          ],
        });
        await storage.writeProperty(
          recommendStorageKeyForScope(null),
          localPayload,
        );

        final backupBytes = utf8.encode(
          jsonEncode(<String, Object?>{
            'format': 'wnacg-local-backup',
            'v': localBackupFormatVersion,
            'createdAt': 2000,
            'history': const <Object>[],
            'properties': <String, String>{
              portableRecommendKey: jsonEncode(<String, Object?>{
                'v': 2,
                'enabled': true,
                'activeStyleId': 's5',
                'seq': 6,
                'styles': <Map<String, Object?>>[
                  <String, Object?>{'id': 'default', 'name': '综合'},
                  <String, Object?>{'id': 's5', 'name': '备份高编号风格'},
                ],
              }),
            },
          }),
        );

        final engine = LocalBackupEngine(scopeProvider: () => null);
        final preview = await engine.previewBackup(backupBytes);
        final result = await engine.restoreBackup(
          preview,
          confirmed: true,
          categories: const <LocalBackupCategory>{
            LocalBackupCategory.recommendStyles,
          },
        );

        expect(result.propertiesSkipped, 0);
        expect(result.warnings, isEmpty);

        final stored = await storage.readProperty(
          recommendStorageKeyForScope(null),
        );
        final decoded = jsonDecode(stored) as Map<String, Object?>;
        expect(decoded['seq'], greaterThanOrEqualTo(6));
        expect(decoded['activeStyleId'], 's5');
        final styleIds = (decoded['styles'] as List)
            .cast<Map>()
            .map((s) => s['id'])
            .toSet();
        expect(styleIds, containsAll(<String>['default', 's1', 's5']));
        expect(inspectRecommendPayload(stored).issue, isNull);
      },
    );

    test(
      'applyBackup and LocalBackupEngine.restoreBackup surface skipped recommendation merge warnings',
      () async {
        await initTempStorage('backup_skipped_warning_');

        final localPayload = jsonEncode(<String, Object?>{
          'v': 2,
          'enabled': true,
          'activeStyleId': 'default',
          'seq': 3,
          'styles': <Map<String, Object?>>[
            <String, Object?>{'id': 'default', 'name': '综合'},
            <String, Object?>{'id': 's1', 'name': '冲突名称'},
          ],
        });
        await storage.writeProperty(
          recommendStorageKeyForScope(null),
          localPayload,
        );

        // Backup assigns the same style ID 's1' a different name -> merge returns null.
        final backupBytes = utf8.encode(
          jsonEncode(<String, Object?>{
            'format': 'wnacg-local-backup',
            'v': localBackupFormatVersion,
            'createdAt': 2000,
            'history': const <Object>[],
            'properties': <String, String>{
              portableRecommendKey: jsonEncode(<String, Object?>{
                'v': 2,
                'enabled': true,
                'activeStyleId': 'default',
                'seq': 3,
                'styles': <Map<String, Object?>>[
                  <String, Object?>{'id': 'default', 'name': '综合'},
                  <String, Object?>{'id': 's1', 'name': '另一个名称'},
                ],
              }),
            },
          }),
        );

        final engine = LocalBackupEngine(scopeProvider: () => null);
        final preview = await engine.previewBackup(backupBytes);
        final result = await engine.restoreBackup(
          preview,
          confirmed: true,
          categories: const <LocalBackupCategory>{
            LocalBackupCategory.recommendStyles,
          },
        );

        expect(result.propertiesReplaced, 1);
        expect(result.propertiesSkipped, 0);
        expect(result.warnings, isNotEmpty);
        expect(result.warnings.first, contains('推荐风格'));
        expect(result.refreshNotice, contains('推荐风格'));
        expect(
          await storage.readProperty(recommendStorageKeyForScope(null)),
          localPayload,
        );
      },
    );
  });

  group('Solution 2: Unified discovery cache reload coordinator', () {
    test(
      'reloadRestoredConfigs(reloadDiscover: true) refreshes discoverEnabled, clears discoverFeedRuleCache, reloads creatorWatchController with 0 extra SELECTs',
      () async {
        await initTempStorage('discover_reload_backup_');
        addTearDown(() async {
          discoverFeedRuleCache.clear();
          await creatorWatchController.handleAccountSessionChanged();
        });

        await storage.writeProperties(<String, String>{
          portableDiscoverEnabledKey: 'false',
          creatorWatchStorageKeyForScope(null): jsonEncode(<String, Object?>{
            'v': 1,
            'authors': <Map<String, Object?>>[
              <String, Object?>{'name': 'OldArtist', 'aliases': <String>[]},
            ],
            'hits': const <Object>[],
          }),
        });
        await reloadDiscoverEnabled();
        expect(discoverEnabled.value, isFalse);
        await creatorWatchController.reloadAfterExternalStorageWrite();
        expect(
          creatorWatchController.state?.authors.map((a) => a.name).toList(),
          <String>['OldArtist'],
        );

        var ruleReads = 0;
        await discoverFeedRuleCache.load(DiscoverSource.updates, () async {
          ruleReads++;
          return DiscoverRuleSet.empty;
        });
        expect(ruleReads, 1);

        storage.resetDebugPropertiesSelectCount();
        await storage.applyBackup(
          history: const <storage.StorageBackupHistoryEntry>[],
          properties: <String, String>{
            portableDiscoverEnabledKey: 'true',
            creatorWatchStorageKeyForScope(null): jsonEncode(<String, Object?>{
              'v': 1,
              'authors': <Map<String, Object?>>[
                <String, Object?>{
                  'name': 'RestoredArtist',
                  'aliases': <String>[],
                },
              ],
              'hits': const <Object>[],
            }),
          },
        );
        await reloadRestoredConfigs(
          reloadPreferences: false,
          reloadDiscover: true,
          reloadRecommend: false,
        );

        // Zero extra SQLite SELECT queries on properties.
        expect(storage.debugPropertiesSelectCount, 0);
        expect(discoverEnabled.value, isTrue);
        expect(
          creatorWatchController.state?.authors.map((a) => a.name).toList(),
          <String>['RestoredArtist'],
        );

        // discoverFeedRuleCache was cleared so next load re-reads.
        await discoverFeedRuleCache.load(DiscoverSource.updates, () async {
          ruleReads++;
          return DiscoverRuleSet.empty;
        });
        expect(ruleReads, 2);
      },
    );

    test(
      'StorageCloudSyncLocalStore.writeProperties reloads discovery caches selectively per written logical key',
      () async {
        await initTempStorage('discover_reload_cloud_sync_');
        addTearDown(() async {
          discoverFeedRuleCache.clear();
          await creatorWatchController.handleAccountSessionChanged();
        });

        await storage.writeProperty(portableDiscoverEnabledKey, 'false');
        await reloadDiscoverEnabled();
        expect(discoverEnabled.value, isFalse);

        var ruleReads = 0;
        await discoverFeedRuleCache.load(DiscoverSource.rank, () async {
          ruleReads++;
          return DiscoverRuleSet.empty;
        });
        expect(ruleReads, 1);

        final localStore = StorageCloudSyncLocalStore(
          scopeProvider: () => null,
        );

        // Writing only discoverEnabled refreshes discoverEnabled without clearing feed rule cache.
        await localStore.writeProperties(<String, String>{
          portableDiscoverEnabledKey: 'true',
        });
        expect(discoverEnabled.value, isTrue);
        await discoverFeedRuleCache.load(DiscoverSource.rank, () async {
          ruleReads++;
          return DiscoverRuleSet.empty;
        });
        expect(ruleReads, 1);

        // Writing rank rules clears discoverFeedRuleCache.
        await localStore.writeProperties(<String, String>{
          portableDiscoverRankKey: '{"v":1,"rules":[]}',
        });
        await discoverFeedRuleCache.load(DiscoverSource.rank, () async {
          ruleReads++;
          return DiscoverRuleSet.empty;
        });
        expect(ruleReads, 2);

        // Writing creatorWatch reloads creatorWatchController.
        await localStore.writeProperties(<String, String>{
          portableCreatorWatchKey: jsonEncode(<String, Object?>{
            'v': 1,
            'authors': <Map<String, Object?>>[
              <String, Object?>{'name': 'SyncedArtist', 'aliases': <String>[]},
            ],
            'hits': const <Object>[],
          }),
        });
        expect(
          creatorWatchController.state?.authors.map((a) => a.name).toList(),
          <String>['SyncedArtist'],
        );
      },
    );

    test(
      'reloadDiscoverAfterExternalStorageWrite isolates errors across steps',
      () async {
        var cleared = false;
        var reloadedWatch = false;
        final cache = DiscoverFeedRuleCache(scopeProvider: () => null);
        await cache.load(DiscoverSource.updates, () async {
          return DiscoverRuleSet.empty;
        });
        final controller = CreatorWatchController(
          repository: CreatorWatchRepository(
            read: (_) async {
              reloadedWatch = true;
              return '';
            },
            write: (_, _) async {},
            scopeProvider: () => null,
          ),
        );
        addTearDown(controller.dispose);

        await reloadDiscoverAfterExternalStorageWrite(
          reloadEnabledFn: () async => throw StateError('injected failure'),
          feedRuleCache: cache,
          creatorWatch: controller,
        );

        await cache.load(DiscoverSource.updates, () async {
          cleared = true;
          return DiscoverRuleSet.empty;
        });
        expect(cleared, isTrue);
        expect(reloadedWatch, isTrue);
      },
    );

    test(
      'CreatorWatchController observeLoaded and saveArtist after external write preserve restored/synced watched creators',
      () async {
        var raw = jsonEncode(<String, Object?>{
          'v': 1,
          'authors': <Map<String, Object?>>[
            <String, Object?>{'name': 'BeforeArtist', 'aliases': <String>[]},
          ],
          'hits': const <Object>[],
        });
        final controller = CreatorWatchController(
          repository: CreatorWatchRepository(
            read: (_) async => raw,
            write: (_, value) async => raw = value,
            scopeProvider: () => null,
          ),
        );
        addTearDown(controller.dispose);

        await controller.load();
        expect(controller.state!.authors.single.name, 'BeforeArtist');

        // Simulate external SQLite write from backup restore or cloud sync.
        raw = jsonEncode(<String, Object?>{
          'v': 1,
          'authors': <Map<String, Object?>>[
            <String, Object?>{'name': 'SyncedArtist', 'aliases': <String>[]},
          ],
          'hits': const <Object>[],
        });
        await controller.reloadAfterExternalStorageWrite();

        // Subsequent observation and artist edit must merge against SyncedArtist.
        await controller.observeLoaded(<ComicSimple>[
          _comic(42, '[AUTHOR: SyncedArtist] new work'),
        ]);
        await controller.load();
        expect(controller.state!.authors.map((a) => a.name).toList(), <String>[
          'SyncedArtist',
        ]);
        expect(controller.state!.hits.map((h) => h.id).toList(), <int>[42]);

        await controller.saveArtist(WatchedArtist(name: 'AddedArtist'));
        final persisted = jsonDecode(raw) as Map<String, Object?>;
        final persistedNames = (persisted['authors'] as List)
            .cast<Map>()
            .map((a) => a['name'])
            .toSet();
        expect(
          persistedNames,
          containsAll(<String>['SyncedArtist', 'AddedArtist']),
        );
      },
    );

    test(
      'StorageCloudSyncLocalStore.writeProperties reloads feed exclusion opt-in, discovery state, and settings immediately',
      () async {
        await initTempStorage('cloud_sync_live_reload_');
        final discoveryStore = DiscoveryStateStore(scopeProvider: () => null);
        configureRecommendPreferenceBridgeForTest(
          RecommendPreferenceBridge(
            discoveryStateStore: discoveryStore,
            subscribeGlobalEvents: false,
          ),
        );
        addTearDown(() async {
          resetRecommendPreferenceBridgeForTest();
          resetDiscoverFeedExclusionsForTest();
        });

        await storage.writeProperties(<String, String>{
          portableDiscoverFeedExclusionsEnabledKey: 'false',
          'showViewedMark': 'false',
          portableDiscoveryStateKey: jsonEncode(<String, Object?>{
            'v': 1,
            'seen': <int>[1],
            'dismissed': <int>[10],
          }),
        });
        await reloadDiscoverFeedExclusionsEnabled();
        await initShowViewedMark();
        await discoveryStore.load();
        expect(discoverFeedExclusionsOptIn.value, isFalse);
        expect(showViewedMark, isFalse);
        expect(discoveryStore.current.dismissedIds, <int>{10});

        final localStore = StorageCloudSyncLocalStore(
          scopeProvider: () => null,
        );
        await localStore.writeProperties(<String, String>{
          portableDiscoverFeedExclusionsEnabledKey: 'true',
          'showViewedMark': 'true',
          portableDiscoveryStateKey: jsonEncode(<String, Object?>{
            'v': 1,
            'seen': <int>[1, 2],
            'dismissed': <int>[10, 99],
          }),
        });

        expect(discoverFeedExclusionsOptIn.value, isTrue);
        expect(showViewedMark, isTrue);
        expect(discoveryStore.current.dismissedIds, <int>{10, 99});
      },
    );

    test(
      'StorageCloudSyncLocalStore.writeHistory emits historyChanges and invalidates labTagRecommendController caches',
      () async {
        await initTempStorage('cloud_sync_history_reload_');
        var historyEvents = 0;
        final sub = historyChanges.listen((_) => historyEvents++);
        addTearDown(sub.cancel);

        await labTagRecommendController.setEnabled(true);
        await labTagRecommendController.loadView();
        expect(labTagRecommendController.snapshot.dataset, isNotNull);

        final localStore = StorageCloudSyncLocalStore(
          scopeProvider: () => null,
        );
        await localStore.writeHistory(const <CloudSyncHistoryRow>[
          CloudSyncHistoryRow(
            id: 777,
            title: 'Synced Comic',
            page: 5,
            at: 1700000000777,
          ),
        ]);
        await Future<void>.delayed(Duration.zero);

        expect(historyEvents, 1);
        expect(labTagRecommendController.snapshot.dataset, isNull);
        expect(labTagRecommendController.snapshot.ranking, isNull);
        expect(labTagRecommendController.snapshot.rankedItems, isEmpty);

        // Re-importing the exact same older/equal timestamp emits no redundant event.
        await localStore.writeHistory(const <CloudSyncHistoryRow>[
          CloudSyncHistoryRow(
            id: 777,
            title: 'Synced Comic',
            page: 5,
            at: 1700000000777,
          ),
        ]);
        await Future<void>.delayed(Duration.zero);
        expect(historyEvents, 1);
      },
    );

    test(
      'reloadDiscoverAfterExternalStorageWrite isolates failures in feed exclusions and discovery state reloads',
      () async {
        var discoveryStateReloaded = false;
        var feedExclusionsReloaded = false;
        await reloadDiscoverAfterExternalStorageWrite(
          reloadEnabledFn: () async => throw StateError('enabled failed'),
          reloadFeedExclusionsFn: () async {
            feedExclusionsReloaded = true;
            throw StateError('feed exclusions failed');
          },
          clearFeedRules: false,
          reloadCreatorWatch: false,
          reloadDiscoveryStateFn: () async {
            discoveryStateReloaded = true;
          },
        );
        expect(feedExclusionsReloaded, isTrue);
        expect(discoveryStateReloaded, isTrue);
      },
    );
  });
}
