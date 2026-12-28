import 'dart:async';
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
import 'package:wnacg/lab/discover/creator_watch.dart';
import 'package:wnacg/lab/discover/discover_models.dart';
import 'package:wnacg/lab/recommend/discovery_state_codec.dart';
import 'package:wnacg/lab/recommend/discovery_state_store.dart';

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

class _ProgrammableSyncServer extends http.BaseClient {
  final Map<String, _BucketRecord> buckets = <String, _BucketRecord>{};
  final List<String> events = <String>[];
  final List<String> fetchedBuckets = <String>[];
  Future<void> Function(String method, String bucket)? onRequest;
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
    events.add('${request.method}:$name:start');
    if (onRequest != null) {
      await onRequest!(request.method, name);
    }
    if (request.method == 'GET') {
      fetchedBuckets.add(name);
      final existing = buckets[name];
      events.add('GET:$name:end');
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
      final bodyStr = await request.finalize().bytesToString();
      final body = jsonDecode(bodyStr) as Map<String, Object?>;
      final bytes = Uint8List.fromList(
        base64Decode(body['ciphertext'] as String),
      );
      final expectedRev = int.tryParse(request.headers['if-match'] ?? '0') ?? 0;
      final current = buckets[name];
      final currentRev = current?.rev ?? 0;
      if (expectedRev != currentRev) {
        events.add('PUT:$name:409');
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
      events.add('PUT:$name:end');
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

Future<CloudSyncController> _makeEnabledController({
  required _ProgrammableSyncServer server,
  required MemoryCloudSyncLocalStore local,
  required MemoryCloudSyncSecretStore secrets,
  required _TestClock clock,
  required Uint8List dataKey,
  required Uint8List wrappedKey,
  String? Function()? accountScopeProvider,
  String? activeScope,
  bool loggedIn = true,
}) async {
  String secretName(String base) =>
      activeScope == null ? base : '$activeScope.$base';
  await secrets.write(secretName(cloudSyncDataKeyName), base64Encode(dataKey));
  await secrets.write(
    secretName(cloudSyncWrappedKeyName),
    base64Encode(wrappedKey),
  );
  local.properties[cloudSyncDeviceMetaKey] = jsonEncode(<String, Object?>{
    'v': 1,
    'serverUrl': 'https://sync.example',
    'enabled': true,
    'recoveryConfirmed': true,
  });
  final controller = CloudSyncController(
    secrets: secrets,
    local: local,
    clock: clock,
    connectivity: _TestConnectivity(),
    accountScopeProvider: accountScopeProvider,
    loginReader: () async => loggedIn
        ? CloudSyncLogin(
            loggedIn: true,
            nicename: activeScope ?? 'Tester',
            origin: 'https://www.wnacg.com',
            cookie: 'sid=ok',
            accountScope: activeScope,
          )
        : const CloudSyncLogin.signedOut(),
    httpClient: server,
    cryptoWorker: const CloudSyncCryptoWorker.inline(),
    automatic: false,
  );
  await controller.load();
  return controller;
}

String _encodeRecommendWithFolder({
  required String styleId,
  required int folderId,
  required int syncedAtMs,
  required List<int> workIds,
  int updatedAt = 5000,
}) {
  return jsonEncode(<String, Object?>{
    'v': 2,
    'enabled': true,
    'activeStyleId': styleId,
    'seq': 2,
    'styles': <Map<String, Object?>>[
      <String, Object?>{
        'id': styleId,
        'name': 'Style $styleId',
        'at': updatedAt,
        'folder': <String, Object?>{
          'fid': folderId,
          'name': 'Folder $folderId',
          'ids': workIds,
          'miss': 0,
          'fp': 1,
          'mp': 1,
          'lim': 100,
          'whole': true,
          'at': syncedAtMs,
        },
      },
    ],
  });
}

Map<String, Object?>? _extractStyleFolder(String? raw, String styleId) {
  if (raw == null || raw.isEmpty) return null;
  final decoded = jsonDecode(raw) as Map<String, Object?>;
  final styles = decoded['styles'] as List<Object?>? ?? const <Object?>[];
  for (final item in styles) {
    if (item is Map && item['id'] == styleId) {
      final folder = item['folder'];
      if (folder is Map) {
        return Map<String, Object?>.from(folder);
      }
    }
  }
  return null;
}

Map<String, Object?> _decodeBackupProperties(Uint8List bytes) {
  final root = jsonDecode(utf8.decode(bytes)) as Map<String, Object?>;
  final props = root['properties'];
  if (props is Map) {
    return Map<String, Object?>.from(props);
  }
  return <String, Object?>{};
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  group('Solution 1: Shared discovery state codec & LWW merge', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('wnacg_s1_discovery_');
      await storage.initStorage(root: tempDir.path);
    });

    tearDown(() async {
      await storage.closeStorage();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test(
      'export preserves dismissedAt & undismissed and restores via LWW with zero warnings',
      () async {
        final state = DiscoveryPersistentState.empty
            .withSeen(const <int>[10])
            .withDismissed(const <int>[20], atMs: 2000)
            .withDismissed(const <int>[30], atMs: 3000)
            .withoutDismissed(const <int>[20], atMs: 2500);
        await storage.writeProperty(
          portableDiscoveryStateKey,
          jsonEncode(state.toJson()),
        );

        final engine = LocalBackupEngine();
        final warnings = <String>[];
        final bytes = await engine.exportBackup(
          categories: const <LocalBackupCategory>{
            LocalBackupCategory.discoverRules,
          },
          warnings: warnings,
        );
        expect(warnings, isEmpty);

        final exportedProps = _decodeBackupProperties(bytes);
        final exportedRaw = exportedProps[portableDiscoveryStateKey] as String?;
        expect(exportedRaw, isNotNull);
        final exportedMap = jsonDecode(exportedRaw!) as Map<String, Object?>;
        expect(exportedMap['dismissedAt'], <String, Object?>{'30': 3000});
        expect(exportedMap['undismissed'], <String, Object?>{'20': 2500});

        final preview = await engine.previewBackup(bytes);

        // Local device has newer dismiss of 20 (t=2600) and newer undismiss of 30 (t=3500).
        final localState = DiscoveryPersistentState.empty
            .withSeen(const <int>[10, 40])
            .withDismissed(const <int>[20], atMs: 2600)
            .withDismissed(const <int>[30], atMs: 2900)
            .withoutDismissed(const <int>[30], atMs: 3500);
        await storage.writeProperty(
          portableDiscoveryStateKey,
          jsonEncode(localState.toJson()),
        );

        final result = await engine.restoreBackup(
          preview,
          confirmed: true,
          categories: const <LocalBackupCategory>{
            LocalBackupCategory.discoverRules,
          },
        );
        expect(result.propertiesSkipped, 0);
        expect(result.warnings, isEmpty);

        final restoredRaw = await storage.readProperty(
          portableDiscoveryStateKey,
        );
        final restored = jsonDecode(restoredRaw) as Map<String, Object?>;
        expect(restored['seen'], containsAll(<int>[10, 40]));
        expect(restored['dismissed'], <int>[
          20,
        ]); // local 2600 > backup 2500; 30 unhid at 3500 > 3000
      },
    );

    test(
      'restoring legacy 3-key backup onto stamped local state preserves local timestamps and newer unhides',
      () async {
        final legacyJson = jsonEncode(<String, Object?>{
          'v': 1,
          'seen': <int>[10, 50],
          'dismissed': <int>[20, 60],
        });
        await storage.writeProperty(portableDiscoveryStateKey, legacyJson);
        final engine = LocalBackupEngine();
        final bytes = await engine.exportBackup(
          categories: const <LocalBackupCategory>{
            LocalBackupCategory.discoverRules,
          },
        );
        final preview = await engine.previewBackup(bytes);

        // Local state already unhid 20 at t=5000 and dismissed 60 at t=4000.
        final localState = DiscoveryPersistentState.empty
            .withDismissed(const <int>[20], atMs: 1000)
            .withoutDismissed(const <int>[20], atMs: 5000)
            .withDismissed(const <int>[60], atMs: 4000);
        await storage.writeProperty(
          portableDiscoveryStateKey,
          jsonEncode(localState.toJson()),
        );

        final result = await engine.restoreBackup(
          preview,
          confirmed: true,
          categories: const <LocalBackupCategory>{
            LocalBackupCategory.discoverRules,
          },
        );
        expect(result.propertiesSkipped, 0);
        expect(result.warnings, isEmpty);

        final restoredRaw = await storage.readProperty(
          portableDiscoveryStateKey,
        );
        final restored = jsonDecode(restoredRaw) as Map<String, Object?>;
        // Legacy dismissed [20] has stamp 1, which loses to local undismissed 5000.
        expect(restored['dismissed'], <int>[60]);
        expect((restored['undismissed'] as Map<String, Object?>)['20'], 5000);
        expect((restored['dismissedAt'] as Map<String, Object?>)['60'], 4000);
        expect(restored['seen'], containsAll(<int>[10, 50]));
      },
    );

    test(
      'exporting corrupt lab_discovery_state_v1 skips it and records explicit warning',
      () async {
        await storage.writeProperty(
          portableDiscoveryStateKey,
          jsonEncode(<String, Object?>{
            'v': 1,
            'seen': 'not-a-map',
            'unknownKey': true,
          }),
        );
        final engine = LocalBackupEngine();
        final warnings = <String>[];
        final bytes = await engine.exportBackup(
          categories: const <LocalBackupCategory>{
            LocalBackupCategory.discoverRules,
          },
          warnings: warnings,
        );
        final exportedProps = _decodeBackupProperties(bytes);
        expect(exportedProps.containsKey(portableDiscoveryStateKey), isFalse);
        expect(warnings, isNotEmpty);
        expect(
          warnings.any((w) => w.contains(portableDiscoveryStateKey)),
          isTrue,
        );
      },
    );

    test(
      'mergeDiscoveryStateMaps matches Cloud Sync discover bucket merge identically',
      () {
        final localMap = <String, Object?>{
          'v': 1,
          'seen': <int>[1, 2],
          'dismissed': <int>[10, 20, 30],
          'dismissedAt': <String, Object?>{'10': 1000, '20': 2000, '30': 3000},
          'undismissed': <String, Object?>{'40': 4000},
        };
        final remoteMap = <String, Object?>{
          'v': 1,
          'seen': <int>[2, 3],
          'dismissed': <int>[20, 40],
          'dismissedAt': <String, Object?>{'20': 2000, '40': 4000},
          'undismissed': <String, Object?>{'10': 1500, '30': 3000},
        };

        final direct = mergeDiscoveryStateMaps(localMap, remoteMap);
        final cloudMerged = mergeCloudSyncBucket(
          'discover',
          <String, Object?>{'v': 1, 'state': localMap},
          <String, Object?>{'v': 1, 'state': remoteMap},
        );
        expect(cloudMerged.document['state'], direct);
        // Tie semantics: undismissed >= dismissed wins (30 at 3000, 40 at 4000).
        expect(direct['dismissed'], <int>[20]);
      },
    );
  });

  group('Solution 2: Tombstones for Discover rules & Creator Watch', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('wnacg_s2_tombstones_');
      await storage.initStorage(root: tempDir.path);
    });

    tearDown(() async {
      await storage.closeStorage();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test(
      'DiscoverRuleSet persists and reloads deletedAt tombstones even when all active rules are removed',
      () {
        const rule = DiscoverRule(
          id: 'rule_1',
          kind: DiscoverRuleKind.exclude,
          keyword: 'ntr',
          target: DiscoverRuleTarget.tag,
          updatedAt: 1000,
        );
        final added = DiscoverRuleSet.empty.withAdded(rule, atMs: 1000);
        expect(added.rules.single.updatedAt, 1000);

        final removed = added.withRemoved('rule_1', atMs: 2000);
        expect(removed.rules, isEmpty);
        expect(removed.deletedAt, <String, int>{'rule_1': 2000});

        final encoded = removed.encodeJson();
        expect(encoded, isNotEmpty);
        final reloaded = DiscoverRuleSet.parseJsonStrict(encoded);
        expect(reloaded.rules, isEmpty);
        expect(reloaded.deletedAt, <String, int>{'rule_1': 2000});
      },
    );

    test(
      'CreatorWatchRepository persists and reloads deletedAuthors tombstones under v: 1',
      () async {
        final store = <String, String>{};
        final repo = CreatorWatchRepository(
          read: (k) async => store[k] ?? '',
          write: (k, v) async => store[k] = v,
          scopeProvider: () => null,
        );
        final added = CreatorWatchState().withAuthor(
          WatchedArtist(name: 'Alice', updatedAt: 1000),
          atMs: 1000,
        );
        expect(added.authors.length, 1);
        expect(added.authors.single.updatedAt, 1000);

        final removed = added.withoutAuthor('Alice', atMs: 2000);
        expect(removed.authors, isEmpty);
        expect(removed.deletedAuthors, <String, int>{'alice': 2000});
        await repo.save(removed);

        final repo2 = CreatorWatchRepository(
          read: (k) async => store[k] ?? '',
          write: (k, v) async => store[k] = v,
          scopeProvider: () => null,
        );
        final reloaded = await repo2.load();
        expect(reloaded.authors, isEmpty);
        expect(reloaded.deletedAuthors, <String, int>{'alice': 2000});
      },
    );

    test(
      'Cloud Sync mergeDiscover drops deleted rules and allows newer re-additions',
      () {
        final localDoc = <String, Object?>{
          'v': 1,
          'rules': <String, Object?>{
            'updates': <String, Object?>{
              'v': 1,
              'rules': <Object?>[
                <String, Object?>{
                  'id': 'r_readded',
                  'kind': 'exclude',
                  'keyword': 'foo',
                  'target': 'tag',
                  'updatedAt': 3000,
                },
                <String, Object?>{
                  'id': 'r_edited',
                  'kind': 'subscribe',
                  'keyword': 'bar',
                  'note': 'Edited Newer',
                  'target': 'title',
                  'updatedAt': 2500,
                },
              ],
              'deletedAt': <String, Object?>{'r_deleted': 2000},
            },
          },
        };
        final remoteDoc = <String, Object?>{
          'v': 1,
          'rules': <String, Object?>{
            'updates': <String, Object?>{
              'v': 1,
              'rules': <Object?>[
                <String, Object?>{
                  'id': 'r_deleted',
                  'kind': 'exclude',
                  'keyword': 'old',
                  'target': 'tag',
                  'updatedAt': 1500,
                },
                <String, Object?>{
                  'id': 'r_edited',
                  'kind': 'exclude',
                  'keyword': 'bar',
                  'note': 'Edited Older',
                  'target': 'title',
                  'updatedAt': 1200,
                },
              ],
              'deletedAt': <String, Object?>{'r_readded': 2000},
            },
          },
        };

        final merged = mergeCloudSyncBucket('discover', localDoc, remoteDoc);
        final mergedRules = merged.document['rules'] as Map<String, Object?>;
        final updates = mergedRules['updates'] as Map<String, Object?>;
        final rules = (updates['rules'] as List<Object?>)
            .cast<Map<String, Object?>>();
        final byId = <String, Map<String, Object?>>{
          for (final r in rules) r['id'] as String: r,
        };
        expect(byId.containsKey('r_deleted'), isFalse);
        expect(byId.containsKey('r_readded'), isTrue);
        expect(byId['r_edited']?['note'], 'Edited Newer');
        final deletedAt = updates['deletedAt'] as Map<String, Object?>;
        expect(deletedAt['r_deleted'], 2000);
        expect(deletedAt.containsKey('r_readded'), isFalse);
      },
    );

    test(
      'Cloud Sync mergeCreators drops deleted authors and their hits, and allows newer re-follows',
      () {
        final localDoc = <String, Object?>{
          'v': 1,
          'creators': <String, Object?>{
            'v': 1,
            'authors': <Object?>[
              <String, Object?>{
                'name': 'Bob',
                'addedAt': 3000,
                'updatedAt': 3000,
              },
            ],
            'hits': <Object?>[],
            'deletedAuthors': <String, Object?>{'alice': 2000},
          },
        };
        final remoteDoc = <String, Object?>{
          'v': 1,
          'creators': <String, Object?>{
            'v': 1,
            'authors': <Object?>[
              <String, Object?>{
                'name': 'Alice',
                'addedAt': 1000,
                'updatedAt': 1500,
              },
            ],
            'hits': <Object?>[
              <String, Object?>{
                'authorKey': 'alice',
                'comicId': 999,
                'title': 'Alice Work',
                'seen': false,
                'foundAt': 1600,
              },
            ],
            'deletedAuthors': <String, Object?>{'bob': 2000},
          },
        };

        final merged = mergeCloudSyncBucket('discover', localDoc, remoteDoc);
        final creators = merged.document['creators'] as Map<String, Object?>;
        final authors = (creators['authors'] as List<Object?>)
            .cast<Map<String, Object?>>();
        final hits = (creators['hits'] as List<Object?>)
            .cast<Map<String, Object?>>();
        expect(authors.map((a) => a['name']).toList(), <String>['Bob']);
        expect(hits, isEmpty);
        final deletedAuthors =
            creators['deletedAuthors'] as Map<String, Object?>;
        expect(deletedAuthors['alice'], 2000);
        expect(deletedAuthors.containsKey('bob'), isFalse);
      },
    );

    test(
      'cloudSyncBucketIsEmpty(discover) returns false when only rule or creator tombstones exist',
      () {
        final ruleTombstoneOnly = <String, Object?>{
          'v': 1,
          'rules': <String, Object?>{
            'updates': <String, Object?>{
              'v': 1,
              'rules': <Object?>[],
              'deletedAt': <String, Object?>{'r1': 2000},
            },
          },
        };
        expect(cloudSyncBucketIsEmpty('discover', ruleTombstoneOnly), isFalse);

        final creatorTombstoneOnly = <String, Object?>{
          'v': 1,
          'creators': <String, Object?>{
            'v': 1,
            'authors': <Object?>[],
            'hits': <Object?>[],
            'deletedAuthors': <String, Object?>{'alice': 2000},
          },
        };
        expect(
          cloudSyncBucketIsEmpty('discover', creatorTombstoneOnly),
          isFalse,
        );
      },
    );

    test(
      'Local Backup export and restore accept tombstoned Discover rules and Creator Watch',
      () async {
        final ruleSet = DiscoverRuleSet.empty
            .withAdded(
              const DiscoverRule(
                id: 'r1',
                kind: DiscoverRuleKind.exclude,
                keyword: 'foo',
                target: DiscoverRuleTarget.tag,
              ),
              atMs: 1000,
            )
            .withRemoved('r1', atMs: 2000);
        final watchState = CreatorWatchState()
            .withAuthor(WatchedArtist(name: 'Alice'), atMs: 1000)
            .withoutAuthor('Alice', atMs: 2000);

        await storage.writeProperty(
          portableDiscoverUpdatesKey,
          ruleSet.encodeJson(),
        );
        final repo = CreatorWatchRepository(
          read: (k) => storage.readProperty(k),
          write: (k, v) => storage.writeProperty(k, v),
          scopeProvider: () => null,
        );
        await repo.save(watchState);

        final engine = LocalBackupEngine();
        final warnings = <String>[];
        final bytes = await engine.exportBackup(
          categories: const <LocalBackupCategory>{
            LocalBackupCategory.discoverRules,
          },
          warnings: warnings,
        );
        expect(warnings, isEmpty);

        final exportedProps = _decodeBackupProperties(bytes);
        expect(exportedProps.containsKey(portableDiscoverUpdatesKey), isTrue);
        expect(exportedProps.containsKey(portableCreatorWatchKey), isTrue);

        final preview = await engine.previewBackup(bytes);
        final result = await engine.restoreBackup(
          preview,
          confirmed: true,
          categories: const <LocalBackupCategory>{
            LocalBackupCategory.discoverRules,
          },
        );
        expect(result.propertiesSkipped, 0);
        expect(result.warnings, isEmpty);
      },
    );
  });

  group('Solution 3: Coupled recommend & recommend_folder coordination', () {
    test(
      'pushing both recommend and recommend_folder completes recommend_folder PUT before starting recommend PUT',
      () async {
        final server = _ProgrammableSyncServer();
        final local = MemoryCloudSyncLocalStore();
        final secrets = MemoryCloudSyncSecretStore();
        final clock = _TestClock();
        final dataKey = Uint8List.fromList(
          List<int>.generate(32, (i) => i + 1),
        );
        final wrappedKey = Uint8List.fromList(
          List<int>.generate(16, (i) => i + 10),
        );

        local.properties[portableRecommendKey] = _encodeRecommendWithFolder(
          styleId: 's1',
          folderId: 42,
          syncedAtMs: 5000,
          workIds: const <int>[101, 102, 103],
        );

        final controller = await _makeEnabledController(
          server: server,
          local: local,
          secrets: secrets,
          clock: clock,
          dataKey: dataKey,
          wrappedKey: wrappedKey,
        );

        await controller.syncNow();
        expect(controller.error, isNull);

        final folderEnd = server.events.indexOf('PUT:recommend_folder:end');
        final recommendStart = server.events.indexOf('PUT:recommend:start');
        expect(folderEnd, greaterThanOrEqualTo(0));
        expect(recommendStart, greaterThan(folderEnd));
      },
    );

    test(
      'recommend arriving ahead of recommend_folder never writes empty ids, holds rev, and hydrates once folder arrives',
      () async {
        final server = _ProgrammableSyncServer();
        final clock = _TestClock();
        final dataKey = Uint8List.fromList(
          List<int>.generate(32, (i) => i + 2),
        );
        final wrappedKey = Uint8List.fromList(
          List<int>.generate(16, (i) => i + 20),
        );
        const worker = CloudSyncCryptoWorker.inline();

        // Seed Device B with local folder v1 (fid=42, at=5000, ids=[101, 102]).
        final localB = MemoryCloudSyncLocalStore();
        localB.properties[portableRecommendKey] = _encodeRecommendWithFolder(
          styleId: 's1',
          folderId: 42,
          syncedAtMs: 5000,
          workIds: const <int>[101, 102],
          updatedAt: 5000,
        );
        final secretsB = MemoryCloudSyncSecretStore();
        final controllerB = await _makeEnabledController(
          server: server,
          local: localB,
          secrets: secretsB,
          clock: clock,
          dataKey: dataKey,
          wrappedKey: wrappedKey,
        );
        await controllerB.syncNow();
        expect(controllerB.error, isNull);

        // Server now has ONLY updated `recommend` to point to (fid=99, at=9000),
        // while `recommend_folder` still has old (fid=42, at=5000).
        final newRecommendProp = _encodeRecommendWithFolder(
          styleId: 's1',
          folderId: 99,
          syncedAtMs: 9000,
          workIds: const <int>[201, 202, 203],
          updatedAt: 9000,
        );
        final newExported = exportCloudSyncBuckets(
          properties: <String, String>{portableRecommendKey: newRecommendProp},
          history: const <CloudSyncHistoryRow>[],
          stamps: const CloudSyncStampBook(),
          nowMs: 9000,
          bucketNames: const <String>{'recommend', 'recommend_folder'},
        );
        final sealedNewRecommend = (await worker.sealDocuments(
          documents: <CloudSyncSealDocumentInput>[
            CloudSyncSealDocumentInput(
              bucket: 'recommend',
              document: newExported.buckets['recommend']!,
            ),
          ],
          dataKey: dataKey,
          wrappedKey: wrappedKey,
        ))['recommend']!;
        server.buckets['recommend'] = _BucketRecord(
          (server.buckets['recommend']?.rev ?? 0) + 1,
          sealedNewRecommend.ciphertext!,
          9000,
        );

        // Pull on Device B: unmatched pair -> MUST preserve previous local folder [101, 102]
        // (never write ids: []) and hold back rev so next pull retries.
        await controllerB.syncNow();
        final afterMismatch = _extractStyleFolder(
          localB.properties[portableRecommendKey],
          's1',
        );
        expect(afterMismatch?['fid'], 42);
        expect(afterMismatch?['ids'], <int>[101, 102]);

        // Now server receives the matching `recommend_folder` (fid=99, at=9000, ids=[201, 202, 203]).
        final sealedNewFolder = (await worker.sealDocuments(
          documents: <CloudSyncSealDocumentInput>[
            CloudSyncSealDocumentInput(
              bucket: 'recommend_folder',
              document: newExported.buckets['recommend_folder']!,
            ),
          ],
          dataKey: dataKey,
          wrappedKey: wrappedKey,
        ))['recommend_folder']!;
        server.buckets['recommend_folder'] = _BucketRecord(
          (server.buckets['recommend_folder']?.rev ?? 0) + 1,
          sealedNewFolder.ciphertext!,
          9500,
        );

        // Next sync on Device B pulls both and hydrates [201, 202, 203].
        await controllerB.syncNow();
        final afterMatched = _extractStyleFolder(
          localB.properties[portableRecommendKey],
          's1',
        );
        expect(afterMatched?['fid'], 99);
        expect(afterMatched?['ids'], <int>[201, 202, 203]);
      },
    );

    test(
      'flushAutomatic after noteLocalWrite({recommend}) fetches recommend_folder alongside recommend and retains folder IDs',
      () async {
        final server = _ProgrammableSyncServer();
        final clock = _TestClock();
        final dataKey = Uint8List.fromList(
          List<int>.generate(32, (i) => i + 3),
        );
        final wrappedKey = Uint8List.fromList(
          List<int>.generate(16, (i) => i + 30),
        );

        final local = MemoryCloudSyncLocalStore();
        local.properties[portableRecommendKey] = _encodeRecommendWithFolder(
          styleId: 's1',
          folderId: 7,
          syncedAtMs: 5000,
          workIds: const <int>[11, 22, 33],
        );
        final secrets = MemoryCloudSyncSecretStore();
        final controller = await _makeEnabledController(
          server: server,
          local: local,
          secrets: secrets,
          clock: clock,
          dataKey: dataKey,
          wrappedKey: wrappedKey,
        );
        await controller.syncNow();
        server.fetchedBuckets.clear();

        // Simulate recommendFeedbackChanged -> noteLocalWrite({'recommend'}).
        controller.noteLocalWrite(const <String>['recommend']);
        clock.advance(const Duration(minutes: 2));
        await controller.flushAutomatic();

        expect(server.fetchedBuckets, contains('recommend'));
        expect(server.fetchedBuckets, contains('recommend_folder'));
        final afterFlush = _extractStyleFolder(
          local.properties[portableRecommendKey],
          's1',
        );
        expect(afterFlush?['ids'], <int>[11, 22, 33]);
      },
    );
  });

  group('Solution 4: Session epoch & captured account scope isolation', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('wnacg_s4_scope_');
      await storage.initStorage(root: tempDir.path);
    });

