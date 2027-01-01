import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:wnacg/backend/cloud_sync/cloud_sync_buckets.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_controller.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_crypto.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_crypto_worker.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_envelope.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_model.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_scheduler.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_store.dart';
import 'package:wnacg/backend/storage.dart' as storage;
import 'package:wnacg/screens/cloud_sync_screen.dart';

import 'support/cloud_sync_fakes.dart';

class _RegressionClock implements CloudSyncClock {
  DateTime _now = DateTime.fromMillisecondsSinceEpoch(1760000000000);

  @override
  DateTime now() => _now;

  void advance(Duration delta) => _now = _now.add(delta);
}

class _RegressionConnectivity implements CloudSyncConnectivity {
  @override
  bool get onWifi => true;

  @override
  bool get lowBattery => false;
}

class _StoredBucket {
  _StoredBucket(this.rev, this.ciphertext, this.sha256, this.updatedAt);

  int rev;
  Uint8List ciphertext;
  String sha256;
  int updatedAt;
}

class _RegressionSyncServer extends http.BaseClient {
  final Map<String, _StoredBucket> blobs = <String, _StoredBucket>{};
  final Map<String, String> pairBlobs = <String, String>{};
  int _nextPairCode = 654321;
  final Set<String> failWithClientException = <String>{};
  final Set<String> failPutWithClientException = <String>{};
  final String token = 'regression-token-123';
  int getCount = 0;
  int putCount = 0;
  final Map<String, int> getCountsByBucket = <String, int>{};
  int inFlightPuts = 0;
  int maxConcurrentPuts = 0;
  Duration? putDelay;
  final Map<String, int> injectConflictOnceForPut = <String, int>{};
  int _tick = 1760000000000;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final path = request.url.path;
    if (request.method == 'POST' && path == '/v1/session') {
      return _json(200, <String, Object?>{
        'token': token,
        'sync_user_id': 'user-1',
        'nicename': 'TestUser',
      });
    }
    if (request.method == 'DELETE' && path == '/v1/session') {
      return http.StreamedResponse(const Stream<List<int>>.empty(), 204);
    }
    if (request.method == 'POST' && path == '/v1/pair') {
      final bytes = await request.finalize().toBytes();
      final body = jsonDecode(utf8.decode(bytes)) as Map<String, Object?>;
      final action = body['action'] as String?;
      if (action == 'create') {
        final code = (_nextPairCode++).toString().padLeft(6, '0');
        return _json(200, <String, Object?>{'code': code});
      }
      if (action == 'offer') {
        pairBlobs[body['code']! as String] = body['blob']! as String;
        return _json(200, const <String, Object?>{'ok': true});
      }
      if (action == 'redeem') {
        final code = body['code']! as String;
        final blob = pairBlobs.remove(code);
        if (blob == null) {
          return _json(404, const <String, Object?>{'error': 'not_found'});
        }
        return _json(200, <String, Object?>{'blob': blob});
      }
    }
    if (path.startsWith('/v1/buckets/')) {
      final name = path.substring('/v1/buckets/'.length);
      if (failWithClientException.contains(name)) {
        throw http.ClientException(
          'Connection closed while receiving data',
          request.url,
        );
      }
      if (request.method == 'GET') {
        getCount++;
        getCountsByBucket[name] = (getCountsByBucket[name] ?? 0) + 1;
        final blob = blobs[name];
        if (blob == null) {
          return _json(404, const <String, Object?>{'error': 'not_found'});
        }
        return _json(200, <String, Object?>{
          'rev': blob.rev,
          'ciphertext': base64Encode(blob.ciphertext),
          'sha256': blob.sha256,
          'updated_at': blob.updatedAt,
        });
      }
      if (request.method == 'PUT') {
        if (failPutWithClientException.contains(name)) {
          throw http.ClientException(
            'Connection closed during PUT',
            request.url,
          );
        }
        putCount++;
        inFlightPuts++;
        if (inFlightPuts > maxConcurrentPuts) {
          maxConcurrentPuts = inFlightPuts;
        }
        try {
          if (putDelay != null) {
            await Future<void>.delayed(putDelay!);
          }
          final bytes = await request.finalize().toBytes();
          final body = jsonDecode(utf8.decode(bytes)) as Map<String, Object?>;
          final ifMatch = int.tryParse(request.headers['if-match'] ?? '') ?? -1;
          final cipher = base64Decode(body['ciphertext']! as String);
          final digest = sha256.convert(cipher).toString();
          final existing = blobs[name];
          final injectedConflicts = injectConflictOnceForPut[name] ?? 0;
          if (injectedConflicts > 0 && existing != null) {
            injectConflictOnceForPut[name] = injectedConflicts - 1;
            existing.rev += 1;
            return _json(409, <String, Object?>{
              'rev': existing.rev,
              'ciphertext': base64Encode(existing.ciphertext),
              'sha256': existing.sha256,
              'updated_at': existing.updatedAt,
            });
          }
          final currentRev = existing?.rev ?? 0;
          if (ifMatch != currentRev) {
            if (existing == null) {
              return _json(412, const <String, Object?>{'error': 'missing'});
            }
            return _json(409, <String, Object?>{
              'rev': existing.rev,
              'ciphertext': base64Encode(existing.ciphertext),
              'sha256': existing.sha256,
              'updated_at': existing.updatedAt,
            });
          }
          _tick += 1000;
          final saved = _StoredBucket(currentRev + 1, cipher, digest, _tick);
          blobs[name] = saved;
          return _json(200, <String, Object?>{
            'rev': saved.rev,
            'sha256': saved.sha256,
            'updated_at': saved.updatedAt,
          });
        } finally {
          inFlightPuts--;
        }
      }
    }
    return _json(404, const <String, Object?>{'error': 'not_found'});
  }

  http.StreamedResponse _json(int status, Map<String, Object?> body) {
    return http.StreamedResponse(
      Stream<List<int>>.value(utf8.encode(jsonEncode(body))),
      status,
      headers: const <String, String>{'content-type': 'application/json'},
    );
  }
}

