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
import 'package:wnacg/screens/cloud_sync_screen.dart';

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
  final Set<String> failWithClientException = <String>{};
  final String token = 'regression-token-123';
  int putCount = 0;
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
    if (path.startsWith('/v1/buckets/')) {
      final name = path.substring('/v1/buckets/'.length);
      if (failWithClientException.contains(name)) {
        throw http.ClientException(
          'Connection closed while receiving data',
          request.url,
        );
      }
      if (request.method == 'GET') {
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
        putCount++;
        final bytes = await request.finalize().toBytes();
        final body = jsonDecode(utf8.decode(bytes)) as Map<String, Object?>;
        final ifMatch = int.tryParse(request.headers['if-match'] ?? '') ?? -1;
        final cipher = base64Decode(body['ciphertext']! as String);
        final digest = sha256.convert(cipher).toString();
        final existing = blobs[name];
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
    test('compresses large history and lists payloads >= 3x smaller and round-trips legacy flags=0', () {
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
    });
  });

  group('P0 #2 partial failure reload and custom passphrase', () {
    test('partial first sync failure followed by fresh controller load never causes key mismatch', () async {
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
        const CloudSyncHistoryRow(id: 101, title: 'Comic 101', page: 5, at: 10),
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
    });

    test('custom passphrase syncs across devices and overwrite escapes key-mismatch deadlock', () async {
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
    });

    testWidgets('screen supports custom passphrase setup and decrypt-error overwrite flow', (
      WidgetTester tester,
    ) async {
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
      await tester.tap(find.byKey(const Key('cloud_sync_enable_with_passphrase')));
      await tester.pumpAndSettle();
      expect(find.text('两次输入的口令不一致'), findsOneWidget);

      await tester.enterText(
        find.byKey(const Key('cloud_sync_custom_passphrase_confirm')),
        'MyCustomPass123',
      );
      await tester.tap(find.byKey(const Key('cloud_sync_enable_with_passphrase')));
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
      expect(find.byKey(const Key('cloud_sync_decrypt_error_card')), findsOneWidget);

      await tester.tap(find.byKey(const Key('cloud_sync_overwrite_cloud_action')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('cloud_sync_overwrite_confirm')));
      await tester.pumpAndSettle();
      expect(controller.hasDecryptError, isFalse);
      expect(controller.error, isNull);
    });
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
        expect(
          await secretsB.read(cloudSyncDataKeyName),
          base64Encode(oldKey),
        );
        // Existing remote history was merged locally.
        expect(localB.history.map((h) => h.id).toSet(), containsAll(<int>[42, 99]));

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
  });
}
