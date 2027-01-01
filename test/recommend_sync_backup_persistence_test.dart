import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_buckets.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_controller.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_crypto_worker.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_model.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_scheduler.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_store.dart';
import 'package:wnacg/backend/local_backup.dart';
import 'package:wnacg/backend/portable_property_registry.dart';
import 'package:wnacg/backend/storage.dart' as storage;
import 'package:wnacg/lab/recommend/discovery_state_store.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';

import 'support/cloud_sync_fakes.dart';

class _TestClock implements CloudSyncClock {
  _TestClock([DateTime? initial])
    : _now = initial ?? DateTime.utc(2026, 6, 1, 12, 0, 0);

  DateTime _now;

  @override
  DateTime now() => _now;

  void advance(Duration delta) {
    _now = _now.add(delta);
  }
}

class _TestConnectivity implements CloudSyncConnectivity {
  @override
  bool get onWifi => true;

  @override
  bool get lowBattery => false;
}

class _BucketRecord {
  _BucketRecord(this.rev, this.bytes, this.updatedAt);

  final int rev;
  final Uint8List bytes;
  final int updatedAt;
}

class _TwoDeviceSyncServer extends http.BaseClient {
  final Map<String, _BucketRecord> buckets = <String, _BucketRecord>{};
  int getCount = 0;
  int putCount = 0;
  int _nowMs = 1700000000000;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final path = request.url.path;
    if (request.method == 'POST' && path.endsWith('/v1/session')) {
      return _json(200, <String, Object?>{
        'token': 'tok-1',
        'expiresAt': _nowMs + 3600000,
      });
    }
    final match = RegExp(r'/v1/buckets/([a-z_]+)$').firstMatch(path);
    if (match == null) {
      return _json(404, <String, Object?>{'error': 'not_found'});
    }
    final name = match.group(1)!;
    if (request.method == 'GET') {
      getCount++;
      final existing = buckets[name];
      if (existing == null) {
        return _json(404, <String, Object?>{'error': 'missing'});
      }
      return _json(200, <String, Object?>{
        'rev': existing.rev,
        'updatedAt': existing.updatedAt,
        'ciphertext': base64Encode(existing.bytes),
        'sha256': sha256.convert(existing.bytes).toString(),
      });
    }
    if (request.method == 'PUT') {
      putCount++;
      final bodyStr = await request.finalize().bytesToString();
      final body = jsonDecode(bodyStr) as Map<String, Object?>;
      final bytes = Uint8List.fromList(
        base64Decode(body['ciphertext'] as String),
      );
      final expectedRev = int.tryParse(request.headers['if-match'] ?? '0') ?? 0;
      final current = buckets[name];
      final currentRev = current?.rev ?? 0;
      if (expectedRev != currentRev) {
        return _json(409, <String, Object?>{
          'error': 'conflict',
          'rev': currentRev,
          if (current != null) 'updatedAt': current.updatedAt,
          if (current != null) 'ciphertext': base64Encode(current.bytes),
          if (current != null)
            'sha256': sha256.convert(current.bytes).toString(),
        });
      }
      _nowMs += 1000;
      final nextRev = currentRev + 1;
      buckets[name] = _BucketRecord(nextRev, bytes, _nowMs);
      return _json(200, <String, Object?>{'rev': nextRev, 'updatedAt': _nowMs});
    }
    return _json(405, <String, Object?>{'error': 'method_not_allowed'});
  }

  http.StreamedResponse _json(int status, Map<String, Object?> body) {
    final bytes = utf8.encode(jsonEncode(body));
    return http.StreamedResponse(
      Stream<List<int>>.value(bytes),
      status,
      headers: const <String, String>{'content-type': 'application/json'},
    );
  }
}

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

  group('Solution 1: Self-describing recommend_folder entries with LWW merge', () {
    test(
      'capped whole-folder snapshots merge via LWW without exceeding lim-miss or throwing FormatException',
      () async {
        await initTempStorage('sol1_capped_folder_');

        final deviceARaw = jsonEncode(<String, Object?>{
          'v': 2,
          'enabled': true,
          'activeStyleId': 'default',
          'seq': 2,
          'styles': <Map<String, Object?>>[
            <String, Object?>{
              'id': 'default',
              'name': '综合',
              'at': 1000,
              'folder': <String, Object?>{
                'fid': 42,
                'name': '收藏A',
                'ids': <int>[101, 102, 103, 104],
                'miss': 1,
                'fp': 1,
                'mp': 1,
                'lim': 5,
                'whole': true,
                'at': 1000,
              },
            },
          ],
        });
        final deviceBRaw = jsonEncode(<String, Object?>{
          'v': 2,
          'enabled': true,
          'activeStyleId': 'default',
          'seq': 2,
          'styles': <Map<String, Object?>>[
            <String, Object?>{
              'id': 'default',
              'name': '综合',
              'at': 2000,
              'folder': <String, Object?>{
                'fid': 42,
                'name': '收藏A',
                'ids': <int>[201, 202, 203, 204],
                'miss': 1,
                'fp': 1,
                'mp': 1,
                'lim': 5,
                'whole': true,
                'at': 2000,
              },
            },
          ],
        });

        final exportedA = exportCloudSyncBuckets(
          properties: <String, String>{cloudSyncRecommendKey: deviceARaw},
          history: const <CloudSyncHistoryRow>[],
          stamps: const CloudSyncStampBook(),
          nowMs: 1000,
        );
        final exportedB = exportCloudSyncBuckets(
          properties: <String, String>{cloudSyncRecommendKey: deviceBRaw},
          history: const <CloudSyncHistoryRow>[],
          stamps: const CloudSyncStampBook(),
          nowMs: 2000,
        );

        final mergedRecommend = mergeCloudSyncBucket(
          'recommend',
          exportedA.buckets['recommend'],
          exportedB.buckets['recommend'],
        );
        final mergedFolder = mergeCloudSyncBucket(
          'recommend_folder',
          exportedA.buckets['recommend_folder'],
          exportedB.buckets['recommend_folder'],
        );

        final folderEntry =
            (mergedFolder.document['styles'] as Map)['default'] as Map;
        expect(folderEntry['fid'], 42);
        expect(folderEntry['at'], 2000);
        expect(folderEntry['miss'], 1);
        expect(folderEntry['lim'], 5);
        expect(folderEntry['ids'], <int>[201, 202, 203, 204]);

        final stitched = stitchRecommendProperty(
          currentRaw: deviceARaw,
          recommend: mergedRecommend.document,
          folder: mergedFolder.document,
        );
        final inspection = inspectRecommendPayload(stitched);
        expect(inspection.issue, isNull);
        expect(inspection.state.folderSnapshot?.taggedWorkIds, <int>[
          201,
          202,
          203,
          204,
        ]);

        // Writing through StorageCloudSyncLocalStore must succeed without FormatException.
        final localStore = StorageCloudSyncLocalStore(
          scopeProvider: () => null,
        );
        await localStore.writeProperties(<String, String>{
          portableRecommendKey: stitched,
        });
        final stored = await storage.readProperty(
          recommendStorageKeyForScope(null),
        );
        expect(inspectRecommendPayload(stored).issue, isNull);
      },
    );

    test(
      'switching a style from folder A to folder B replaces work IDs cleanly via LWW',
      () {
        final rawA = jsonEncode(<String, Object?>{
          'v': 2,
          'enabled': true,
          'activeStyleId': 'default',
          'seq': 2,
          'styles': <Map<String, Object?>>[
            <String, Object?>{
              'id': 'default',
              'name': '综合',
              'at': 1000,
              'folder': <String, Object?>{
                'fid': 10,
                'name': '旧夹',
                'ids': <int>[1, 2, 3],
                'miss': 0,
                'whole': true,
                'at': 1000,
              },
            },
          ],
        });
        final rawB = jsonEncode(<String, Object?>{
          'v': 2,
          'enabled': true,
          'activeStyleId': 'default',
          'seq': 2,
          'styles': <Map<String, Object?>>[
            <String, Object?>{
              'id': 'default',
              'name': '综合',
              'at': 2000,
              'folder': <String, Object?>{
                'fid': 20,
                'name': '新夹',
                'ids': <int>[8, 9],
                'miss': 0,
                'fp': 1,
                'mp': 1,
                'whole': true,
                'at': 2000,
              },
            },
          ],
        });
        final expA = exportCloudSyncBuckets(
          properties: <String, String>{cloudSyncRecommendKey: rawA},
          history: const <CloudSyncHistoryRow>[],
          stamps: const CloudSyncStampBook(),
          nowMs: 1000,
        );
        final expB = exportCloudSyncBuckets(
          properties: <String, String>{cloudSyncRecommendKey: rawB},
          history: const <CloudSyncHistoryRow>[],
          stamps: const CloudSyncStampBook(),
          nowMs: 2000,
        );

        final mergedRec = mergeCloudSyncBucket(
          'recommend',
          expA.buckets['recommend'],
          expB.buckets['recommend'],
        );
        final mergedFolder = mergeCloudSyncBucket(
          'recommend_folder',
          expA.buckets['recommend_folder'],
          expB.buckets['recommend_folder'],
        );

        final stitched = stitchRecommendProperty(
          currentRaw: rawA,
          recommend: mergedRec.document,
          folder: mergedFolder.document,
        );
        final inspection = inspectRecommendPayload(stitched);
        expect(inspection.issue, isNull);
        expect(inspection.state.folderSnapshot?.folderId, 20);
        expect(inspection.state.folderSnapshot?.folderName, '新夹');
        expect(inspection.state.folderSnapshot?.taggedWorkIds, <int>[8, 9]);
      },
    );

    test(
      'clearing a folder propagates via clear marker and does not re-attach stale local folder',
      () {
        final localWithFolder = jsonEncode(<String, Object?>{
          'v': 2,
          'enabled': true,
          'activeStyleId': 'default',
          'seq': 2,
          'styles': <Map<String, Object?>>[
            <String, Object?>{
              'id': 'default',
              'name': '综合',
              'at': 1000,
              'folder': <String, Object?>{
                'fid': 10,
                'name': '旧夹',
                'ids': <int>[1, 2, 3],
                'miss': 0,
                'whole': true,
                'at': 1000,
              },
            },
          ],
        });
        final remoteCleared = jsonEncode(<String, Object?>{
          'v': 2,
          'enabled': true,
          'activeStyleId': 'default',
          'seq': 2,
          'styles': <Map<String, Object?>>[
            <String, Object?>{'id': 'default', 'name': '综合', 'at': 2000},
          ],
        });
        final remoteTombstones = jsonEncode(<String, Object?>{
          'v': 2,
          'fclrAt': <String, int>{'default': 2000},
        });

        final expLocal = exportCloudSyncBuckets(
          properties: <String, String>{cloudSyncRecommendKey: localWithFolder},
          history: const <CloudSyncHistoryRow>[],
          stamps: const CloudSyncStampBook(),
          nowMs: 1000,
        );
        final expRemote = exportCloudSyncBuckets(
          properties: <String, String>{
            cloudSyncRecommendKey: remoteCleared,
            cloudSyncRecommendTombstonesKey: remoteTombstones,
          },
          history: const <CloudSyncHistoryRow>[],
          stamps: const CloudSyncStampBook(),
          nowMs: 2000,
        );

        final mergedRec = mergeCloudSyncBucket(
          'recommend',
          expLocal.buckets['recommend'],
          expRemote.buckets['recommend'],
        );
        final mergedFolder = mergeCloudSyncBucket(
          'recommend_folder',
          expLocal.buckets['recommend_folder'],
          expRemote.buckets['recommend_folder'],
        );

        expect(
          (mergedFolder.document['styles'] as Map)['default'],
          <String, Object?>{'cleared': true, 'at': 2000},
        );
        final stitched = stitchRecommendProperty(
          currentRaw: localWithFolder,
          recommend: mergedRec.document,
          folder: mergedFolder.document,
        );
        final inspection = inspectRecommendPayload(stitched);
        expect(inspection.issue, isNull);
        expect(inspection.state.folderSnapshot, isNull);
      },
    );

    test(
      'legacy List<int> recommend_folder enforces lim-miss cap and ignores mismatched fid/at',
      () {
        final recommendDoc = <String, Object?>{
          'v': 2,
          'enabled': true,
          'activeStyleId': 'default',
          'seq': 2,
          'styles': <Map<String, Object?>>[
            <String, Object?>{
              'id': 'default',
              'name': '综合',
              'at': 1000,
              'folder': <String, Object?>{
                'fid': 10,
                'name': '遗留夹',
                'ids': <int>[],
                'miss': 1,
                'fp': 1,
                'mp': 1,
                'lim': 4,
                'whole': true,
                'at': 1000,
              },
            },
          ],
        };
        // Legacy bare list has 5 IDs, exceeding lim - miss = 3.
        final legacyFolderDoc = <String, Object?>{
          'v': 1,
          'styles': <String, Object?>{
            'default': <int>[50, 10, 40, 20, 30],
          },
        };
        final stitchedLegacy = stitchRecommendProperty(
          currentRaw: null,
          recommend: recommendDoc,
          folder: legacyFolderDoc,
        );
        final inspection = inspectRecommendPayload(stitchedLegacy);
        expect(inspection.issue, isNull);
        expect(inspection.state.folderSnapshot?.taggedWorkIds, <int>[
          10,
          40,
          50,
        ]);

        // Self-describing entry with mismatched fid must NOT be attached.
        final mismatchedFolderDoc = <String, Object?>{
          'v': 1,
          'styles': <String, Object?>{
            'default': <String, Object?>{
              'ids': <int>[999],
              'fid': 99,
              'at': 1000,
              'miss': 0,
              'whole': true,
            },
          },
        };
        final stitchedMismatch = stitchRecommendProperty(
          currentRaw: null,
          recommend: recommendDoc,
          folder: mismatchedFolderDoc,
        );
        final mismatchInspection = inspectRecommendPayload(stitchedMismatch);
        expect(mismatchInspection.issue, isNull);
        expect(mismatchInspection.state.folderSnapshot, isNull);
      },
    );
  });

  group(
    'Solution 2: Pull-before-push, empty-bucket propagation, tombstones, and discovery reload',
    () {
      CloudSyncController makeController({
        required MemoryCloudSyncSecretStore secrets,
        required MemoryCloudSyncLocalStore local,
        required _TestClock clock,
        required _TwoDeviceSyncServer server,
      }) {
        return CloudSyncController(
          secrets: secrets,
          local: local,
          clock: clock,
          connectivity: _TestConnectivity(),
          loginReader: () async => const CloudSyncLogin(
            loggedIn: true,
            nicename: 'tester',
            origin: 'https://www.wnacg.com',
            cookie: 'sid=ok',
          ),
          httpClient: server,
          cryptoWorker: const CloudSyncCryptoWorker.inline(),
        );
      }

      test(
        'syncNow and flushAutomatic pull remote updates on Device B and propagate cleared buckets',
        () async {
          final server = _TwoDeviceSyncServer();
          final clockA = _TestClock(DateTime.utc(2026, 6, 1, 12, 0, 0));
          final clockB = _TestClock(DateTime.utc(2026, 6, 1, 12, 0, 0));
          final secretsA = MemoryCloudSyncSecretStore();
          final secretsB = MemoryCloudSyncSecretStore();
          final localA = MemoryCloudSyncLocalStore();
          final localB = MemoryCloudSyncLocalStore();

          localA.properties[cloudSyncRecommendKey] = jsonEncode(
            <String, Object?>{
              'v': 2,
              'enabled': true,
              'activeStyleId': 'default',
              'seq': 2,
              'at': 1000,
              'styles': <Map<String, Object?>>[
                <String, Object?>{
                  'id': 'default',
                  'name': '综合',
                  'at': 1000,
                  'feedback': <String, Object?>{
                    '55': <String, Object?>{
                      'v': 1,
                      'tags': <String>['纯爱'],
                      'at': 1000,
                    },
                  },
                },
              ],
            },
          );

          final deviceA = makeController(
            secrets: secretsA,
            local: localA,
            clock: clockA,
            server: server,
          );
          await deviceA.load();
          await deviceA.setServerUrl('https://sync.example');
          await deviceA.enableWithRecoveryCode('shared-passphrase-2026');
          await deviceA.syncNow();
          expect(deviceA.error, isNull);

          // Pair Device B with the same passphrase.
          final deviceB = makeController(
            secrets: secretsB,
            local: localB,
            clock: clockB,
            server: server,
          );
          await deviceB.load();
          await deviceB.setServerUrl('https://sync.example');
          await deviceB.enableWithRecoveryCode('shared-passphrase-2026');
          expect(deviceB.error, isNull);
          expect(localB.properties[cloudSyncRecommendKey], contains('"55"'));

          // Missing metadata after a scope change is not an explicit clear.
          final rev = server.buckets['recommend']!.rev;
          localA.properties.remove(cloudSyncRecommendKey);
          await deviceA.syncNow();
          expect(deviceA.error, isNull);
          expect(server.buckets['recommend']!.rev, rev);
          expect(localA.properties[cloudSyncRecommendKey], contains('"55"'));
          expect(
            localA.properties[cloudSyncRecommendKey],
            contains('"enabled":true'),
          );

          // Device A adds a new vote and syncs.
          clockA.advance(const Duration(seconds: 10));
          localA.properties[cloudSyncRecommendKey] = jsonEncode(
            <String, Object?>{
              'v': 2,
              'enabled': true,
              'activeStyleId': 'default',
              'seq': 2,
              'at': 2000,
              'styles': <Map<String, Object?>>[
                <String, Object?>{
                  'id': 'default',
                  'name': '综合',
                  'at': 2000,
                  'feedback': <String, Object?>{
                    '55': <String, Object?>{
                      'v': 1,
                      'tags': <String>['纯爱'],
                      'at': 1000,
                    },
                    '77': <String, Object?>{
                      'v': 1,
                      'tags': <String>['喜剧'],
                      'at': 2000,
                    },
                  },
                },
              ],
            },
          );
          await deviceA.syncNow();
          expect(deviceA.error, isNull);

          // Device B calls syncNow() WITHOUT restoreFromCloud() and receives vote 77.
          await deviceB.syncNow();
          expect(deviceB.error, isNull);
          expect(localB.properties[cloudSyncRecommendKey], contains('"77"'));

          // Device A explicitly clears and disables recommend (empty property +
          // explicit clearedAt tombstone) and syncs.
          clockA.advance(const Duration(minutes: 1));
          final clearAt = clockA.now().millisecondsSinceEpoch;
          localA.properties[cloudSyncRecommendKey] = '';
          localA.properties[cloudSyncRecommendTombstonesKey] = jsonEncode(
            <String, Object?>{'v': 1, 'clearedAt': clearAt},
          );
          await deviceA.syncNow();
          expect(deviceA.error, isNull);

          // Device B pulls automatically via flushAutomatic() after autoPullInterval.
          clockB.advance(const Duration(minutes: 10));
          await deviceB.flushAutomatic();
          expect(deviceB.error, isNull);
          expect(localB.properties[cloudSyncRecommendKey], '');
          expect(
            parseRecommendExplicitClearedAt(
              localB.properties[cloudSyncRecommendTombstonesKey],
            ),
            clearAt,
          );
        },
      );

      test(
        'bare empty recommend property without clear tombstone never overwrites cloud and recovers on equal rev',
        () async {
          final server = _TwoDeviceSyncServer();
          final clockA = _TestClock(DateTime.utc(2026, 4, 10, 12, 0));
          final secretsA = MemoryCloudSyncSecretStore();
          final localA = MemoryCloudSyncLocalStore();

          localA.properties[cloudSyncRecommendKey] = jsonEncode(
            <String, Object?>{
              'v': 2,
              'enabled': true,
              'activeStyleId': 'default',
              'seq': 2,
              'at': 1000,
              'styles': <Map<String, Object?>>[
                <String, Object?>{
                  'id': 'default',
                  'name': '综合',
                  'at': 1000,
                  'feedback': <String, Object?>{
                    '55': <String, Object?>{
                      'v': 1,
                      'tags': <String>['纯爱'],
                      'at': 1000,
                    },
                  },
                },
              ],
            },
          );

          final deviceA = makeController(
            secrets: secretsA,
            local: localA,
            clock: clockA,
            server: server,
          );
          await deviceA.load();
          await deviceA.setServerUrl('https://sync.example');
          await deviceA.enableWithRecoveryCode('shared-passphrase-2026');
          await deviceA.syncNow();
          expect(deviceA.error, isNull);
          final cloudRev = server.buckets['recommend']!.rev;
          expect(cloudRev, greaterThan(0));

          // Simulate legacy accidental wipe: bare empty string "" with NO
          // clearedAt tombstone while localRev == remoteRev.
          localA.properties[cloudSyncRecommendKey] = '';
          localA.properties.remove(cloudSyncRecommendTombstonesKey);
          deviceA.noteLocalWrite(const <String>['recommend']);
          clockA.advance(const Duration(minutes: 1));

          // Automatic sync must NOT synthesize cleared:true to overwrite cloud,
          // and recoverMissing must pull the remote recommend bucket back.
          await deviceA.flushAutomatic();
          expect(deviceA.error, isNull);
          expect(server.buckets['recommend']!.rev, cloudRev);
          expect(localA.properties[cloudSyncRecommendKey], contains('"55"'));
          expect(
            localA.properties[cloudSyncRecommendKey],
            contains('"enabled":true'),
          );

          // Same protection under manual syncNow() with whitespace-only string.
          localA.properties[cloudSyncRecommendKey] = '   ';
          localA.properties.remove(cloudSyncRecommendTombstonesKey);
          clockA.advance(const Duration(minutes: 1));
          await deviceA.syncNow();
          expect(deviceA.error, isNull);
          expect(server.buckets['recommend']!.rev, cloudRev);
          expect(localA.properties[cloudSyncRecommendKey], contains('"55"'));

          // Disabled empty shell (e.g. toggling switch off without clearing)
          // must also never synthesize a remote clear over cloud data.
          localA.properties[cloudSyncRecommendKey] = jsonEncode(
            <String, Object?>{'v': 1, 'enabled': false, 'at': 2000},
          );
          clockA.advance(const Duration(minutes: 1));
          await deviceA.syncNow();
          expect(deviceA.error, isNull);
          expect(server.buckets['recommend']!.rev, cloudRev);
          expect(
            jsonDecode(localA.properties[cloudSyncRecommendKey]!)['enabled'],
            isFalse,
          );
        },
      );

      test(
        'bounded tombstones propagate deleted styles, retracted votes, removed tags, and undismissed works while allowing newer re-additions',
        () async {
          await initTempStorage('sol2_tombstones_');
          var now = 10000;
          final store = RecommendStore(
            scopeProvider: () => null,
            legacyOriginScopesProvider: () => const <String>[],
            nowMs: () => now,
          );
          await store.setEnabled(true);
          await store.createStyle('夜间');
          await store.switchStyle('default');
          await store.setFeedback(
            workId: 101,
            vote: TagFeedbackVote.like,
            tags: const <String>['纯爱'],
          );
          await store.saveImportedTags(
            orderedTags: const <String>['奇幻', '日常'],
            excludedTags: const <String>['重口'],
          );

          // Snapshot Device B before deletions.
          final recKey = recommendStorageKeyForScope(null);
          final tombKey = physicalPropertyKeyForLogical(
            portableRecommendTombstonesKey,
            accountScope: null,
          );
          final deviceBProps = <String, String>{
            cloudSyncRecommendKey: await storage.readProperty(recKey),
            cloudSyncRecommendTombstonesKey: await storage.readProperty(
              tombKey,
            ),
            cloudSyncDiscoveryStateKey: jsonEncode(<String, Object?>{
              'v': 1,
              'seen': <int>[1],
              'dismissed': <int>[500, 600],
              'dismissedAt': <String, int>{'500': 10000, '600': 10000},
            }),
          };

          // Device A performs deletions at t = 20000.
          now = 20000;
          await store.deleteStyle('s1');
          await store.setFeedback(
            workId: 101,
            vote: TagFeedbackVote.neutral,
            tags: const <String>['纯爱'],
          );
          await store.saveImportedTags(
            orderedTags: const <String>['奇幻'],
            excludedTags: const <String>[],
          );

          final deviceAProps = <String, String>{
            cloudSyncRecommendKey: await storage.readProperty(recKey),
            cloudSyncRecommendTombstonesKey: await storage.readProperty(
              tombKey,
            ),
            cloudSyncDiscoveryStateKey: jsonEncode(<String, Object?>{
              'v': 1,
              'seen': <int>[1],
              'dismissed': <int>[600],
              'dismissedAt': <String, int>{'600': 10000},
              'undismissed': <String, int>{'500': 20000},
            }),
          };

          final expA = exportCloudSyncBuckets(
            properties: deviceAProps,
            history: const <CloudSyncHistoryRow>[],
            stamps: const CloudSyncStampBook(),
            nowMs: 20000,
          );
          final expB = exportCloudSyncBuckets(
            properties: deviceBProps,
            history: const <CloudSyncHistoryRow>[],
            stamps: const CloudSyncStampBook(),
            nowMs: 10000,
          );

          final mergedRec = mergeCloudSyncBucket(
            'recommend',
            expB.buckets['recommend'],
            expA.buckets['recommend'],
          );
          final mergedDiscover = mergeCloudSyncBucket(
            'discover',
            expB.buckets['discover'],
            expA.buckets['discover'],
          );

          final mergedStyles = (mergedRec.document['styles'] as List)
              .cast<Map>();
          expect(mergedStyles.map((s) => s['id']).toList(), <String>[
            'default',
          ]);
          final mergedDefault = mergedStyles.single;
          expect(mergedDefault['feedback'], isNull);
          final mergedImported = mergedDefault['imported'] as Map;
          expect(mergedImported['ord'], <String>['奇幻']);
          expect(mergedImported.containsKey('exc'), isFalse);
          expect(mergedImported['at'], 20000);

          final mergedState = mergedDiscover.document['state'] as Map;
          expect(mergedState['dismissed'], <int>[600]);
          expect((mergedState['undismissed'] as Map)['500'], 20000);

          // Newer re-addition at t = 30000 beats the t = 20000 tombstone.
          final readdedDiscover = mergeCloudSyncBucket(
            'discover',
            mergedDiscover.document,
            <String, Object?>{
              'v': 1,
              'state': <String, Object?>{
                'v': 1,
                'seen': <int>[1],
                'dismissed': <int>[500, 600],
                'dismissedAt': <String, int>{'500': 30000, '600': 10000},
              },
            },
          );
          expect(
            (readdedDiscover.document['state'] as Map)['dismissed'],
            contains(500),
          );
        },
      );

      test(
        'DiscoveryStateStore.reloadAfterExternalStorageWrite increments changes.value when dismissedOrder changes',
        () async {
          await initTempStorage('sol2_discover_changes_');
          final discoverStore = DiscoveryStateStore(scopeProvider: () => null);
          await discoverStore.load();
          final before = DiscoveryStateStore.changes.value;

          // External write with a new dismissed work increments changes.value.
          final key = discoveryStateStorageKeyForScope(null);
          await storage.writeProperty(
            key,
            jsonEncode(<String, Object?>{
              'v': 1,
              'seen': <int>[1],
              'dismissed': <int>[9001],
            }),
          );
          await discoverStore.reloadAfterExternalStorageWrite();
          expect(DiscoveryStateStore.changes.value, before + 1);
          expect((await discoverStore.load()).dismissedOrder, contains(9001));

          // Reloading again with identical dismissedOrder does not spuriously bump changes.value.
          await discoverStore.reloadAfterExternalStorageWrite();
          expect(DiscoveryStateStore.changes.value, before + 1);
        },
      );
    },
  );

  group('Solution 3: Local backup rule preservation and per-entry style merge', () {
    test(
      'preserves imported and feedback rules across export/restore while stripping folder and skipping only colliding/over-cap styles',
      () async {
        await initTempStorage('sol3_local_backup_');
        const engine = LocalBackupEngine();
        const key = portableRecommendKey;

        // Device A exports a profile with imported rules, feedback, folder snapshot, and 3 styles.
        final deviceA = <String, Object?>{
          'v': 2,
          'enabled': true,
          'activeStyleId': 's2',
          'seq': 4,
          'styles': <Map<String, Object?>>[
            <String, Object?>{
              'id': 'default',
              'name': '综合',
              'imported': <String, Object?>{
                'ord': <String>['纯爱'],
                'exc': <String>['重口'],
                'at': 1000,
              },
              'feedback': <String, Object?>{
                '10': <String, Object?>{
                  'v': 1,
                  'tags': <String>['纯爱'],
                  'at': 1000,
                },
                '20': <String, Object?>{
                  'v': 1,
                  'tags': <String>['backup-older'],
                  'at': 500,
                },
              },
              'folder': <String, Object?>{
                'fid': 1,
                'name': '不应导出',
                'ids': <int>[1, 2],
                'at': 1000,
              },
            },
            <String, Object?>{'id': 's1', 'name': '远端改名'},
            <String, Object?>{'id': 's2', 'name': '重名冲突'},
            <String, Object?>{'id': 's3', 'name': '新增风格'},
          ],
        };
        await storage.writeProperty(key, jsonEncode(deviceA));
        final backupBytes = await engine.exportBackup(
          categories: const <LocalBackupCategory>{
            LocalBackupCategory.recommendStyles,
          },
        );
        expect(utf8.decode(backupBytes), isNot(contains('不应导出')));
        expect(utf8.decode(backupBytes), contains('纯爱'));

        // Device B has:
        // - newer local feedback for work 20 (at: 2000 > 500)
        // - same-ID rename for s1 ('本机名')
        // - different-ID name collision for '重名冲突' (local id 's9')
        final deviceB = <String, Object?>{
          'v': 2,
          'enabled': false,
          'activeStyleId': 's1',
          'seq': 10,
          'styles': <Map<String, Object?>>[
            <String, Object?>{
              'id': 'default',
              'name': '综合',
              'feedback': <String, Object?>{
                '20': <String, Object?>{
                  'v': -1,
                  'tags': <String>['local-newer'],
                  'at': 2000,
                },
              },
            },
            <String, Object?>{'id': 's1', 'name': '本机名'},
            <String, Object?>{'id': 's9', 'name': '重名冲突'},
          ],
        };
        await storage.writeProperty(key, jsonEncode(deviceB));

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
        expect(result.warnings.join('\n'), contains('本机名'));
        expect(result.warnings.join('\n'), contains('重名'));

        final restored =
            jsonDecode(await storage.readProperty(key)) as Map<String, Object?>;
        // s2 was skipped due to name collision, so activeStyleId falls back to local 's1'.
        expect(restored['activeStyleId'], 's1');
        final styles = (restored['styles'] as List).cast<Map>();
        final ids = styles.map((s) => s['id']).toSet();
        expect(ids, <String>{'default', 's1', 's9', 's3'});

        final restoredDefault = styles.firstWhere((s) => s['id'] == 'default');
        final feedback = restoredDefault['feedback'] as Map;
        expect((feedback['10'] as Map)['v'], 1);
        expect((feedback['20'] as Map)['v'], -1);
        expect((feedback['20'] as Map)['at'], 2000);
        expect((restoredDefault['imported'] as Map)['ord'], <String>['纯爱']);
        expect((restoredDefault['imported'] as Map)['exc'], <String>['重口']);

        final restoredS1 = styles.firstWhere((s) => s['id'] == 's1');
        expect(restoredS1['name'], '本机名');
      },
    );
  });
}