void main() {
  group('P0 #1 compress-then-encrypt envelope', () {
    test(
      'compresses large history and lists payloads >= 3x smaller and round-trips legacy flags=0',
      () {
        final key = generateDataKey();
        final wrapped = wrapDataKeyForPassphrase(
          dataKey: key,
          passphrase: 'my-remembered-passphrase-2026',
        );
        final historyItems = <Map<String, Object?>>[
          for (var i = 0; i < 1000; i++)
            <String, Object?>{
              'id': 100000 + i,
              'title': '测试漫画标题第 $i 卷 [汉化组] 长标题重复字段填充',
              'page': i % 30,
              'at': 1760000000000 + i * 1000,
            },
        ];
        final historyPlain = utf8.encode(
          jsonEncode(<String, Object?>{'v': 1, 'items': historyItems}),
        );
        final sealedHistory = sealCloudSyncEnvelope(
          bucket: 'history',
          plaintext: historyPlain,
          dataKey: key,
          wrappedKey: wrapped,
        );
        expect(sealedHistory.length, lessThan(historyPlain.length ~/ 3));
        final openedHistory = openCloudSyncEnvelope(
          bucket: 'history',
          gzipped: sealedHistory,
          dataKey: key,
        );
        expect(openedHistory.plaintext, historyPlain);
        expect(openedHistory.wrappedKey, wrapped);

        final listItems = <Map<String, Object?>>[
          for (var i = 0; i < 320; i++)
            <String, Object?>{
              'id': 'list_$i',
              'name': '我的清单 $i',
              'works': <int>[for (var j = 0; j < 10; j++) i * 100 + j],
            },
        ];
        final listsPlain = utf8.encode(
          jsonEncode(<String, Object?>{'v': 1, 'lists': listItems}),
        );
        final sealedLists = sealCloudSyncEnvelope(
          bucket: 'lists',
          plaintext: listsPlain,
          dataKey: key,
          wrappedKey: wrapped,
        );
        expect(sealedLists.length, lessThan(listsPlain.length ~/ 3));
        final openedLists = openCloudSyncEnvelope(
          bucket: 'lists',
          gzipped: sealedLists,
          dataKey: key,
        );
        expect(openedLists.plaintext, listsPlain);

        // Legacy flags=0 envelope remains decryptable.
        final nonce = cloudSyncRandomBytes(24);
        final rawSealed = aeadXChaCha20Poly1305Encrypt(
          key: key,
          nonce: nonce,
          plaintext: Uint8List.fromList(utf8.encode('{"v":1,"keys":{}}')),
          aad: bucketAad('settings'),
        );
        final legacyEnv = BytesBuilder(copy: false)
          ..add(utf8.encode('WNCS'))
          ..addByte(1)
          ..addByte(0)
          ..addByte(0)
          ..addByte(0)
          ..add(nonce)
          ..add(rawSealed.sublist(rawSealed.length - 16))
          ..add(rawSealed.sublist(0, rawSealed.length - 16));
        final legacyOpened = openCloudSyncEnvelope(
          bucket: 'settings',
          gzipped: Uint8List.fromList(gzip.encode(legacyEnv.toBytes())),
          dataKey: key,
        );
        expect(utf8.decode(legacyOpened.plaintext), '{"v":1,"keys":{}}');
      },
    );
  });

  group('P0 #2 partial failure reload and custom passphrase', () {
    test(
      'partial first sync failure followed by fresh controller load never causes key mismatch',
      () async {
        final server = _RegressionSyncServer();
        final secrets = MemoryCloudSyncSecretStore();
        final local = MemoryCloudSyncLocalStore();
        final clock = _RegressionClock();
        local.properties['readerDirection'] = 'ltr';
        local.properties[cloudSyncListsKey] = jsonEncode(<String, Object?>{
          'v': 1,
          'lists': <Map<String, Object?>>[
            <String, Object?>{
              'id': 'l1',
              'name': 'Favorite',
              'works': <int>[1, 2, 3],
            },
          ],
        });
        local.history.add(
          const CloudSyncHistoryRow(
            id: 101,
            title: 'Comic 101',
            page: 5,
            at: 10,
          ),
        );

        final first = CloudSyncController(
          secrets: secrets,
          local: local,
          clock: clock,
          connectivity: _RegressionConnectivity(),
          loginReader: () async => const CloudSyncLogin(
            loggedIn: true,
            nicename: 'TestUser',
            origin: 'https://www.wnacg.com',
            cookie: 'sid=ok',
          ),
          httpClient: server,
          cryptoWorker: const CloudSyncCryptoWorker.inline(),
        );
        await first.load();
        await first.setServerUrl('https://sync.example');
        await first.enableWithRecoveryCode('my-custom-pass-2026');
        expect(first.error, isNull);
        server.failWithClientException.addAll(<String>['lists', 'history']);
        await first.syncNow();
        expect(first.error, contains('连接意外关闭'));
        expect(server.blobs.containsKey('settings'), isTrue);
        expect(server.blobs.containsKey('lists'), isFalse);
        expect(server.blobs.containsKey('history'), isFalse);

        // Simulate leaving the screen / restarting app with a brand-new controller.
        server.failWithClientException.clear();
        final second = CloudSyncController(
          secrets: secrets,
          local: local,
          clock: clock,
          connectivity: _RegressionConnectivity(),
          loginReader: () async => const CloudSyncLogin(
            loggedIn: true,
            nicename: 'TestUser',
            origin: 'https://www.wnacg.com',
            cookie: 'sid=ok',
          ),
          httpClient: server,
          cryptoWorker: const CloudSyncCryptoWorker.inline(),
        );
        await second.load();
        await second.syncNow();
        expect(second.error, isNull);
        expect(second.message, '同步已完成');
        expect(server.blobs.containsKey('lists'), isTrue);
        expect(server.blobs.containsKey('history'), isTrue);
      },
    );

    test(
      'custom passphrase syncs across devices and overwrite escapes key-mismatch deadlock',
      () async {
        final server = _RegressionSyncServer();
        final secretsA = MemoryCloudSyncSecretStore();
        final localA = MemoryCloudSyncLocalStore()
          ..properties['readerDirection'] = 'rtl';
        final clock = _RegressionClock();
        final deviceA = CloudSyncController(
          secrets: secretsA,
          local: localA,
          clock: clock,
          connectivity: _RegressionConnectivity(),
          loginReader: () async => const CloudSyncLogin(
            loggedIn: true,
            nicename: 'TestUser',
            origin: 'https://www.wnacg.com',
            cookie: 'sid=ok',
          ),
          httpClient: server,
          cryptoWorker: const CloudSyncCryptoWorker.inline(),
        );
        await deviceA.load();
        await deviceA.setServerUrl('https://sync.example');
        await deviceA.enableWithRecoveryCode('Short1');
        expect(deviceA.error, contains('至少需要'));

        await deviceA.enableWithRecoveryCode('MyRememberedCode99!');
        expect(deviceA.error, isNull);
        await deviceA.syncNow();
        expect(deviceA.error, isNull);

        // Device B restores with the exact same custom passphrase.
        final secretsB = MemoryCloudSyncSecretStore();
        final localB = MemoryCloudSyncLocalStore();
        final deviceB = CloudSyncController(
          secrets: secretsB,
          local: localB,
          clock: clock,
          connectivity: _RegressionConnectivity(),
          loginReader: () async => const CloudSyncLogin(
            loggedIn: true,
            nicename: 'TestUser',
            origin: 'https://www.wnacg.com',
            cookie: 'sid=ok',
          ),
          httpClient: server,
          cryptoWorker: const CloudSyncCryptoWorker.inline(),
        );
        await deviceB.load();
        await deviceB.setServerUrl('https://sync.example');
        await deviceB.restoreWithRecoveryCode('WrongPassphrase!');
        expect(deviceB.error, contains('口令不正确'));

        await deviceB.restoreWithRecoveryCode('MyRememberedCode99!');
        expect(deviceB.error, isNull);
        expect(deviceB.message, '已用自定义口令解开云端数据');
        expect(localB.properties['readerDirection'], 'rtl');

        // Device C starts fresh with a DIFFERENT passphrase -> preflight blocks before any upload -> overwrite recovers.
        final secretsC = MemoryCloudSyncSecretStore();
        final localC = MemoryCloudSyncLocalStore()
          ..properties['readerDirection'] = 'vertical';
        final deviceC = CloudSyncController(
          secrets: secretsC,
          local: localC,
          clock: clock,
          connectivity: _RegressionConnectivity(),
          loginReader: () async => const CloudSyncLogin(
            loggedIn: true,
            nicename: 'TestUser',
            origin: 'https://www.wnacg.com',
            cookie: 'sid=ok',
          ),
          httpClient: server,
          cryptoWorker: const CloudSyncCryptoWorker.inline(),
        );
        await deviceC.load();
        await deviceC.setServerUrl('https://sync.example');
        final putsBefore = server.putCount;
        await deviceC.enableWithRecoveryCode('BrandNewPassphrase2026');
        expect(deviceC.enabled, isFalse);
        expect(server.putCount, putsBefore);
        expect(deviceC.error, contains('云端已存在其他密钥加密的数据'));
        expect(deviceC.hasDecryptError, isTrue);

        await deviceC.overwriteCloudWithCurrentKey();
        expect(deviceC.error, isNull);
        expect(deviceC.hasDecryptError, isFalse);
        expect(deviceC.enabled, isTrue);
        await deviceC.syncNow();
        expect(deviceC.error, isNull);
      },
    );

    testWidgets(
      'screen supports custom passphrase setup and decrypt-error overwrite flow',
      (WidgetTester tester) async {
        final server = _RegressionSyncServer();
        final secrets = MemoryCloudSyncSecretStore();
        final local = MemoryCloudSyncLocalStore()
          ..properties['readerDirection'] = 'ltr';
        final controller = CloudSyncController(
          secrets: secrets,
          local: local,
          clock: _RegressionClock(),
          connectivity: _RegressionConnectivity(),
          loginReader: () async => const CloudSyncLogin(
            loggedIn: true,
            nicename: 'TestUser',
            origin: 'https://www.wnacg.com',
            cookie: 'sid=ok',
          ),
          httpClient: server,
          cryptoWorker: const CloudSyncCryptoWorker.inline(),
        );

        await tester.pumpWidget(
          MaterialApp(home: CloudSyncScreen(model: controller)),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('cloud_sync_server_url')),
          'https://sync.example',
        );
        await tester.enterText(
          find.byKey(const Key('cloud_sync_custom_passphrase_input')),
          'MyCustomPass123',
        );
        await tester.enterText(
          find.byKey(const Key('cloud_sync_custom_passphrase_confirm')),
          'Mismatch456',
        );
        await tester.tap(
          find.byKey(const Key('cloud_sync_enable_with_passphrase')),
        );
        await tester.pumpAndSettle();
        expect(find.text('两次输入的口令不一致'), findsOneWidget);

        await tester.enterText(
          find.byKey(const Key('cloud_sync_custom_passphrase_confirm')),
          'MyCustomPass123',
        );
        await tester.tap(
          find.byKey(const Key('cloud_sync_enable_with_passphrase')),
        );
        await tester.pumpAndSettle();
        expect(controller.enabled, isTrue);
        expect(controller.needsRecoveryConfirm, isFalse);

        // Seed a remote bucket encrypted with a different key to trigger decrypt error card.
        final foreignKey = generateDataKey();
        final foreignCipher = sealCloudSyncEnvelope(
          bucket: 'settings',
          plaintext: utf8.encode('{"v":1,"keys":{}}'),
          dataKey: foreignKey,
        );
        server.blobs['settings'] = _StoredBucket(
          1,
          foreignCipher,
          sha256.convert(foreignCipher).toString(),
          1760000001000,
        );

        await controller.syncNow();
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('cloud_sync_decrypt_error_card')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const Key('cloud_sync_overwrite_cloud_action')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('cloud_sync_overwrite_confirm')));
        await tester.pumpAndSettle();
        expect(controller.hasDecryptError, isFalse);
        expect(controller.error, isNull);
      },
    );
  });

  group('anti-dual-key preflight & complete overwrite', () {
    CloudSyncController makeController({
      required _RegressionSyncServer server,
      required MemoryCloudSyncSecretStore secrets,
      required MemoryCloudSyncLocalStore local,
      required _RegressionClock clock,
    }) {
      return CloudSyncController(
        secrets: secrets,
        local: local,
        clock: clock,
        connectivity: _RegressionConnectivity(),
        loginReader: () async => const CloudSyncLogin(
          loggedIn: true,
          nicename: 'TestUser',
          origin: 'https://www.wnacg.com',
          cookie: 'sid=ok',
        ),
        httpClient: server,
        cryptoWorker: const CloudSyncCryptoWorker.inline(),
      );
    }

    _StoredBucket seedBucket({
      required String bucket,
      required Map<String, Object?> doc,
      required Uint8List dataKey,
      required Uint8List wrappedKey,
      int rev = 1,
      int updatedAt = 1760000001000,
    }) {
      final cipher = sealCloudSyncEnvelope(
        bucket: bucket,
        plaintext: utf8.encode(jsonEncode(doc)),
        dataKey: dataKey,
        wrappedKey: wrappedKey,
      );
      return _StoredBucket(
        rev,
        cipher,
        sha256.convert(cipher).toString(),
        updatedAt,
      );
    }

    test(
      'reuses remote key and merges when enabling new device with matching custom passphrase',
      () async {
        final server = _RegressionSyncServer();
        final clock = _RegressionClock();
        final oldKey = generateDataKey();
        const passphrase = 'SharedCustomPass2026!';
        final oldWrapped = wrapDataKeyForPassphrase(
          dataKey: oldKey,
          passphrase: passphrase,
        );
        server.blobs['lists'] = seedBucket(
          bucket: 'lists',
          doc: <String, Object?>{
            'v': 1,
            'lists': <Map<String, Object?>>[
              <String, Object?>{
                'id': 'list-old',
                'name': '旧清单',
                'items': <Object?>[],
                'at': 1000,
              },
            ],
          },
          dataKey: oldKey,
          wrappedKey: oldWrapped,
        );
        server.blobs['history'] = seedBucket(
          bucket: 'history',
          doc: <String, Object?>{
            'v': 1,
            'items': <Map<String, Object?>>[
              <String, Object?>{
                'id': 42,
                'title': '旧漫画',
                'page': 3,
                'at': 1000,
              },
            ],
          },
          dataKey: oldKey,
          wrappedKey: oldWrapped,
        );

        final secretsB = MemoryCloudSyncSecretStore();
        final localB = MemoryCloudSyncLocalStore()
          ..properties['readerDirection'] = 'rtl'
          ..history.add(
            const CloudSyncHistoryRow(id: 99, title: '新漫画', page: 1, at: 2000),
          );
        final deviceB = makeController(
          server: server,
          secrets: secretsB,
          local: localB,
          clock: clock,
        );
        await deviceB.load();
        await deviceB.setServerUrl('https://sync.example');
        await deviceB.enableWithRecoveryCode(passphrase);

        expect(deviceB.error, isNull);
        expect(deviceB.enabled, isTrue);
        expect(deviceB.needsRecoveryConfirm, isFalse);
        expect(await secretsB.read(cloudSyncDataKeyName), base64Encode(oldKey));
        // Existing remote history was merged locally.
        expect(
          localB.history.map((h) => h.id).toSet(),
          containsAll(<int>[42, 99]),
        );

        // Every bucket on the server decrypts with the original key (zero split).
        for (final entry in server.blobs.entries) {
          expect(
            () => openCloudSyncEnvelope(
              bucket: entry.key,
              gzipped: entry.value.ciphertext,
              dataKey: oldKey,
            ),
            returnsNormally,
          );
        }
      },
    );

    test(
      'blocks upload completely when enabling with wrong passphrase or random key on non-empty cloud',
      () async {
        final server = _RegressionSyncServer();
        final clock = _RegressionClock();
        final oldKey = generateDataKey();
        final oldWrapped = wrapDataKeyForPassphrase(
          dataKey: oldKey,
          passphrase: 'CorrectOldPass2026!',
        );
        server.blobs['lists'] = seedBucket(
          bucket: 'lists',
          doc: const <String, Object?>{'v': 1, 'lists': <Object?>[]},
          dataKey: oldKey,
          wrappedKey: oldWrapped,
        );
        server.blobs['history'] = seedBucket(
          bucket: 'history',
          doc: <String, Object?>{
            'v': 1,
            'items': <Map<String, Object?>>[
              <String, Object?>{'id': 7, 'title': 'Old', 'page': 1, 'at': 1000},
            ],
          },
          dataKey: oldKey,
          wrappedKey: oldWrapped,
        );

        final secretsB = MemoryCloudSyncSecretStore();
        final localB = MemoryCloudSyncLocalStore()
          ..properties['readerDirection'] = 'ltr';
        final deviceB = makeController(
          server: server,
          secrets: secretsB,
          local: localB,
          clock: clock,
        );
        await deviceB.load();
        await deviceB.setServerUrl('https://sync.example');

        // Wrong custom passphrase -> blocked with 0 PUTs.
        await deviceB.enableWithRecoveryCode('WrongPassphrase999!');
        expect(deviceB.enabled, isFalse);
        expect(deviceB.hasDecryptError, isTrue);
        expect(deviceB.error, contains('云端已存在其他密钥加密的数据'));
        expect(server.putCount, 0);
        expect(await secretsB.read(cloudSyncDataKeyName), isNull);

        // Random new key (setEnabled) -> blocked with 0 PUTs.
        await deviceB.setEnabled(true);
        expect(deviceB.enabled, isFalse);
        expect(deviceB.hasDecryptError, isTrue);
        expect(deviceB.error, contains('云端已存在其他密钥加密的数据'));
        expect(server.putCount, 0);
        expect(await secretsB.read(cloudSyncDataKeyName), isNull);
        expect(server.blobs.keys.toSet(), <String>{'lists', 'history'});
      },
    );

    test(
      'overwriteCloudWithCurrentKey replaces old-key buckets including locally empty ones',
      () async {
        final server = _RegressionSyncServer();
        final clock = _RegressionClock();
        final oldKey = generateDataKey();
        final oldWrapped = wrapDataKeyForPassphrase(
          dataKey: oldKey,
          passphrase: 'LegacyPass2025!',
        );
        final newKey = generateDataKey();
        final newWrapped = wrapDataKeyForPassphrase(
          dataKey: newKey,
          passphrase: 'CurrentPass2026!',
        );

        // Split-brain cloud: 2 old-key buckets (lists is EMPTY locally!) + 5 new-key buckets.
        server.blobs['lists'] = seedBucket(
          bucket: 'lists',
          doc: const <String, Object?>{'v': 1, 'lists': <Object?>[]},
          dataKey: oldKey,
          wrappedKey: oldWrapped,
          rev: 3,
        );
        server.blobs['history'] = seedBucket(
          bucket: 'history',
          doc: <String, Object?>{
            'v': 1,
            'items': <Map<String, Object?>>[
              <String, Object?>{'id': 1, 'title': 'Old', 'page': 1, 'at': 1000},
            ],
          },
          dataKey: oldKey,
          wrappedKey: oldWrapped,
          rev: 2,
        );
        for (final name in <String>[
          'settings',
          'themes',
          'recommend',
          'shelf',
          'discover',
        ]) {
          server.blobs[name] = seedBucket(
            bucket: name,
            doc: const <String, Object?>{'v': 1},
            dataKey: newKey,
            wrappedKey: newWrapped,
            rev: 1,
          );
        }

        // Device has current key, non-empty settings/history, and EMPTY lists locally!
        final secrets = MemoryCloudSyncSecretStore();
        await secrets.write(cloudSyncDataKeyName, base64Encode(newKey));
        await secrets.write(cloudSyncWrappedKeyName, base64Encode(newWrapped));
        final local = MemoryCloudSyncLocalStore()
          ..properties['readerDirection'] = 'rtl'
          ..history.add(
            const CloudSyncHistoryRow(id: 50, title: 'New', page: 2, at: 2000),
          );
        final controller = makeController(
          server: server,
          secrets: secrets,
          local: local,
          clock: clock,
        );
        await controller.load();
        await controller.setServerUrl('https://sync.example');
        await controller.setEnabled(true);

        await controller.overwriteCloudWithCurrentKey();
        expect(controller.error, isNull);
        expect(controller.hasDecryptError, isFalse);

        // Locally empty 'lists' was overwritten with current key and its rev advanced.
        expect(server.blobs['lists']!.rev, 4);
        // Every single bucket on the server now decrypts with newKey.
        for (final entry in server.blobs.entries) {
          expect(
            () => openCloudSyncEnvelope(
              bucket: entry.key,
              gzipped: entry.value.ciphertext,
              dataKey: newKey,
            ),
            returnsNormally,
          );
        }

        await controller.syncNow();
        expect(controller.error, isNull);
        expect(controller.hasDecryptError, isFalse);

        await controller.restoreFromCloud();
        expect(controller.error, isNull);
        expect(controller.hasDecryptError, isFalse);
      },
    );

    testWidgets(
      'preflight mismatch inline recovery unlocks cloud data without expanding pairing section',
      (WidgetTester tester) async {
        final server = _RegressionSyncServer();
        final clock = _RegressionClock();
        final oldKey = generateDataKey();
        const oldPassphrase = 'OriginalPassphrase2026!';
        final oldWrapped = wrapDataKeyForPassphrase(
          dataKey: oldKey,
          passphrase: oldPassphrase,
        );
        server.blobs['history'] = seedBucket(
          bucket: 'history',
          doc: <String, Object?>{
            'v': 1,
            'items': <Map<String, Object?>>[
              <String, Object?>{
                'id': 303,
                'title': 'Cloud Comic',
                'page': 9,
                'at': 1000,
              },
            ],
          },
          dataKey: oldKey,
          wrappedKey: oldWrapped,
        );

        final secrets = MemoryCloudSyncSecretStore();
        final local = MemoryCloudSyncLocalStore()
          ..properties['readerDirection'] = 'ltr';
        final controller = makeController(
          server: server,
          secrets: secrets,
          local: local,
          clock: clock,
        );

        await tester.pumpWidget(
          MaterialApp(home: CloudSyncScreen(model: controller)),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('cloud_sync_server_url')),
          'https://sync.example',
        );
        await tester.enterText(
          find.byKey(const Key('cloud_sync_custom_passphrase_input')),
          'WrongNewPass123!',
        );
        await tester.enterText(
          find.byKey(const Key('cloud_sync_custom_passphrase_confirm')),
          'WrongNewPass123!',
        );
        await tester.tap(
          find.byKey(const Key('cloud_sync_enable_with_passphrase')),
        );
        await tester.pumpAndSettle();

        expect(controller.enabled, isFalse);
        expect(controller.hasDecryptError, isTrue);
        expect(controller.canOverwriteCloud, isTrue);
        expect(
          find.byKey(const Key('cloud_sync_decrypt_error_card')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('cloud_sync_mismatch_recovery_input')),
          findsOneWidget,
        );
        final mismatchToggle = tester.widget<IconButton>(
          find.byKey(const Key('cloud_sync_mismatch_toggle_visibility')),
        );
        expect(mismatchToggle.tooltip, '显示口令');
        expect((mismatchToggle.icon as Icon).icon, Icons.visibility_outlined);
        expect(find.textContaining('同步桶'), findsNothing);

        // Empty submit shows inline validation error.
        await tester.tap(
          find.byKey(const Key('cloud_sync_retry_recovery_action')),
        );
        await tester.pumpAndSettle();
        expect(find.text('请输入旧口令或恢复码'), findsOneWidget);

        // Entering the valid passphrase unlocks and merges cloud data.
        await tester.enterText(
          find.byKey(const Key('cloud_sync_mismatch_recovery_input')),
          oldPassphrase,
        );
        await tester.tap(
          find.byKey(const Key('cloud_sync_retry_recovery_action')),
        );
        await tester.pumpAndSettle();

        expect(controller.error, isNull);
        expect(controller.hasDecryptError, isFalse);
        expect(controller.enabled, isTrue);
        expect(
          find.byKey(const Key('cloud_sync_decrypt_error_card')),
          findsNothing,
        );
        expect(local.history.map((row) => row.id), contains(303));
      },
    );

    testWidgets(
      'preflight mismatch passphrase overwrite works while enabled is false and uses plain copy',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final server = _RegressionSyncServer();
        final clock = _RegressionClock();
        final oldKey = generateDataKey();
        final oldWrapped = wrapDataKeyForPassphrase(
          dataKey: oldKey,
          passphrase: 'LegacyPassphrase2025!',
        );
        server.blobs['lists'] = seedBucket(
          bucket: 'lists',
          doc: const <String, Object?>{'v': 1, 'lists': <Object?>[]},
          dataKey: oldKey,
          wrappedKey: oldWrapped,
          rev: 2,
        );

        final secrets = MemoryCloudSyncSecretStore();
        final local = MemoryCloudSyncLocalStore()
          ..properties['readerDirection'] = 'rtl';
        final controller = makeController(
          server: server,
          secrets: secrets,
          local: local,
          clock: clock,
        );

        await tester.pumpWidget(
          MaterialApp(home: CloudSyncScreen(model: controller)),
        );
        await tester.pumpAndSettle();

        // Expand setup help and verify plain user-facing copy.
        await tester.tap(find.byKey(const Key('cloud_sync_setup_help_toggle')));
        await tester.pumpAndSettle();
        expect(
          find.textContaining('server/cloud_sync/wnacg_sync.py'),
          findsNothing,
        );
        expect(find.textContaining('自建'), findsWidgets);

        await tester.enterText(
          find.byKey(const Key('cloud_sync_server_url')),
          'https://sync.example',
        );
        await tester.enterText(
          find.byKey(const Key('cloud_sync_custom_passphrase_input')),
          'BrandNewPassphrase2026!',
        );
        await tester.enterText(
          find.byKey(const Key('cloud_sync_custom_passphrase_confirm')),
          'BrandNewPassphrase2026!',
        );
        await tester.tap(
          find.byKey(const Key('cloud_sync_enable_with_passphrase')),
        );
        await tester.pumpAndSettle();

        expect(controller.enabled, isFalse);
        expect(controller.hasDecryptError, isTrue);
        expect(controller.canOverwriteCloud, isTrue);

        await tester.ensureVisible(
          find.byKey(const Key('cloud_sync_overwrite_cloud_action')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('cloud_sync_overwrite_cloud_action')),
        );
        await tester.pumpAndSettle();

        expect(find.text('确认用当前口令覆盖云端数据？'), findsOneWidget);
        expect(find.textContaining('同步桶'), findsNothing);

        await tester.tap(find.byKey(const Key('cloud_sync_overwrite_confirm')));
        await tester.pumpAndSettle();

        expect(controller.error, isNull);
        expect(controller.hasDecryptError, isFalse);
        expect(controller.enabled, isTrue);
        expect(controller.needsRecoveryConfirm, isFalse);
        expect(controller.recoveryCode, isNull);
        expect(server.blobs['lists']!.rev, 3);
      },
    );

    testWidgets(
      'preflight mismatch random-key overwrite preserves generated recovery code until confirmed',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final server = _RegressionSyncServer();
        final clock = _RegressionClock();
        final oldKey = generateDataKey();
        final oldWrapped = wrapDataKeyForPassphrase(
          dataKey: oldKey,
          passphrase: 'OldDevicePass2025!',
        );
        server.blobs['history'] = seedBucket(
          bucket: 'history',
          doc: <String, Object?>{
            'v': 1,
            'items': <Map<String, Object?>>[
              <String, Object?>{
                'id': 77,
                'title': 'Old Entry',
                'page': 1,
                'at': 1000,
              },
            ],
          },
          dataKey: oldKey,
          wrappedKey: oldWrapped,
          rev: 1,
        );

        final secrets = MemoryCloudSyncSecretStore();
        final local = MemoryCloudSyncLocalStore()
          ..properties['readerDirection'] = 'ltr';
        final controller = makeController(
          server: server,
          secrets: secrets,
          local: local,
          clock: clock,
        );

        await tester.pumpWidget(
          MaterialApp(home: CloudSyncScreen(model: controller)),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('cloud_sync_server_url')),
          'https://sync.example',
        );
        // Trigger random key generation via the setup card shortcut -> preflight mismatch.
        await tester.tap(
          find.byKey(const Key('cloud_sync_random_recovery_shortcut')),
        );
        await tester.pumpAndSettle();

        expect(controller.enabled, isFalse);
        expect(controller.hasDecryptError, isTrue);
        expect(controller.canOverwriteCloud, isTrue);
        expect(controller.recoveryCode, isNull);

        await tester.ensureVisible(
          find.byKey(const Key('cloud_sync_overwrite_cloud_action')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('cloud_sync_overwrite_cloud_action')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('cloud_sync_overwrite_confirm')));
        await tester.pumpAndSettle();

        expect(controller.error, isNull);
        expect(controller.hasDecryptError, isFalse);
        expect(controller.enabled, isTrue);
        expect(controller.needsRecoveryConfirm, isTrue);
        expect(controller.recoveryCode, isNotNull);
        expect(isFormattedRecoveryCode(controller.recoveryCode!), isTrue);

        // One-time recovery panel displays the exact generated code.
        final displayedCode = controller.recoveryCode!;
        expect(
          find.byKey(const Key('cloud_sync_recovery_code')),
          findsOneWidget,
        );
        expect(find.text(displayedCode), findsOneWidget);

        // Generated code actually unwraps the newly written wrapped key.
        final storedWrapped = base64Decode(
          (await secrets.read(cloudSyncWrappedKeyName))!,
        );
        final storedDataKey = base64Decode(
          (await secrets.read(cloudSyncDataKeyName))!,
        );
        expect(
          unwrapDataKey(wrapped: storedWrapped, recoveryCode: displayedCode),
          storedDataKey,
        );

        // Automatic background sync stays paused until confirmed.
        controller.scheduler.noteWrite('settings');
        clock.advance(const Duration(minutes: 2));
        final putsBeforeConfirm = server.putCount;
        await controller.flushAutomatic();
        expect(server.putCount, putsBeforeConfirm);

        // Confirm recovery saved -> clears panel and unlocks normal sync.
        await tester.ensureVisible(
          find.byKey(const Key('cloud_sync_confirm_recovery')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('cloud_sync_confirm_recovery')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('cloud_sync_confirm_recovery_confirm')),
        );
        await tester.pumpAndSettle();

        expect(controller.needsRecoveryConfirm, isFalse);
        expect(controller.recoveryCode, isNull);
        expect(find.byKey(const Key('cloud_sync_recovery_code')), findsNothing);
      },
    );

    testWidgets(
      'pairing ExpansionTile expands programmatically on mounted widget when pairCode arrives',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final server = _RegressionSyncServer();
        final clock = _RegressionClock();
        final secrets = MemoryCloudSyncSecretStore();
        await secrets.write(
          cloudSyncDataKeyName,
          base64Encode(generateDataKey()),
        );
        final local = MemoryCloudSyncLocalStore();
        final controller = makeController(
          server: server,
          secrets: secrets,
          local: local,
          clock: clock,
        );

        await tester.pumpWidget(
          MaterialApp(home: CloudSyncScreen(model: controller)),
        );
        await tester.pumpAndSettle();

        // Scroll pairing section into view so it is mounted and visible.
        await tester.ensureVisible(
          find.byKey(const Key('cloud_sync_pairing_section')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('cloud_sync_pair_code')), findsNothing);

        // Simulate pairCode becoming available on an already-mounted screen.
        controller.pairCode = '123456';
        // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
        controller.notifyListeners();
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('cloud_sync_pair_code')), findsOneWidget);
        expect(find.text('123456'), findsOneWidget);
      },
    );
  });

  group('Cloud Sync perf optimizations', () {
    test(
      'enableWithRecoveryCode reuses probed buckets with <= 8 GETs and merges local + remote state',
      () async {
        final server = _RegressionSyncServer();
        final clock = _RegressionClock();
        const passphrase = 'perf-reuse-passphrase-2026';

        // Seed all 8 buckets on server under Device A.
        final key = generateDataKey();
        final wrapped = wrapDataKeyForPassphrase(
          dataKey: key,
          passphrase: passphrase,
        );
        for (final name in cloudSyncBucketNames) {
          final Map<String, Object?> doc;
          if (name == 'settings') {
            doc = <String, Object?>{
              'v': 1,
              'keys': <String, Object?>{
                'readerDirection': <String, Object?>{
                  'value': 'rtl',
                  'at': 1000,
                },
              },
            };
          } else if (name == 'history') {
            doc = <String, Object?>{
              'v': 1,
              'items': <Map<String, Object?>>[
                <String, Object?>{
                  'id': 11,
                  'title': 'Remote Comic',
                  'page': 4,
                  'at': 1000,
                },
              ],
            };
          } else {
            doc = const <String, Object?>{'v': 1};
          }
          final cipher = sealCloudSyncEnvelope(
            bucket: name,
            plaintext: utf8.encode(jsonEncode(doc)),
            dataKey: key,
            wrappedKey: wrapped,
          );
          server.blobs[name] = _StoredBucket(
            1,
            cipher,
            sha256.convert(cipher).toString(),
            1760000001000,
          );
        }

        // Device B enables with recovery passphrase and local history.
        final localB = MemoryCloudSyncLocalStore()
          ..history.add(
            const CloudSyncHistoryRow(
              id: 22,
              title: 'Local Comic',
              page: 2,
              at: 2000,
            ),
          );
        final controllerB = CloudSyncController(
          secrets: MemoryCloudSyncSecretStore(),
          local: localB,
          clock: clock,
          connectivity: _RegressionConnectivity(),
          loginReader: () async => const CloudSyncLogin(
            loggedIn: true,
            nicename: 'TestUser',
            origin: 'https://www.wnacg.com',
            cookie: 'sid=ok',
          ),
          httpClient: server,
          cryptoWorker: const CloudSyncCryptoWorker.inline(),
        );
        await controllerB.load();
        await controllerB.setServerUrl('https://sync.example');
        server.getCount = 0;
        server.getCountsByBucket.clear();

        await controllerB.enableWithRecoveryCode(passphrase);
        expect(controllerB.error, isNull);
        expect(controllerB.enabled, isTrue);

        // Exactly 1 GET per bucket (<= 8 total), never 16.
        expect(server.getCount, lessThanOrEqualTo(cloudSyncBucketNames.length));
        for (final name in cloudSyncBucketNames) {
          expect(server.getCountsByBucket[name], 1);
        }

        // Merged state contains both remote setting/history and local history.
        expect(localB.properties['readerDirection'], 'rtl');
        expect(localB.history.map((e) => e.id).toSet(), <int>{11, 22});
      },
    );

    test(
      'CloudSyncController.load uses readDeviceMeta without local.read and StorageCloudSyncLocalStore reads 0 view_log rows',
      () async {
        // 1. Verify controller.load() calls readDeviceMeta() and never local.read().
        final spyStore = _MetaSpyLocalStore();
        spyStore.properties[cloudSyncDeviceMetaKey] =
            jsonEncode(<String, Object?>{
              'v': 1,
              'serverUrl': 'https://sync.example',
              'enabled': true,
              'recoveryConfirmed': true,
            });
        final controller = CloudSyncController(
          secrets: MemoryCloudSyncSecretStore(),
          local: spyStore,
          clock: _RegressionClock(),
          connectivity: _RegressionConnectivity(),
          loginReader: () async => const CloudSyncLogin(
            loggedIn: true,
            nicename: 'TestUser',
            origin: 'https://www.wnacg.com',
            cookie: 'sid=ok',
          ),
          httpClient: _RegressionSyncServer(),
          cryptoWorker: const CloudSyncCryptoWorker.inline(),
        );

        await controller.load();
        expect(spyStore.readDeviceMetaCount, 1);
        expect(spyStore.readCount, 0);
        expect(controller.serverUrl, 'https://sync.example');
        expect(controller.enabled, isTrue);

        // 2. Verify StorageCloudSyncLocalStore.readDeviceMeta() respects account
        //    scope and performs 0 view_log reads in SQLite.
        final tempDir = await Directory.systemTemp.createTemp(
          'wnacg_sync_meta_only_',
        );
        addTearDown(() async {
          await storage.closeStorage();
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });
        await storage.initStorage(root: tempDir.path);
        const storedMeta = '{"v":1,"serverUrl":"https://user.example"}';
        final physicalKey = cloudSyncPhysicalPropertyKeyForLogical(
          cloudSyncDeviceMetaKey,
          accountScope: 'uid:42',
        );
        // Drop view_log to prove readDeviceMeta() executes 0 view_log queries.
        await storage.db.execute('DROP TABLE view_log');

        final userStore = StorageCloudSyncLocalStore(
          scopeProvider: () => 'uid:42',
        );
        expect(await userStore.readDeviceMeta(), isNull);
        await storage.writeProperties(<String, String>{
          physicalKey: storedMeta,
        });
        expect(await userStore.readDeviceMeta(), storedMeta);
      },
    );

    test(
      'overwriteCloudWithCurrentKey pools concurrent PUTs, retries 409 conflicts, and persists metadata on failure',
      () async {
        final server = _RegressionSyncServer()
          ..putDelay = const Duration(milliseconds: 25);
        final clock = _RegressionClock();
        final oldKey = generateDataKey();
        final oldWrapped = wrapDataKeyForPassphrase(
          dataKey: oldKey,
          passphrase: 'old-pool-pass-2026',
        );
        final newKey = generateDataKey();
        final newWrapped = wrapDataKeyForPassphrase(
          dataKey: newKey,
          passphrase: 'new-pool-pass-2026',
        );

        for (final name in cloudSyncBucketNames) {
          final cipher = sealCloudSyncEnvelope(
            bucket: name,
            plaintext: utf8.encode(jsonEncode(const <String, Object?>{'v': 1})),
            dataKey: oldKey,
            wrappedKey: oldWrapped,
          );
          server.blobs[name] = _StoredBucket(
            1,
            cipher,
            sha256.convert(cipher).toString(),
            1760000001000,
          );
        }
        // Inject a single 409 conflict on 'themes' to verify retry handling.
        server.injectConflictOnceForPut['themes'] = 1;

        final secrets = MemoryCloudSyncSecretStore();
        await secrets.write(cloudSyncDataKeyName, base64Encode(newKey));
        await secrets.write(cloudSyncWrappedKeyName, base64Encode(newWrapped));
        final local = _MetaSpyLocalStore()
          ..properties['readerDirection'] = 'ltr'
          ..history.add(
            const CloudSyncHistoryRow(id: 7, title: 'H7', page: 1, at: 100),
          );
        final controller = CloudSyncController(
          secrets: secrets,
          local: local,
          clock: clock,
          connectivity: _RegressionConnectivity(),
          loginReader: () async => const CloudSyncLogin(
            loggedIn: true,
            nicename: 'TestUser',
            origin: 'https://www.wnacg.com',
            cookie: 'sid=ok',
          ),
          httpClient: server,
          cryptoWorker: const CloudSyncCryptoWorker.inline(),
        );
        await controller.load();
        await controller.setServerUrl('https://sync.example');
        await controller.setEnabled(true);
        local.metaWriteCount = 0;

        await controller.overwriteCloudWithCurrentKey();
        expect(controller.error, isNull);
        // Concurrency > 1 (non-history pool + history pool) and bounded.
        expect(server.maxConcurrentPuts, greaterThan(1));
        expect(
          server.maxConcurrentPuts,
          lessThanOrEqualTo(
            cloudSyncBucketUploadConcurrency +
                cloudSyncHistoryUploadConcurrency,
          ),
        );
        // 'themes' experienced 1 conflict (rev 1 -> 2 on server) then succeeded at rev 3.
        expect(server.blobs['themes']!.rev, 3);
        expect(local.metaWriteCount, greaterThanOrEqualTo(1));

        // Verify fatal PUT error stops pool and still persists metadata in finally.
        server.failPutWithClientException.add('settings');
        local.metaWriteCount = 0;
        await controller.overwriteCloudWithCurrentKey();
        expect(controller.error, isNotNull);
        expect(local.metaWriteCount, greaterThanOrEqualTo(1));
      },
    );

    test(
      'joinWithPairCode persists cloud wrapped_key when cloud already has buckets',
      () async {
        final server = _RegressionSyncServer();
        final clock = _RegressionClock();

        CloudSyncController makeController(
          MemoryCloudSyncSecretStore secrets,
          MemoryCloudSyncLocalStore local,
        ) {
          return CloudSyncController(
            secrets: secrets,
            local: local,
            clock: clock,
            connectivity: _RegressionConnectivity(),
            loginReader: () async => const CloudSyncLogin(
              loggedIn: true,
              nicename: 'TestUser',
              origin: 'https://www.wnacg.buzz',
              cookie: 'wnacg=cookie',
            ),
            httpClient: server,
            cryptoWorker: const CloudSyncCryptoWorker.inline(),
          );
        }

        // Device A enables sync and uploads a bucket with a valid wrapped_key.
        final secretsA = MemoryCloudSyncSecretStore();
        final localA = MemoryCloudSyncLocalStore()
          ..properties['showViewedMark'] = 'true';
        final deviceA = makeController(secretsA, localA);
        await deviceA.load();
        await deviceA.setServerUrl('https://sync.example');
        await deviceA.setEnabled(true);
        await deviceA.confirmRecoverySaved();
        await deviceA.syncNow();
        expect(deviceA.error, isNull);
        final expectedWrappedB64 = await secretsA.read(cloudSyncWrappedKeyName);
        expect(expectedWrappedB64, isNotNull);
        expect(expectedWrappedB64, isNotEmpty);

        // Device B joins via pair code and must immediately persist wrapped_key.
        await deviceA.showPairCode();
        final pairCode = deviceA.pairCode!;
        final secretsB = MemoryCloudSyncSecretStore();
        final localB = MemoryCloudSyncLocalStore();
        final deviceB = makeController(secretsB, localB);
        await deviceB.load();
        await deviceB.setServerUrl('https://sync.example');
        await deviceB.joinWithPairCode(pairCode);
        expect(deviceB.error, isNull);
        expect(
          await secretsB.read(cloudSyncWrappedKeyName),
          expectedWrappedB64,
        );

        // Subsequent upload from paired Device B preserves non-empty wrapped_key.
        clock.advance(const Duration(seconds: 10));
        localB.properties['showViewedMark'] = 'false';
        await deviceB.syncNow();
        expect(deviceB.error, isNull);
        final uploadedWrapped = peekCloudSyncWrappedKey(
          server.blobs['settings']!.ciphertext,
        );
        expect(uploadedWrapped, isNotEmpty);
        expect(base64Encode(uploadedWrapped), expectedWrappedB64);
      },
    );

    test(
      'joinWithPairCode refuses to upload wrapLen==0 envelopes when cloud has no wrapped_key',
      () async {
        final server = _RegressionSyncServer();
        final clock = _RegressionClock();

        CloudSyncController makeController(
          MemoryCloudSyncSecretStore secrets,
          MemoryCloudSyncLocalStore local,
        ) {
          return CloudSyncController(
            secrets: secrets,
            local: local,
            clock: clock,
            connectivity: _RegressionConnectivity(),
            loginReader: () async => const CloudSyncLogin(
              loggedIn: true,
              nicename: 'TestUser',
              origin: 'https://www.wnacg.buzz',
              cookie: 'wnacg=cookie',
            ),
            httpClient: server,
            cryptoWorker: const CloudSyncCryptoWorker.inline(),
          );
        }

        // Device A enables sync and generates a pair code BEFORE uploading any bucket.
        final secretsA = MemoryCloudSyncSecretStore();
        final localA = MemoryCloudSyncLocalStore()
          ..properties['showViewedMark'] = 'true';
        final deviceA = makeController(secretsA, localA);
        await deviceA.load();
        await deviceA.setServerUrl('https://sync.example');
        await deviceA.setEnabled(true);
        await deviceA.confirmRecoverySaved();
        await deviceA.showPairCode();
        final pairCode = deviceA.pairCode!;
        expect(server.blobs, isEmpty);

        // Device B joins while cloud is still empty -> wrapped_key stays empty.
        final secretsB = MemoryCloudSyncSecretStore();
        final localB = MemoryCloudSyncLocalStore()
          ..properties['showViewedMark'] = 'false';
        final deviceB = makeController(secretsB, localB);
        await deviceB.load();
        await deviceB.setServerUrl('https://sync.example');
        await deviceB.joinWithPairCode(pairCode);
        expect(deviceB.error, isNull);
        expect(await secretsB.read(cloudSyncWrappedKeyName), isNull);
        expect(server.putCount, 0);

        // Device B attempts syncNow() and overwriteCloudWithCurrentKey():
        // both must refuse to upload wrapLen == 0 envelopes.
        await deviceB.syncNow();
        expect(deviceB.error, isNotNull);
        expect(deviceB.error, contains('首次云同步'));
        expect(server.putCount, 0);
        expect(server.blobs, isEmpty);

        await deviceB.overwriteCloudWithCurrentKey();
        expect(deviceB.error, isNotNull);
        expect(deviceB.error, contains('首次云同步'));
        expect(server.putCount, 0);
        expect(server.blobs, isEmpty);

        // Once Device A completes its first sync, Device B probes cloud wrapped_key,
        // persists it, and uploads normally with non-empty wrapped_key.
        await deviceA.syncNow();
        expect(deviceA.error, isNull);
        final expectedWrappedB64 = await secretsA.read(cloudSyncWrappedKeyName);

        clock.advance(const Duration(seconds: 10));
        localB.properties['showViewedMark'] = 'false';
        await deviceB.syncNow();
        expect(deviceB.error, isNull);
        expect(
          await secretsB.read(cloudSyncWrappedKeyName),
          expectedWrappedB64,
        );
        final uploadedWrapped = peekCloudSyncWrappedKey(
          server.blobs['settings']!.ciphertext,
        );
        expect(uploadedWrapped, isNotEmpty);
        expect(base64Encode(uploadedWrapped), expectedWrappedB64);
      },
    );

    test(
      'restoreWithRecoveryCode surfaces first-backup and mirror-switch guidance when all 8 buckets 404',
      () async {
        final server = _RegressionSyncServer();
        final clock = _RegressionClock();
        final controller = CloudSyncController(
          secrets: MemoryCloudSyncSecretStore(),
          local: MemoryCloudSyncLocalStore(),
          clock: clock,
          connectivity: _RegressionConnectivity(),
          loginReader: () async => const CloudSyncLogin(
            loggedIn: true,
            nicename: 'TestUser',
            origin: 'https://www.wnacg.buzz',
            cookie: 'wnacg=cookie',
          ),
          httpClient: server,
          cryptoWorker: const CloudSyncCryptoWorker.inline(),
        );
        await controller.load();
        await controller.setServerUrl('https://sync.example');
        await controller.restoreWithRecoveryCode(generateRecoveryCode());

        expect(controller.error, isNotNull);
        expect(controller.error, contains('云端还没有可恢复的数据密钥'));
        expect(controller.error, contains('首次云备份'));
        expect(controller.error, contains('站点分流'));
        expect(controller.error, contains('官网账号'));
        expect(server.getCount, cloudSyncBucketNames.length);
      },
    );
  });
}

class _MetaSpyLocalStore extends MemoryCloudSyncLocalStore {
  int readCount = 0;
  int readDeviceMetaCount = 0;
  int metaWriteCount = 0;

  @override
  Future<String?> readDeviceMeta() {
    readDeviceMetaCount++;
    return super.readDeviceMeta();
  }

  @override
  Future<CloudSyncLocalSnapshot> read({Set<String>? buckets}) {
    readCount++;
    return super.read(buckets: buckets);
  }

  @override
  Future<void> writeProperties(
    Map<String, String> values, {
    String? expectedAccountScope,
  }) {
    if (values.containsKey(cloudSyncDeviceMetaKey)) {
      metaWriteCount++;
    }
    return super.writeProperties(
      values,
      expectedAccountScope: expectedAccountScope,
    );
  }
}