    tearDown(() async {
      await storage.closeStorage();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test(
      'switching from Account A to Account B mid-syncNow leaves Account B storage and UI state untouched',
      () async {
        String? activeScope = 'account_a';
        final server = _ProgrammableSyncServer();
        final clock = _TestClock();
        final dataKeyA = Uint8List.fromList(
          List<int>.generate(32, (i) => i + 4),
        );
        final wrappedKeyA = Uint8List.fromList(
          List<int>.generate(16, (i) => i + 40),
        );
        final secrets = MemoryCloudSyncSecretStore();
        final local = StorageCloudSyncLocalStore(
          scopeProvider: () => activeScope,
        );

        await secrets.write(
          'account_a.$cloudSyncDataKeyName',
          base64Encode(dataKeyA),
        );
        await secrets.write(
          'account_a.$cloudSyncWrappedKeyName',
          base64Encode(wrappedKeyA),
        );
        await storage.writeProperty(
          cloudSyncPhysicalPropertyKeyForLogical(
            cloudSyncDeviceMetaKey,
            accountScope: 'account_a',
          ),
          jsonEncode(<String, Object?>{
            'v': 1,
            'serverUrl': 'https://sync-a.example',
            'enabled': true,
            'recoveryConfirmed': true,
          }),
        );
        await storage.writeProperty(
          cloudSyncPhysicalPropertyKeyForLogical(
            portableRecommendKey,
            accountScope: 'account_a',
          ),
          _encodeRecommendWithFolder(
            styleId: 'style_a',
            folderId: 1,
            syncedAtMs: 5000,
            workIds: const <int>[10, 20],
          ),
        );

        // Pre-seed Account B's isolated state.
        final accountBRecommendKey = cloudSyncPhysicalPropertyKeyForLogical(
          portableRecommendKey,
          accountScope: 'account_b',
        );
        final accountBMetaKey = cloudSyncPhysicalPropertyKeyForLogical(
          cloudSyncDeviceMetaKey,
          accountScope: 'account_b',
        );
        await storage.writeProperty(accountBRecommendKey, 'account_b_original');

        final controller = CloudSyncController(
          secrets: secrets,
          local: local,
          clock: clock,
          connectivity: _TestConnectivity(),
          accountScopeProvider: () => activeScope,
          loginReader: () async => CloudSyncLogin(
            loggedIn: true,
            nicename: activeScope ?? 'guest',
            origin: 'https://www.wnacg.com',
            cookie: 'sid=ok',
            accountScope: activeScope,
          ),
          httpClient: server,
          cryptoWorker: const CloudSyncCryptoWorker.inline(),
          automatic: false,
        );
        await controller.load();

        final inFlightGate = Completer<void>();
        final releaseGate = Completer<void>();
        server.onRequest = (method, bucket) async {
          if (!inFlightGate.isCompleted) {
            inFlightGate.complete();
            await releaseGate.future;
          }
        };

        final syncFuture = controller.syncNow();
        await inFlightGate.future;

        // Switch to Account B while Account A's syncNow is suspended in flight.
        activeScope = 'account_b';
        await controller.handleAccountSessionChanged(
          previousScope: 'account_a',
          nextScope: 'account_b',
        );
        expect(controller.busy, isFalse);
        expect(controller.enabled, isFalse);
        expect(controller.serverUrl, isEmpty);

        // Release Account A's network call and let syncNow finish.
        releaseGate.complete();
        await syncFuture;

        // Account B's storage and controller UI state MUST remain untouched.
        expect(
          await storage.readProperty(accountBRecommendKey),
          'account_b_original',
        );
        expect(await storage.readProperty(accountBMetaKey), isEmpty);
        expect(controller.busy, isFalse);
        expect(controller.message, isNull);
        expect(controller.error, isNull);
        expect(controller.enabled, isFalse);
      },
    );

    test(
      'logging out to guest mid-restoreFromCloud leaves guest storage and UI state untouched',
      () async {
        String? activeScope = 'account_a';
        var loggedIn = true;
        final server = _ProgrammableSyncServer();
        final clock = _TestClock();
        final dataKeyA = Uint8List.fromList(
          List<int>.generate(32, (i) => i + 5),
        );
        final wrappedKeyA = Uint8List.fromList(
          List<int>.generate(16, (i) => i + 50),
        );
        const worker = CloudSyncCryptoWorker.inline();
        final secrets = MemoryCloudSyncSecretStore();
        final local = StorageCloudSyncLocalStore(
          scopeProvider: () => activeScope,
        );

        // Put Account A's recommend data on the server.
        final remoteExport = exportCloudSyncBuckets(
          properties: <String, String>{
            portableRecommendKey: _encodeRecommendWithFolder(
              styleId: 'remote_a',
              folderId: 5,
              syncedAtMs: 8000,
              workIds: const <int>[501, 502],
            ),
          },
          history: const <CloudSyncHistoryRow>[],
          stamps: const CloudSyncStampBook(),
          nowMs: 8000,
          bucketNames: const <String>{'recommend', 'recommend_folder'},
        );
        final sealed = await worker.sealDocuments(
          documents: <CloudSyncSealDocumentInput>[
            CloudSyncSealDocumentInput(
              bucket: 'recommend',
              document: remoteExport.buckets['recommend']!,
            ),
            CloudSyncSealDocumentInput(
              bucket: 'recommend_folder',
              document: remoteExport.buckets['recommend_folder']!,
            ),
          ],
          dataKey: dataKeyA,
          wrappedKey: wrappedKeyA,
        );
        server.buckets['recommend'] = _BucketRecord(
          1,
          sealed['recommend']!.ciphertext!,
          8000,
        );
        server.buckets['recommend_folder'] = _BucketRecord(
          1,
          sealed['recommend_folder']!.ciphertext!,
          8000,
        );

        await secrets.write(
          'account_a.$cloudSyncDataKeyName',
          base64Encode(dataKeyA),
        );
        await secrets.write(
          'account_a.$cloudSyncWrappedKeyName',
          base64Encode(wrappedKeyA),
        );
        await storage.writeProperty(
          cloudSyncPhysicalPropertyKeyForLogical(
            cloudSyncDeviceMetaKey,
            accountScope: 'account_a',
          ),
          jsonEncode(<String, Object?>{
            'v': 1,
            'serverUrl': 'https://sync-a.example',
            'enabled': true,
            'recoveryConfirmed': true,
          }),
        );

        final controller = CloudSyncController(
          secrets: secrets,
          local: local,
          clock: clock,
          connectivity: _TestConnectivity(),
          accountScopeProvider: () => activeScope,
          loginReader: () async => loggedIn
              ? CloudSyncLogin(
                  loggedIn: true,
                  nicename: 'userA',
                  origin: 'https://www.wnacg.com',
                  cookie: 'sid=ok',
                  accountScope: activeScope,
                )
              : const CloudSyncLogin.signedOut(),
          httpClient: server,
          cryptoWorker: const CloudSyncCryptoWorker.inline(),
          automatic: false,
        );
        await controller.load();

        final inFlightGate = Completer<void>();
        final releaseGate = Completer<void>();
        server.onRequest = (method, bucket) async {
          if (!inFlightGate.isCompleted) {
            inFlightGate.complete();
            await releaseGate.future;
          }
        };

        final restoreFuture = controller.restoreFromCloud();
        await inFlightGate.future;

        // Logout to guest mid-restore.
        activeScope = null;
        loggedIn = false;
        await controller.handleAccountSessionChanged(
          previousScope: 'account_a',
          nextScope: null,
        );

        releaseGate.complete();
        await restoreFuture;

        // Guest recommend & device meta must remain clean.
        expect(await storage.readProperty(portableRecommendKey), isEmpty);
        expect(await storage.readProperty(cloudSyncDeviceMetaKey), isEmpty);
        expect(controller.busy, isFalse);
        expect(controller.message, isNull);
        expect(controller.error, isNull);
        expect(controller.loggedIn, isFalse);
      },
    );

    test(
      'StorageCloudSyncLocalStore and MemoryCloudSyncLocalStore abort writes on expectedAccountScope mismatch',
      () async {
        String? activeScope = 'account_b';
        final storageStore = StorageCloudSyncLocalStore(
          scopeProvider: () => activeScope,
        );
        await storageStore.writeProperties(<String, String>{
          'appearance.simple_mode': 'true',
        }, expectedAccountScope: 'account_a');
        expect(await storage.readProperty('appearance.simple_mode'), isEmpty);

        await storageStore.writeHistory(const <CloudSyncHistoryRow>[
          CloudSyncHistoryRow(id: 777, title: 'Leak', page: 1, at: 1000),
        ], expectedAccountScope: 'account_a');
        final rows = await storage.db.query('view_log');
        expect(rows, isEmpty);

        final memStore = MemoryCloudSyncLocalStore(
          scopeProvider: () => activeScope,
        );
        await memStore.writeProperties(<String, String>{
          'appearance.simple_mode': 'true',
        }, expectedAccountScope: 'account_a');
        expect(memStore.properties, isEmpty);
      },
    );
  });
}
