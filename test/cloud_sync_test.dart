import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:wnacg/backend/cloud_sync/cloud_sync_activity.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_binding.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_buckets.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_client.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_controller.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_crypto.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_crypto_worker.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_envelope.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_model.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_scheduler.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_store.dart';
import 'package:wnacg/backend/history.dart' as history_store;
import 'package:wnacg/backend/portable_property_registry.dart';
import 'package:wnacg/backend/storage.dart' as storage;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/share/reading_list_codec.dart';
import 'package:wnacg/screens/cloud_sync_screen.dart';

import 'support/cloud_sync_fakes.dart';

const String _cookie = 'SECRET-COOKIE-DO-NOT-STORE';
const String _sunscreen =
    "Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it.";

void main() {
  setUp(CloudSyncActivity.debugReset);
  tearDown(CloudSyncActivity.debugReset);

  group('encryption', () {
    test('RFC 8439 ChaCha20-Poly1305 sunscreen vector', () {
      final sealed = aeadChaCha20Poly1305Encrypt(
        key: _hex(
          '808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f',
        ),
        nonce: _hex('070000004041424344454647'),
        plaintext: Uint8List.fromList(utf8.encode(_sunscreen)),
        aad: _hex('50515253c0c1c2c3c4c5c6c7'),
      );
      expect(
        sealed,
        _hex(
          'd31a8d34648e60db7b86afbc53ef7ec2'
          'a4aded51296e08fea9e2b5a736ee62d6'
          '3dbea45e8ca9671282fafb69da92728b'
          '1a71de0a9e060b2905d6a5b67ecd3b36'
          '92ddbd7f2d778b8c9803aee328091b58'
          'fab324e4fad675945585808b4831d7bc'
          '3ff4def08e4b7a9de576d26586cec64b'
          '6116'
          '1ae10b594f09e26a7e902ecbd0600691',
        ),
      );
    });

    test('XChaCha20-Poly1305 draft appendix A.3.1', () {
      final sealed = aeadXChaCha20Poly1305Encrypt(
        key: _hex(
          '808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f',
        ),
        nonce: _hex('404142434445464748494a4b4c4d4e4f5051525354555657'),
        plaintext: Uint8List.fromList(utf8.encode(_sunscreen)),
        aad: _hex('50515253c0c1c2c3c4c5c6c7'),
      );
      expect(
        sealed,
        _hex(
          'bd6d179d3e83d43b9576579493c0e939572a1700252bfaccbed2902c21396cbb'
          '731c7f1b0b4aa6440bf3a82f4eda7e39ae64c6708c54c216cb96b72e1213b452'
          '2f8c9ba40db5d945b11b69b982c1bb9e3f3fac2bc369488f76b2383565d3fff9'
          '21f9664c97637da9768812f615c68b13b52e'
          'c0875924c1c7987947deafd8780acf49',
        ),
      );
    });

    test('recovery code wraps the data key and rejects tampering', () {
      final code = generateRecoveryCode(random: Random(1));
      expect(code, startsWith('WNCG-'));
      expect(code.split('-'), hasLength(9));
      final secret = decodeRecoveryCode(
        code.toLowerCase().replaceAll('-', ' '),
      );
      expect(formatRecoveryCode(secret), code);
      final messy = code
          .replaceAll('0', 'O')
          .replaceAll('1', 'L')
          .toLowerCase();
      expect(decodeRecoveryCode(messy), secret);
      final key = generateDataKey(random: Random(2));
      final wrapped = wrapDataKey(
        dataKey: key,
        recoveryCode: code,
        random: Random(3),
      );
      expect(
        unwrapDataKey(
          wrapped: wrapped,
          recoveryCode: formatRecoveryCode(secret),
        ),
        key,
      );
      final flipped = Uint8List.fromList(wrapped)..[wrapped.length - 1] ^= 0x01;
      expect(
        () => unwrapDataKey(wrapped: flipped, recoveryCode: code),
        throwsA(
          isA<CloudSyncCryptoException>().having(
            (error) => error.message,
            'message',
            '恢复码无法解开数据密钥',
          ),
        ),
      );
      expect(
        () => unwrapDataKey(
          wrapped: wrapped,
          recoveryCode: generateRecoveryCode(random: Random(9)),
        ),
        throwsA(
          isA<CloudSyncCryptoException>().having(
            (error) => error.message,
            'message',
            '恢复码无法解开数据密钥',
          ),
        ),
      );
      expect(
        () => decodeRecoveryCode('WNCG-!!!!'),
        throwsA(
          isA<CloudSyncCryptoException>().having(
            (error) => error.message,
            'message',
            '恢复码格式不正确',
          ),
        ),
      );
    });

    test('pair code wrap and bucket tamper fail closed', () {
      final key = generateDataKey(random: Random(4));
      final wrapped = wrapDataKeyForPairCode(
        dataKey: key,
        code: '123456',
        random: Random(5),
      );
      expect(unwrapDataKeyForPairCode(wrapped: wrapped, code: '123456'), key);
      expect(
        () => unwrapDataKeyForPairCode(wrapped: wrapped, code: '000000'),
        throwsA(
          isA<CloudSyncCryptoException>().having(
            (error) => error.message,
            'message',
            '配对码无法解开数据密钥',
          ),
        ),
      );
      final envelope = sealCloudSyncEnvelope(
        bucket: 'settings',
        plaintext: utf8.encode('{"v":1}'),
        dataKey: key,
        wrappedKey: wrapped,
        random: Random(6),
      );
      final opened = openCloudSyncEnvelope(
        bucket: 'settings',
        gzipped: envelope,
        dataKey: key,
      );
      expect(utf8.decode(opened.plaintext), '{"v":1}');
      expect(peekCloudSyncWrappedKey(envelope), wrapped);
      final tampered = Uint8List.fromList(envelope)
        ..[envelope.length - 1] ^= 0x01;
      expect(
        () => openCloudSyncEnvelope(
          bucket: 'settings',
          gzipped: tampered,
          dataKey: key,
        ),
        throwsA(
          isA<CloudSyncCryptoException>().having(
            (error) => error.message,
            'message',
            '密文已被篡改或密钥不正确',
          ),
        ),
      );
    });

    test('sync secrets use their own prefix', () {
      expect(cloudSyncStorageKey('data_key'), 'wnacg.cloud_sync.v1.data_key');
      expect(
        cloudSyncStorageKey('data_key').startsWith('wnacg.account.session'),
        isFalse,
      );
    });

    test(
      'openCloudSyncEnvelope rejects oversized gzip payload during decode',
      () {
        final key = generateDataKey(random: Random(10));
        final bomb = Uint8List.fromList(
          gzip.encode(Uint8List(9 * 1024 * 1024)),
        );
        expect(
          () => openCloudSyncEnvelope(
            bucket: 'settings',
            gzipped: bomb,
            dataKey: key,
          ),
          throwsA(
            isA<CloudSyncCryptoException>().having(
              (error) => error.message,
              'message',
              '密文已被篡改或密钥不正确',
            ),
          ),
        );
      },
    );

    test(
      'sealCloudSyncEnvelope uses level-0 stored-block gzip and remains compatible with legacy level-6 envelopes',
      () {
        final key = generateDataKey(random: Random(101));
        final compressibleWrappedKey = Uint8List(4096);
        final plaintext = utf8.encode('{"v":1,"keys":{"k":{"value":"v"}}}');
        final sealed = sealCloudSyncEnvelope(
          bucket: 'settings',
          plaintext: plaintext,
          dataKey: key,
          wrappedKey: compressibleWrappedKey,
          random: Random(102),
        );

        // Standard RFC 1952 gzip header (1f 8b 08 00 ...) + stored-block
        // DEFLATE header (BTYPE bits 1..2 == 00).
        expect(sealed.length, greaterThan(10));
        expect(sealed[0], 0x1f);
        expect(sealed[1], 0x8b);
        expect(sealed[2], 0x08);
        expect((sealed[10] >> 1) & 0x03, 0);
        // Stored-block gzip must not compress the 4096-byte zero wrappedKey.
        expect(
          sealed.length,
          greaterThan(compressibleWrappedKey.length + plaintext.length + 48),
        );

        // Decodes cleanly with standard ZLibDecoder(gzip: true).
        final rawEnvelope = ZLibDecoder(gzip: true).convert(sealed);
        expect(utf8.decode(rawEnvelope.sublist(0, 4)), 'WNCS');

        // Also decodes via openCloudSyncEnvelope and peekCloudSyncWrappedKey.
        final opened = openCloudSyncEnvelope(
          bucket: 'settings',
          gzipped: sealed,
          dataKey: key,
        );
        expect(opened.plaintext, plaintext);
        expect(opened.wrappedKey, compressibleWrappedKey);
        expect(peekCloudSyncWrappedKey(sealed), compressibleWrappedKey);

        // Legacy level-6 gzip envelope produced by older clients still decodes.
        final legacyLevel6 = Uint8List.fromList(gzip.encode(rawEnvelope));
        expect(legacyLevel6.length, lessThan(sealed.length));
        final openedLegacy = openCloudSyncEnvelope(
          bucket: 'settings',
          gzipped: legacyLevel6,
          dataKey: key,
        );
        expect(openedLegacy.plaintext, plaintext);
        expect(openedLegacy.wrappedKey, compressibleWrappedKey);
        expect(peekCloudSyncWrappedKey(legacyLevel6), compressibleWrappedKey);
      },
    );

    test('pair code wrap uses version 2 salted PBKDF2 and rejects v1', () {
      final key = generateDataKey(random: Random(11));
      final first = wrapDataKeyForPairCode(
        dataKey: key,
        code: '123456',
        random: Random(12),
      );
      final second = wrapDataKeyForPairCode(
        dataKey: key,
        code: '123456',
        random: Random(13),
      );
      expect(first[0], 2);
      expect(first, isNot(second));
      expect(unwrapDataKeyForPairCode(wrapped: first, code: '123456'), key);
      final downgraded = Uint8List.fromList(first)..[0] = 1;
      expect(
        () => unwrapDataKeyForPairCode(wrapped: downgraded, code: '123456'),
        throwsA(
          isA<CloudSyncCryptoException>().having(
            (error) => error.message,
            'message',
            '配对数据已损坏',
          ),
        ),
      );
    });

    test(
      'AEAD round-trips empty, boundary, and multi-block payloads with empty and non-empty AAD and rejects single-bit tampering',
      () {
        final rng = Random(77);
        final key = generateDataKey(random: rng);
        final nonce12 = cloudSyncRandomBytes(12, random: rng);
        final nonce24 = cloudSyncRandomBytes(24, random: rng);
        const lengths = <int>[0, 1, 15, 16, 17, 63, 64, 65, 127, 128, 129, 513];
        final aads = <Uint8List?>[
          null,
          Uint8List(0),
          Uint8List.fromList(utf8.encode('a')),
          Uint8List.fromList(utf8.encode('0123456789abcdef')),
          Uint8List.fromList(utf8.encode('0123456789abcdef+')),
        ];

        for (final length in lengths) {
          final plaintext = Uint8List(length);
          for (var i = 0; i < length; i++) {
            plaintext[i] = (i * 37 + 13) & 0xff;
          }
          for (final aad in aads) {
            final sealed12 = aeadChaCha20Poly1305Encrypt(
              key: key,
              nonce: nonce12,
              plaintext: plaintext,
              aad: aad,
            );
            expect(sealed12.length, length + 16);
            expect(
              aeadChaCha20Poly1305Decrypt(
                key: key,
                nonce: nonce12,
                sealed: sealed12,
                aad: aad,
              ),
              plaintext,
            );

            final sealed24 = aeadXChaCha20Poly1305Encrypt(
              key: key,
              nonce: nonce24,
              plaintext: plaintext,
              aad: aad,
            );
            expect(sealed24.length, length + 16);
            expect(
              aeadXChaCha20Poly1305Decrypt(
                key: key,
                nonce: nonce24,
                sealed: sealed24,
                aad: aad,
              ),
              plaintext,
            );

            // Single-bit tag tamper must fail closed.
            final badTag = Uint8List.fromList(sealed24)
              ..[sealed24.length - 1] ^= 0x01;
            expect(
              () => aeadXChaCha20Poly1305Decrypt(
                key: key,
                nonce: nonce24,
                sealed: badTag,
                aad: aad,
              ),
              throwsA(isA<CloudSyncCryptoException>()),
            );

            // Single-bit ciphertext tamper must fail closed.
            if (length > 0) {
              final badCipher = Uint8List.fromList(sealed24)..[0] ^= 0x80;
              expect(
                () => aeadXChaCha20Poly1305Decrypt(
                  key: key,
                  nonce: nonce24,
                  sealed: badCipher,
                  aad: aad,
                ),
                throwsA(isA<CloudSyncCryptoException>()),
              );
            }
          }
        }
      },
    );

    test(
      'Poly1305 matches RFC 8439 vector and BigInt reference on carry-edge cases near 2^130 - 5',
      () {
        // RFC 8439 Section 2.5.2 test vector.
        final rfcKey = _hex(
          '85d6be7857556d337f4452fe42d506a8'
          '0103808afb0db2fd4abff6af4149f51b',
        );
        final rfcMsg = Uint8List.fromList(
          utf8.encode('Cryptographic Forum Research Group'),
        );
        expect(
          poly1305Mac(rfcMsg, rfcKey),
          _hex('a8061dc1305136c6c22b8baf0c0127a9'),
        );

        // Carry-edge cases near 2^130 - 5 and s overflow mod 2^128.
        final maxRMaxS = _hex(
          'ffffffffffffffffffffffffffffffff'
          'ffffffffffffffffffffffffffffffff',
        );
        final maxRZeroS = _hex(
          'ffffffffffffffffffffffffffffffff'
          '00000000000000000000000000000000',
        );
        final oneRMaxS = _hex(
          '01000000000000000000000000000000'
          'ffffffffffffffffffffffffffffffff',
        );
        final edgeMessages = <Uint8List>[
          Uint8List(0),
          Uint8List.fromList(List<int>.filled(16, 0xff)),
          Uint8List.fromList(List<int>.filled(32, 0xff)),
          Uint8List.fromList(List<int>.filled(64, 0xff)),
          // Crafted block where h = 2^130 - 5 after r=1 multiplication + carry:
          _hex(
            'fbffffffffffffffffffffffffffffff'
            'fbffffffffffffffffffffffffffffff'
            'fbffffffffffffffffffffffffffffff'
            'fbffffffffffffffffffffffffffffff',
          ),
          _hex(
            'fcffffffffffffffffffffffffffffff'
            'ffffffffffffffffffffffffffffffff'
            'ffffffffffffffffffffffffffffffff'
            'ffffffffffffffffffffffffffffffff',
          ),
          _hex(
            'faffffffffffffffffffffffffffffff'
            'ffffffffffffffffffffffffffffffff'
            'ffffffffffffffffffffffffffffffff'
            'ffffffffffffffffffffffffffffffff',
          ),
          Uint8List.fromList(
            List<int>.generate(47, (i) => (i * 19 + 7) & 0xff),
          ),
        ];

        for (final key in <Uint8List>[rfcKey, maxRMaxS, maxRZeroS, oneRMaxS]) {
          for (final msg in edgeMessages) {
            expect(poly1305Mac(msg, key), _referencePoly1305BigInt(msg, key));
          }
        }
      },
    );
  });

  group('buckets', () {
    test('exports eight buckets and keeps recommend feedback', () {
      final lists = encodeReadingList(<SharedWork>[
        const SharedWork(id: 3, title: 'listed'),
      ]);
      final properties = <String, String>{
        'host': 'https://www.wnacg.buzz',
        'window_width': '800',
        'showViewedMark': 'true',
        'viewLog_clean': '${1000 * 3600 * 24 * 7}',
        cloudSyncThemeLightKey: '{"seed":1}',
        cloudSyncRecommendKey: jsonEncode(<String, Object?>{
          'v': 2,
          'enabled': true,
          'activeStyleId': 'default',
          'styles': <Map<String, Object?>>[
            <String, Object?>{
              'id': 'default',
              'name': '综合',
              'at': 5,
              'feedback': <String, Object?>{
                '42': <String, Object?>{
                  'v': 1,
                  'tags': <String>['soft'],
                  'at': 9,
                },
              },
              'folder': <String, Object?>{
                'fid': 1,
                'name': 'fav',
                'ids': <int>[4, 5, 6],
                'whole': true,
                'ftags': <String, Object?>{
                  '4': <String>['cached'],
                },
              },
            },
            <String, Object?>{
              'id': 's1',
              'name': '速览',
              'at': 6,
              'folder': <String, Object?>{
                'fid': 2,
                'name': 'quick',
                'ids': <int>[8, 7],
                'whole': false,
                'ftags': <String, Object?>{
                  '8': <String>['skip'],
                },
              },
            },
          ],
          'at': 6,
          'seq': 2,
        }),
        cloudSyncListsKey: jsonEncode(<String, Object?>{
          'v': 1,
          'lists': <Map<String, String>>[
            <String, String>{'id': 'l1', 'name': 'mine', 'works': lists},
          ],
        }),
        cloudSyncListsMetaKey: jsonEncode(<String, Object?>{
          'v': 1,
          'lists': <String, Object?>{
            'l1': <String, Object?>{
              'works': <String, Object?>{
                '3': <String, Object?>{'owned': true},
              },
            },
          },
        }),
        cloudSyncShelfKey: jsonEncode(<String, Object?>{
          'v': 1,
          'items': <String, Object?>{
            '9': <String, Object?>{
              't': 'later',
              'tags': <String>['mark'],
              'at': 4,
            },
          },
        }),
        cloudSyncDiscoverEnabledKey: 'true',
        cloudSyncDiscoverUpdatesKey: jsonEncode(<String, Object?>{
          'v': 1,
          'rules': <Map<String, String>>[
            <String, String>{'id': 'u1', 'name': 'follow'},
          ],
        }),
        cloudSyncCreatorWatchKey: jsonEncode(<String, Object?>{
          'v': 1,
          'authors': <Map<String, Object?>>[
            <String, Object?>{
              'name': 'Ada',
              'aliases': <String>['A'],
            },
          ],
          'hits': <Map<String, Object?>>[
            <String, Object?>{'id': 9, 'title': 'hit', 'artist': 'Ada'},
          ],
        }),
        cloudSyncDiscoveryStateKey: jsonEncode(<String, Object?>{
          'v': 1,
          'seen': <int>[1],
          'dismissed': <int>[2],
        }),
      };
      final exported = exportCloudSyncBuckets(
        properties: properties,
        history: <CloudSyncHistoryRow>[
          const CloudSyncHistoryRow(id: 0, title: 'drop', page: 1, at: 9),
          const CloudSyncHistoryRow(id: 2, title: 'second', page: 3, at: 8),
        ],
        stamps: const CloudSyncStampBook(),
        nowMs: 1000,
        limits: const CloudSyncMergeLimits(maxHistory: 1),
      );
      expect(exported.buckets.keys, cloudSyncBucketNames.toSet());
      final settings = jsonEncode(exported.buckets['settings']);
      expect(settings.contains('host'), isFalse);
      expect(settings.contains('window_width'), isFalse);
      expect(settings.contains('showViewedMark'), isTrue);
      final clean =
          (exported.buckets['settings']!['keys'] as Map)['viewLog_clean'];
      expect((clean as Map)['clearsHistory'], isTrue);
      final recommend = jsonEncode(exported.buckets['recommend']);
      expect(recommend.contains('ftags'), isFalse);
      expect(recommend.contains('soft'), isTrue);
      expect(recommend.contains('"42"'), isTrue);
      final folder = exported.buckets['recommend_folder']!['styles'] as Map;
      expect(folder['default'], <String, Object?>{
        'ids': <int>[4, 5, 6],
        'fid': 1,
        'at': 0,
        'miss': 0,
        'whole': true,
      });
      expect(folder.containsKey('s1'), isFalse);
      expect(recommend.contains('"8"') || recommend.contains('8'), isTrue);
      final history = exported.buckets['history']!['items'] as List;
      expect(history, hasLength(1));
      expect((history.single as Map)['id'], 2);
      expect((history.single as Map).containsKey('cover'), isFalse);
      expect(exported.buckets['lists']!['lists'], isNotEmpty);
      expect(exported.buckets['shelf']!['items'], isNotEmpty);
      expect(exported.buckets['themes']!['light'], '{"seed":1}');
      expect(exported.buckets['discover']!['enabled'], isNotNull);

      final stored = materializeCloudSyncBuckets(
        currentProperties: properties,
        buckets: exported.buckets,
      );
      final roundTrip = jsonDecode(stored.properties[cloudSyncRecommendKey]!);
      final encoded = jsonEncode(roundTrip);
      expect(encoded.contains('soft'), isTrue);
      expect(encoded.contains('cached'), isTrue);
      expect(encoded.contains('4'), isTrue);
    });

    test('merges every bucket without dropping newer feedback', () {
      final localWorks = encodeReadingList(<SharedWork>[
        const SharedWork(id: 1, title: 'one'),
      ]);
      final remoteWorks = encodeReadingList(<SharedWork>[
        const SharedWork(id: 2, title: 'two'),
      ]);
      final settings = mergeCloudSyncBucket(
        'settings',
        <String, Object?>{
          'v': 1,
          'keys': <String, Object?>{
            'showViewedMark': <String, Object?>{'value': 'true', 'at': 10},
            'viewLog_clean': <String, Object?>{'value': '100', 'at': 10},
            'host': <String, Object?>{'value': 'nope', 'at': 99},
          },
        },
        <String, Object?>{
          'v': 1,
          'keys': <String, Object?>{
            'showViewedMark': <String, Object?>{'value': 'false', 'at': 10},
            'viewLog_clean': <String, Object?>{
              'value': '200',
              'at': 30,
              'clearsHistory': true,
            },
          },
        },
      );
      final keys = settings.document['keys'] as Map;
      expect((keys['showViewedMark'] as Map)['value'], 'true');
      expect((keys['viewLog_clean'] as Map)['value'], '200');
      expect((keys['viewLog_clean'] as Map)['clearsHistory'], isTrue);
      expect(keys.containsKey('host'), isFalse);
      expect(settings.viewLogCleanChanged, isTrue);
      expect(settings.warnings.single, cloudSyncViewLogCleanNotice);
      expect(cloudSyncViewLogCleanNotice, isNot(contains('viewLog_clean')));

      final themes = mergeCloudSyncBucket(
        'themes',
        <String, Object?>{'v': 1, 'at': 5, 'light': 'local'},
        <String, Object?>{'v': 1, 'at': 6, 'light': 'remote'},
      );
      expect(themes.document['light'], 'remote');

      final recommend = mergeCloudSyncBucket(
        'recommend',
        <String, Object?>{
          'v': 2,
          'enabled': true,
          'activeStyleId': 'default',
          'seq': 1,
          'styles': <Map<String, Object?>>[
            <String, Object?>{
              'id': 'default',
              'name': '综合',
              'at': 10,
              'feedback': <String, Object?>{
                '10': <String, Object?>{
                  'v': 1,
                  'tags': <String>['keep'],
                  'at': 200,
                },
              },
              'folder': <String, Object?>{
                'fid': 1,
                'name': 'old',
                'ids': <int>[1],
                'at': 1,
              },
            },
          ],
        },
        <String, Object?>{
          'v': 2,
          'enabled': true,
          'activeStyleId': 'default',
          'seq': 1,
          'styles': <Map<String, Object?>>[
            <String, Object?>{
              'id': 'default',
              'name': '综合',
              'at': 11,
              'feedback': <String, Object?>{
                '10': <String, Object?>{
                  'v': -1,
                  'tags': <String>['old'],
                  'at': 100,
                },
                '11': <String, Object?>{
                  'v': 1,
                  'tags': <String>['new'],
                  'at': 300,
                },
              },
              'imported': <String, Object?>{
                'ord': <String>['remote-tag'],
                'exc': <String>['skip'],
              },
              'folder': <String, Object?>{
                'fid': 1,
                'name': 'new',
                'ids': <int>[2],
                'at': 20,
                'ftags': <String, Object?>{
                  '2': <String>['gone'],
                },
              },
            },
            <String, Object?>{'id': 's9', 'name': '额外', 'at': 1},
          ],
        },
      );
      final feedback = _defaultFeedback(recommend.document);
      expect((feedback['10'] as Map)['v'], 1);
      expect((feedback['11'] as Map)['tags'], <String>['new']);
      final recommendJson = jsonEncode(recommend.document);
      expect(recommendJson.contains('ftags'), isFalse);
      expect(recommendJson.contains('remote-tag'), isTrue);
      final styles = recommend.document['styles'] as List;
      expect(
        styles.map((style) => (style as Map)['id']),
        containsAll(<String>['default', 's9']),
      );
      final folder =
          styles.cast<Map>().firstWhere(
                (style) => style['id'] == 'default',
              )['folder']
              as Map;
      expect(folder['ids'], <int>[2]);
      expect(folder['name'], 'new');

      final capped = mergeCloudSyncBucket(
        'recommend',
        <String, Object?>{
          'v': 2,
          'enabled': true,
          'activeStyleId': 'default',
          'seq': 2,
          'styles': <Map<String, Object?>>[
            <String, Object?>{'id': 'default', 'name': '综合', 'at': 1},
          ],
        },
        <String, Object?>{
          'v': 2,
          'enabled': true,
          'activeStyleId': 'default',
          'seq': 2,
          'styles': <Map<String, Object?>>[
            <String, Object?>{'id': 'default', 'name': '综合', 'at': 1},
            <String, Object?>{'id': 's1', 'name': '更多', 'at': 1},
          ],
        },
        limits: const CloudSyncMergeLimits(maxStyles: 1),
      );
      expect(capped.warnings.join('\n'), contains('上限'));

      final folders = mergeCloudSyncBucket(
        'recommend_folder',
        <String, Object?>{
          'v': 1,
          'styles': <String, Object?>{
            'default': <String, Object?>{
              'ids': <int>[3, 1],
              'fid': 10,
              'at': 100,
              'miss': 0,
              'whole': true,
            },
          },
        },
        <String, Object?>{
          'v': 1,
          'styles': <String, Object?>{
            'default': <String, Object?>{
              'ids': <int>[2, 1, 4],
              'fid': 10,
              'at': 200,
              'miss': 0,
              'whole': true,
            },
          },
        },
        limits: const CloudSyncMergeLimits(maxFolderIdsPerStyle: 2),
      );
      final mergedFolder =
          (folders.document['styles'] as Map)['default'] as Map;
      expect(mergedFolder['ids'], <int>[1, 2]);
      expect(mergedFolder['at'], 200);
      expect(folders.warnings, isNotEmpty);

      final listsResult = mergeCloudSyncBucket(
        'lists',
        <String, Object?>{
          'v': 1,
          'lists': <Map<String, String>>[
            <String, String>{'id': 'l1', 'name': 'mine', 'works': localWorks},
          ],
          'meta': <String, Object?>{
            'v': 1,
            'lists': <String, Object?>{
              'l1': <String, Object?>{
                'works': <String, Object?>{
                  '1': <String, Object?>{'owned': true},
                },
              },
            },
          },
        },
        <String, Object?>{
          'v': 1,
          'lists': <Map<String, String>>[
            <String, String>{
              'id': 'l1',
              'name': 'remote',
              'works': remoteWorks,
            },
            <String, String>{'id': 'l2', 'name': 'other', 'works': localWorks},
          ],
        },
      );
      final mergedLists = listsResult.document['lists'] as List;
      expect(mergedLists, hasLength(2));
      expect((mergedLists.first as Map)['name'], 'mine');
      final decodedWorks = decodeReadingList(
        (mergedLists.first as Map)['works'] as String,
      );
      expect(decodedWorks.map((work) => work.id), <int>[1, 2]);

      final shelf = mergeCloudSyncBucket(
        'shelf',
        <String, Object?>{
          'v': 1,
          'items': <String, Object?>{
            '9': <String, Object?>{
              't': 'local title',
              'tags': <String>['a'],
              'at': 5,
            },
          },
        },
        <String, Object?>{
          'v': 1,
          'items': <String, Object?>{
            '9': <String, Object?>{
              't': 'remote title',
              'tags': <String>['b'],
              'at': 8,
            },
          },
        },
      );
      final item = ((shelf.document['items'] as Map)['9'] as Map);
      expect(item['t'], 'remote title');
      expect(item['tags'], <String>['a', 'b']);
      expect(item['at'], 8);

      final history = mergeCloudSyncBucket(
        'history',
        <String, Object?>{
          'v': 1,
          'items': <Map<String, Object?>>[
            <String, Object?>{
              'id': 1,
              'title': 'local',
              'page': 1,
              'at': 10,
              'cover': 'secret',
              'favourite_id': 4,
            },
          ],
        },
        <String, Object?>{
          'v': 1,
          'items': <Map<String, Object?>>[
            <String, Object?>{'id': 1, 'title': 'older', 'page': 2, 'at': 9},
            <String, Object?>{'id': 2, 'title': 'remote', 'page': 0, 'at': 4},
          ],
        },
      );
      final rows = history.document['items'] as List;
      expect(jsonEncode(rows).contains('cover'), isFalse);
      expect(jsonEncode(rows).contains('favourite_id'), isFalse);
      expect((rows.first as Map)['title'], 'local');
      expect(rows, hasLength(2));
      final kept = mergeCloudSyncBucket(
        'history',
        history.document,
        <String, Object?>{'v': 1, 'items': <Object>[]},
      );
      expect(kept.document['items'], isNotEmpty);

      final discover = mergeCloudSyncBucket(
        'discover',
        <String, Object?>{
          'v': 1,
          'enabled': <String, Object?>{'value': 'true', 'at': 1},
          'rules': <String, Object?>{
            'updates': <String, Object?>{
              'v': 1,
              'rules': <Map<String, String>>[
                <String, String>{'id': 'u1', 'name': 'local'},
              ],
            },
          },
          'creators': <String, Object?>{
            'v': 1,
            'authors': <Map<String, Object?>>[
              <String, Object?>{
                'name': 'Ada',
                'aliases': <String>['a1'],
              },
            ],
            'hits': <Map<String, Object?>>[
              <String, Object?>{'id': 5, 'title': 'one', 'artist': 'Ada'},
            ],
          },
          'state': <String, Object?>{
            'v': 1,
            'seen': <int>[1, 2, 3],
            'dismissed': <int>[8],
          },
        },
        <String, Object?>{
          'v': 1,
          'enabled': <String, Object?>{'value': 'false', 'at': 2},
          'rules': <String, Object?>{
            'updates': <String, Object?>{
              'v': 1,
              'rules': <Map<String, String>>[
                <String, String>{'id': 'u1', 'name': 'remote'},
                <String, String>{'id': 'u2', 'name': 'added'},
              ],
            },
          },
          'creators': <String, Object?>{
            'v': 1,
            'authors': <Map<String, Object?>>[
              <String, Object?>{
                'name': 'ada',
                'aliases': <String>['a2'],
              },
              <String, Object?>{'name': 'Bea', 'aliases': <String>[]},
            ],
            'hits': <Map<String, Object?>>[
              <String, Object?>{
                'id': 5,
                'title': 'one',
                'artist': 'Ada',
                'seen': true,
              },
              <String, Object?>{'id': 6, 'title': 'drop', 'artist': 'Nobody'},
            ],
          },
          'state': <String, Object?>{
            'v': 1,
            'seen': <int>[4],
            'dismissed': <int>[9],
          },
        },
        limits: const CloudSyncMergeLimits(maxSeen: 3),
      );
      expect((discover.document['enabled'] as Map)['value'], 'false');
      final rules =
          (((discover.document['rules'] as Map)['updates'] as Map)['rules']
              as List);
      expect(rules.map((rule) => (rule as Map)['id']), <String>['u1', 'u2']);
      expect((rules.first as Map)['name'], 'local');
      final authors =
          ((discover.document['creators'] as Map)['authors'] as List);
      expect(authors, hasLength(2));
      expect((authors.first as Map)['aliases'], <String>['a1', 'a2']);
      final hits = ((discover.document['creators'] as Map)['hits'] as List);
      expect(hits, hasLength(1));
      expect((hits.single as Map)['seen'], isTrue);
      expect((discover.document['state'] as Map)['seen'], <int>[2, 3, 4]);
    });

    test('corrupt recommend JSON degrades only recommend buckets', () {
      final exported = exportCloudSyncBuckets(
        properties: <String, String>{
          'showViewedMark': 'true',
          cloudSyncRecommendKey: '{broken json',
        },
        history: const <CloudSyncHistoryRow>[
          CloudSyncHistoryRow(id: 7, title: 'ok', page: 1, at: 100),
        ],
        stamps: const CloudSyncStampBook(),
        nowMs: 1000,
      );
      expect(exported.bucketErrors['recommend'], isNotNull);
      expect(exported.bucketErrors['recommend_folder'], isNotNull);
      expect(
        cloudSyncBucketIsEmpty('settings', exported.buckets['settings']),
        isFalse,
      );
      expect(
        cloudSyncBucketIsEmpty('history', exported.buckets['history']),
        isFalse,
      );
      expect(
        cloudSyncBucketIsEmpty('recommend', exported.buckets['recommend']),
        isTrue,
      );
    });

    test(
      'shelf trim preserves exact jsonEncode boundaries, ordering, and tiny limits',
      () {
        final localItems = <String, Object?>{
          '101': <String, Object?>{
            't': 'ASCII "quoted" \\ title\nline2',
            'tags': <String>['a"b', 'c\\d'],
            'at': 300,
          },
          '102': <String, Object?>{
            't': '中文标题「稍后再看」— 日本語テスト',
            'tags': <String>['标记', '长标签"带引号"'],
            'at': 200,
          },
        };
        final remoteItems = <String, Object?>{
          '103': <String, Object?>{
            'rl': true,
            'la': 42,
            't': 'emoji / unicode テスト \\ "end"',
            'tags': <String>['x'],
            'at': 100,
          },
        };

        final rankedEntries = <MapEntry<String, Object?>>[
          MapEntry<String, Object?>('101', localItems['101']),
          MapEntry<String, Object?>('102', localItems['102']),
          MapEntry<String, Object?>('103', remoteItems['103']),
        ];

        int prefixLength(int count) {
          final map = <String, Object?>{
            for (var i = 0; i < count; i++)
              rankedEntries[i].key: rankedEntries[i].value,
          };
          return jsonEncode(<String, Object?>{'v': 1, 'items': map}).length;
        }

        for (var k = 1; k < rankedEntries.length; k++) {
          final exactLimit = prefixLength(k);
          final exactResult = mergeCloudSyncBucket(
            'shelf',
            <String, Object?>{'v': 1, 'items': localItems},
            <String, Object?>{'v': 1, 'items': remoteItems},
            limits: CloudSyncMergeLimits(maxShelfBytes: exactLimit),
          );
          final exactKept = exactResult.document['items'] as Map;
          expect(
            exactKept.keys.toList(),
            rankedEntries.take(k).map((entry) => entry.key).toList(),
          );
          expect(jsonEncode(exactResult.document).length, exactLimit);
          expect(exactResult.warnings, <String>['稍后再看超过 1MB，已去掉较早的标记']);

          final minusOneResult = mergeCloudSyncBucket(
            'shelf',
            <String, Object?>{'v': 1, 'items': localItems},
            <String, Object?>{'v': 1, 'items': remoteItems},
            limits: CloudSyncMergeLimits(maxShelfBytes: exactLimit - 1),
          );
          final minusOneKept = minusOneResult.document['items'] as Map;
          expect(
            minusOneKept.keys.toList(),
            rankedEntries.take(k - 1).map((entry) => entry.key).toList(),
          );
          expect(
            jsonEncode(minusOneResult.document).length,
            prefixLength(k - 1),
          );
          expect(
            jsonEncode(minusOneResult.document).length,
            lessThanOrEqualTo(exactLimit - 1),
          );
        }

        // A later smaller item must not be added after an earlier larger item exceeds the limit.
        final orderedLocal = <String, Object?>{
          '1': <String, Object?>{'t': 'first', 'at': 300},
          '2': <String, Object?>{'t': 'second-${'x' * 120}', 'at': 200},
        };
        final orderedRemote = <String, Object?>{
          '3': <String, Object?>{'t': 's', 'at': 100},
        };
        final firstAndThirdLength = jsonEncode(<String, Object?>{
          'v': 1,
          'items': <String, Object?>{
            '1': orderedLocal['1'],
            '3': orderedRemote['3'],
          },
        }).length;
        final orderedResult = mergeCloudSyncBucket(
          'shelf',
          <String, Object?>{'v': 1, 'items': orderedLocal},
          <String, Object?>{'v': 1, 'items': orderedRemote},
          limits: CloudSyncMergeLimits(maxShelfBytes: firstAndThirdLength + 10),
        );
        expect((orderedResult.document['items'] as Map).keys.toList(), <String>[
          '1',
        ]);

        // Tiny limit smaller than empty wrapper returns empty items map.
        final tinyResult = mergeCloudSyncBucket(
          'shelf',
          <String, Object?>{'v': 1, 'items': localItems},
          <String, Object?>{'v': 1, 'items': remoteItems},
          limits: const CloudSyncMergeLimits(maxShelfBytes: 5),
        );
        expect(tinyResult.document['items'], isEmpty);
        expect(tinyResult.warnings, <String>['稍后再看超过 1MB，已去掉较早的标记']);
      },
    );

    test(
      'lists trim preserves exact jsonEncode boundaries across ASCII, CJK, escaped chars, and WNACG1/WNACG3',
      () {
        int listsPayloadLength(Map<String, Object?> document) {
          return jsonEncode(<String, Object?>{
            'v': 1,
            'lists': document['lists'],
          }).length;
        }

        final list1Works = <SharedWork>[
          const SharedWork(id: 1, title: 'ASCII "quoted" \\ work 1'),
          const SharedWork(id: 2, title: 'ASCII work 2'),
        ];
        final list2Works = <SharedWork>[
          const SharedWork(id: 10, title: '中文作品一'),
          const SharedWork(id: 11, title: '日本語「作品二」'),
          const SharedWork(id: 12, title: '无域名作品三'),
          const SharedWork(
            id: 13,
            title: '跨站作品四',
            sourceHost: 'https://www.wnacg.buzz',
          ),
        ];
        final list3Works = <SharedWork>[
          const SharedWork(
            id: 20,
            title: '单作品清单',
            sourceHost: 'mirror.example',
          ),
        ];
        final list4Works = <SharedWork>[
          for (var i = 0; i < 8; i++)
            SharedWork(
              id: 30 + i,
              title: '跨站作品 #$i "引用" \\ 测试',
              sourceHost: i.isEven ? 'site-a.example' : 'site-b.example',
            ),
        ];

        final localDoc = <String, Object?>{
          'v': 1,
          'lists': <Map<String, String>>[
            <String, String>{
              'id': 'l1-ascii',
              'name': 'List "1" \\ ASCII',
              'works': encodeReadingList(list1Works),
            },
            <String, String>{
              'id': 'l2-cjk',
              'name': '清单「中文」\\ 混合',
              'works': encodeReadingList(list2Works),
            },
          ],
          'meta': <String, Object?>{
            'v': 1,
            'lists': <String, Object?>{
              'l1-ascii': <String, Object?>{
                'works': <String, Object?>{
                  '1': <String, Object?>{'owned': true},
                },
              },
              'l2-cjk': <String, Object?>{
                'works': <String, Object?>{
                  '10': <String, Object?>{'owned': true},
                },
              },
            },
          },
        };
        final remoteDoc = <String, Object?>{
          'v': 1,
          'lists': <Map<String, String>>[
            <String, String>{
              'id': 'l3-single',
              'name': '单作品',
              'works': encodeReadingList(list3Works),
            },
            <String, String>{
              'id': 'l4-v3',
              'name': '跨站列表',
              'works': encodeReadingList(list4Works),
            },
          ],
          'meta': <String, Object?>{
            'v': 1,
            'lists': <String, Object?>{
              'l3-single': <String, Object?>{
                'works': <String, Object?>{
                  '20': <String, Object?>{'owned': true},
                },
              },
              'l4-v3': <String, Object?>{
                'works': <String, Object?>{
                  '30': <String, Object?>{'owned': true},
                },
              },
            },
          },
        };

        // Case 1: Boundary inside list 4 (WNACG3:) - exact match for 4 works and off-by-one.
        final list4FourWorksDoc = <String, Object?>{
          'v': 1,
          'lists': <Map<String, String>>[
            ...(localDoc['lists'] as List<Map<String, String>>),
            (remoteDoc['lists'] as List<Map<String, String>>).first,
            <String, String>{
              'id': 'l4-v3',
              'name': '跨站列表',
              'works': encodeReadingList(list4Works.sublist(0, 4)),
            },
          ],
        };
        final exactFourLimit = jsonEncode(list4FourWorksDoc).length;
        final fourResult = mergeCloudSyncBucket(
          'lists',
          localDoc,
          remoteDoc,
          limits: CloudSyncMergeLimits(maxListChars: exactFourLimit),
        );
        final fourLists = (fourResult.document['lists'] as List).cast<Map>();
        expect(fourLists, hasLength(4));
        expect(
          decodeReadingList(fourLists.last['works'] as String).map((w) => w.id),
          <int>[30, 31, 32, 33],
        );
        expect(listsPayloadLength(fourResult.document), exactFourLimit);
        expect(fourResult.warnings, <String>['清单体积超过上限，已从末尾减掉作品']);

        final threeResult = mergeCloudSyncBucket(
          'lists',
          localDoc,
          remoteDoc,
          limits: CloudSyncMergeLimits(maxListChars: exactFourLimit - 1),
        );
        final threeLists = (threeResult.document['lists'] as List).cast<Map>();
        expect(threeLists, hasLength(4));
        expect(
          decodeReadingList(
            threeLists.last['works'] as String,
          ).map((w) => w.id),
          <int>[30, 31, 32],
        );
        expect(
          listsPayloadLength(threeResult.document),
          lessThanOrEqualTo(exactFourLimit - 1),
        );
        expect(threeResult.warnings, <String>['清单体积超过上限，已从末尾减掉作品']);

        // Case 2: Drop list 4 and single-work list 3, and trim list 2's trailing host work
        // so list 2 switches from WNACG3: to WNACG1:.
        final list2V1Encoded = encodeReadingList(list2Works.sublist(0, 3));
        expect(encodeReadingList(list2Works), startsWith('WNACG3:'));
        expect(list2V1Encoded, startsWith('WNACG1:'));
        final list2V1Limit = jsonEncode(<String, Object?>{
          'v': 1,
          'lists': <Map<String, String>>[
            (localDoc['lists'] as List<Map<String, String>>).first,
            <String, String>{
              'id': 'l2-cjk',
              'name': '清单「中文」\\ 混合',
              'works': list2V1Encoded,
            },
          ],
        }).length;
        final v1TransitionResult = mergeCloudSyncBucket(
          'lists',
          localDoc,
          remoteDoc,
          limits: CloudSyncMergeLimits(maxListChars: list2V1Limit),
        );
        final v1Lists = (v1TransitionResult.document['lists'] as List)
            .cast<Map>();
        expect(v1Lists.map((entry) => entry['id']), <String>[
          'l1-ascii',
          'l2-cjk',
        ]);
        expect(v1Lists.last['works'], startsWith('WNACG1:'));
        expect(
          decodeReadingList(v1Lists.last['works'] as String).map((w) => w.id),
          <int>[10, 11, 12],
        );
        expect(listsPayloadLength(v1TransitionResult.document), list2V1Limit);
        expect(v1TransitionResult.warnings, <String>['清单体积超过上限，已从末尾减掉作品']);
        final metaLists =
            (v1TransitionResult.document['meta'] as Map)['lists'] as Map;
        expect(metaLists.keys.toSet(), <String>{'l1-ascii', 'l2-cjk'});

        // Case 3: Tiny limit smaller than empty wrapper returns empty lists array.
        final tinyResult = mergeCloudSyncBucket(
          'lists',
          localDoc,
          remoteDoc,
          limits: const CloudSyncMergeLimits(maxListChars: 5),
        );
        expect(tinyResult.document['lists'], isEmpty);
        expect(tinyResult.warnings, <String>['清单体积超过上限，已从末尾减掉作品']);
      },
    );

    test(
      'structural copy preserves golden equivalence, mutation isolation, non-string keys, and v1/v2 stitching',
      () {
        // 1. Non-string map keys and mutation isolation in fresh-restore merge copy.
        final remoteHistoryInput = <String, Object?>{
          'v': 1,
          'items': <Map<Object?, Object?>>[
            <Object?, Object?>{
              'id': 11,
              'title': 'keep',
              'page': 2,
              'at': 500,
              'cover': 'drop-me',
              'favourite_id': 99,
              123: 'non-string-key',
            },
          ],
        };
        final freshHistory = mergeCloudSyncBucket(
          'history',
          null,
          remoteHistoryInput,
        );
        final freshItems = freshHistory.document['items'] as List<Object?>;
        final freshRow = freshItems.first as Map<String, Object?>;
        expect(freshRow['123'], 'non-string-key');
        freshRow['title'] = 'mutated';
        expect(
          ((remoteHistoryInput['items'] as List).first as Map)['title'],
          'keep',
        );

        // 2. History merge strips cover/favourite_id without mutating source maps.
        final mergedHistory = mergeCloudSyncBucket(
          'history',
          remoteHistoryInput,
          <String, Object?>{
            'v': 1,
            'items': <Map<String, Object?>>[
              <String, Object?>{'id': 12, 'title': 'two', 'page': 1, 'at': 400},
            ],
          },
        );
        expect(
          ((remoteHistoryInput['items'] as List).first as Map)['cover'],
          'drop-me',
        );
        expect(
          ((remoteHistoryInput['items'] as List).first as Map)['favourite_id'],
          99,
        );
        final mergedHistoryRows = mergedHistory.document['items'] as List;
        expect(mergedHistoryRows, hasLength(2));
        expect(jsonEncode(mergedHistoryRows), isNot(contains('cover')));
        expect(jsonEncode(mergedHistoryRows), isNot(contains('favourite_id')));

        // 3. Shelf merge mutation isolation for both verbatim and merged items.
        final localShelf = <String, Object?>{
          'v': 1,
          'items': <Object?, Object?>{
            1: <Object?, Object?>{
              't': 'only-local',
              'tags': <String>['l1'],
              'at': 10,
            },
            '2': <String, Object?>{
              't': 'shared-local',
              'tags': <String>['a'],
              'at': 20,
            },
          },
        };
        final remoteShelf = <String, Object?>{
          'v': 1,
          'items': <String, Object?>{
            '2': <String, Object?>{
              't': 'shared-remote',
              'tags': <String>['b'],
              'at': 30,
              'rl': true,
              'la': 5,
            },
            '3': <String, Object?>{
              't': 'only-remote',
              'tags': <String>['r1'],
              'at': 15,
            },
          },
        };
        final mergedShelf = mergeCloudSyncBucket(
          'shelf',
          localShelf,
          remoteShelf,
        );
        final shelfItems =
            mergedShelf.document['items'] as Map<String, Object?>;
        expect(shelfItems.keys.toSet(), <String>{'1', '2', '3'});
        expect((shelfItems['2'] as Map)['t'], 'shared-remote');
        expect((shelfItems['2'] as Map)['tags'], <String>['a', 'b']);
        ((shelfItems['1'] as Map)['tags'] as List).add('mutated');
        ((shelfItems['3'] as Map)['tags'] as List).add('mutated');
        expect(((localShelf['items'] as Map)[1] as Map)['tags'], <String>[
          'l1',
        ]);
        expect(((remoteShelf['items'] as Map)['3'] as Map)['tags'], <String>[
          'r1',
        ]);

        // 4. Recommend v1 and v2 split/stitch equivalence & mutation isolation.
        final v1Raw = jsonEncode(<String, Object?>{
          'v': 1,
          'enabled': true,
          'at': 50,
          'feedback': <String, Object?>{
            '7': <String, Object?>{
              'v': 1,
              'tags': <String>['t1'],
              'at': 55,
              'extra': 'drop',
            },
          },
          'imported': <String, Object?>{
            'ord': <String>['o1'],
            'exc': <String>['e1'],
            'at': 60,
          },
          'folder': <String, Object?>{
            'fid': 9,
            'name': 'f1',
            'whole': true,
            'ids': <int>[101, 102],
            'ftags': <String, Object?>{
              '101': <String>['cached'],
              '999': <String>['stale'],
            },
          },
        });
        final splitV1 = splitRecommendDocument(v1Raw);
        expect(splitV1.folderIds['default'], <int>[101, 102]);
        expect(jsonEncode(splitV1.document), isNot(contains('ftags')));
        expect(jsonEncode(splitV1.document), isNot(contains('extra')));
        final stitchedV1 =
            jsonDecode(
                  stitchRecommendProperty(
                    currentRaw: v1Raw,
                    recommend: splitV1.document,
                    folder: <String, Object?>{
                      'v': 1,
                      'styles': splitV1.folderIds,
                    },
                  ),
                )
                as Map<String, Object?>;
        expect(stitchedV1['v'], 1);
        final v1Folder = stitchedV1['folder'] as Map<String, Object?>;
        expect(v1Folder['ids'], <int>[101, 102]);
        expect((v1Folder['ftags'] as Map).keys.toSet(), <String>{'101'});

        final v2Raw = jsonEncode(<String, Object?>{
          'v': 2,
          'enabled': true,
          'activeStyleId': 's1',
          'at': 100,
          'seq': 3,
          'styles': <Map<String, Object?>>[
            <String, Object?>{
              'id': 'default',
              'name': '综合',
              'at': 100,
              'folder': <String, Object?>{
                'fid': 1,
                'name': 'fav',
                'whole': true,
                'ids': <int>[10, 20],
                'ftags': <String, Object?>{
                  '10': <String>['tag10'],
                  '99': <String>['drop99'],
                },
              },
            },
            <String, Object?>{
              'id': 's1',
              'name': '风格1',
              'at': 101,
              'folder': <String, Object?>{
                'fid': 2,
                'name': 'quick',
                'whole': false,
                'ids': <int>[30, 40],
                'ftags': <String, Object?>{
                  '30': <String>['tag30'],
                },
              },
            },
          ],
        });
        final splitV2 = splitRecommendDocument(v2Raw);
        expect(splitV2.folderIds, <String, List<int>>{
          'default': <int>[10, 20],
        });
        final stitchedV2 =
            jsonDecode(
                  stitchRecommendProperty(
                    currentRaw: v2Raw,
                    recommend: splitV2.document,
                    folder: <String, Object?>{
                      'v': 1,
                      'styles': splitV2.folderIds,
                    },
                  ),
                )
                as Map<String, Object?>;
        final stitchedStyles = stitchedV2['styles'] as List<Object?>;
        expect(stitchedStyles, hasLength(2));
        final stitchedDefaultFolder =
            (stitchedStyles[0] as Map)['folder'] as Map<String, Object?>;
        expect(stitchedDefaultFolder['ids'], <int>[10, 20]);
        expect((stitchedDefaultFolder['ftags'] as Map).keys.toSet(), <String>{
          '10',
        });
        final stitchedS1Folder =
            (stitchedStyles[1] as Map)['folder'] as Map<String, Object?>;
        expect(stitchedS1Folder['ids'], <int>[30, 40]);
        expect((stitchedS1Folder['ftags'] as Map).keys.toSet(), <String>{'30'});
      },
    );

    test(
      'stitchRecommendProperty and history extraction stay within tight performance budget on large inputs',
      () {
        final historyDoc = <String, Object?>{
          'v': 1,
          'items': <Map<String, Object?>>[
            for (var i = 1; i <= 10000; i++)
              <String, Object?>{
                'id': i,
                'title': 'Title $i',
                'page': i % 20,
                'at': 1700000000000 + i,
                'cover': 'https://example.invalid/$i.jpg',
              },
          ],
        };
        final recommendRaw = jsonEncode(<String, Object?>{
          'v': 2,
          'enabled': true,
          'activeStyleId': 'default',
          'at': 1700000000000,
          'seq': 9,
          'styles': <Map<String, Object?>>[
            for (var s = 0; s < 8; s++)
              <String, Object?>{
                'id': s == 0 ? 'default' : 's$s',
                'name': s == 0 ? '综合' : '风格$s',
                'at': 1700000000000 + s,
                'folder': <String, Object?>{
                  'fid': s + 1,
                  'name': 'fav$s',
                  'whole': true,
                  'ids': <int>[for (var i = 1; i <= 1000; i++) s * 10000 + i],
                  'ftags': <String, Object?>{
                    for (var i = 1; i <= 1000; i++)
                      '${s * 10000 + i}': <String>['t1', 't2'],
                  },
                },
              },
          ],
        });
        final split = splitRecommendDocument(recommendRaw);
        final folderBucket = <String, Object?>{
          'v': 1,
          'styles': split.folderIds,
        };

        // Warmup once, then measure.
        materializeCloudSyncBuckets(
          currentProperties: const <String, String>{},
          buckets: <String, Map<String, Object?>>{'history': historyDoc},
        );
        stitchRecommendProperty(
          currentRaw: recommendRaw,
          recommend: split.document,
          folder: folderBucket,
        );

        final swHistory = Stopwatch()..start();
        final materialized = materializeCloudSyncBuckets(
          currentProperties: const <String, String>{},
          buckets: <String, Map<String, Object?>>{'history': historyDoc},
        );
        swHistory.stop();
        expect(materialized.history, hasLength(10000));
        expect(
          swHistory.elapsedMilliseconds,
          lessThan(500),
          reason:
              '10,000-row history extraction should not regress to JSON round-trip cloning',
        );

        final swStitch = Stopwatch()..start();
        final stitched = stitchRecommendProperty(
          currentRaw: recommendRaw,
          recommend: split.document,
          folder: folderBucket,
        );
        swStitch.stop();
        expect(stitched, isNotEmpty);
        expect(
          swStitch.elapsedMilliseconds,
          lessThan(500),
          reason:
              '8-style recommend stitching should scale linearly without O(S^2) JSON cloning',
        );
      },
    );
  });

  group('client and scheduler', () {
    test('rejects non-https sync addresses', () {
      expect(
        () => validateCloudSyncBaseUrl('http://sync.example'),
        throwsA(isA<CloudSyncUrlException>()),
      );
      expect(
        () => CloudSyncClient(
          baseUrl: 'http://sync.example',
          httpClient: _RecordingClient(_FakeSyncServer()),
        ),
        throwsA(
          isA<CloudSyncUrlException>().having(
            (error) => error.message,
            'message',
            '同步服务地址必须使用 https://',
          ),
        ),
      );
      expect(
        () => validateCloudSyncBaseUrl('https://user:pass@sync.example'),
        throwsA(isA<CloudSyncUrlException>()),
      );
      expect(
        () => validateCloudSyncBaseUrl('https://sync.example/sync?x=1'),
        throwsA(isA<CloudSyncUrlException>()),
      );
    });

    test('debounces writes, stays quiet in the reader, and backs off', () {
      final clock = ManualCloudSyncClock(DateTime.utc(2026, 1, 1));
      final scheduler = CloudSyncScheduler(
        clock: clock,
        connectivity: const CloudSyncConnectivitySnapshot(onWifi: true),
      );
      scheduler.noteWrite('settings');
      clock.advance(const Duration(seconds: 44));
      expect(scheduler.dueBuckets(), isEmpty);
      clock.advance(const Duration(seconds: 1));
      expect(scheduler.dueBuckets(), <String>['settings']);
      scheduler.noteWrite('settings');
      expect(scheduler.dueBuckets(), isEmpty);
      clock.advance(const Duration(seconds: 45));
      CloudSyncActivity.enterReader();
      expect(scheduler.dueBuckets(), isEmpty);
      CloudSyncActivity.leaveReader();
      scheduler.noteFailure('settings');
      expect(scheduler.dueBuckets(), isEmpty);
      clock.advance(const Duration(minutes: 14));
      expect(scheduler.dueBuckets(), isEmpty);
      clock.advance(const Duration(minutes: 1));
      expect(scheduler.dueBuckets(), <String>['settings']);
    });

    test(
      'exportCloudSyncBuckets scoped to settings matches full export and preserves untouched stamps',
      () {
        final properties = <String, String>{
          'readerDirection': 'vertical',
          cloudSyncThemeModeKey: 'dark',
          cloudSyncThemeLightKey: '{"name":"light"}',
          cloudSyncDiscoverEnabledKey: 'true',
          cloudSyncRecommendKey: 'not-valid-json',
        };
        final history = <CloudSyncHistoryRow>[
          const CloudSyncHistoryRow(id: 1, title: 'Work 1', page: 5, at: 1000),
        ];
        const initialStamps = CloudSyncStampBook(
          settingsAt: <String, int>{'readerDirection': 100},
          settingsValues: <String, String>{'readerDirection': 'horizontal'},
          themesAt: 200,
          themeValues: <String, String>{
            'mode': 'light',
            'light': '',
            'dark': '',
            'customs': '',
          },
          discoverEnabledAt: 300,
          discoverEnabledValue: 'false',
        );

        final full = exportCloudSyncBuckets(
          properties: properties,
          history: history,
          stamps: initialStamps,
          nowMs: 5000,
        );
        final scoped = exportCloudSyncBuckets(
          properties: properties,
          history: const <CloudSyncHistoryRow>[],
          stamps: initialStamps,
          nowMs: 5000,
          bucketNames: const <String>{'settings'},
        );

        expect(scoped.buckets.keys, <String>['settings']);
        expect(scoped.buckets['settings'], full.buckets['settings']);
        expect(scoped.bucketErrors, isEmpty);
        expect(scoped.stamps.settingsAt, full.stamps.settingsAt);
        expect(scoped.stamps.settingsValues, full.stamps.settingsValues);
        // Untouched buckets preserve their prior stamps verbatim.
        expect(scoped.stamps.themesAt, 200);
        expect(scoped.stamps.themeValues, initialStamps.themeValues);
        expect(scoped.stamps.discoverEnabledAt, 300);
        expect(scoped.stamps.discoverEnabledValue, 'false');
      },
    );

    test(
      'flushAutomatic scopes local.read to due buckets and skips history',
      () async {
        final server = _FakeSyncServer();
        final local = _CountingLocalStore()
          ..properties['readerDirection'] = 'vertical'
          ..properties[cloudSyncThemeModeKey] = 'dark'
          ..history.add(
            const CloudSyncHistoryRow(id: 9, title: 'History', page: 1, at: 10),
          );
        final secrets = MemoryCloudSyncSecretStore();
        final clock = ManualCloudSyncClock(DateTime.utc(2026, 1, 1));
        final controller = CloudSyncController(
          local: local,
          secrets: secrets,
          clock: clock,
          connectivity: const CloudSyncConnectivitySnapshot(onWifi: false),
          loginReader: () async => const CloudSyncLogin(
            loggedIn: true,
            nicename: 'reader',
            origin: 'https://www.wnacg.buzz',
            cookie: _cookie,
          ),
          httpClient: _RecordingClient(server),
          cryptoWorker: const CloudSyncCryptoWorker.inline(),
          automatic: false,
        );
        await controller.load();
        await controller.setServerUrl('https://sync.example');
        await controller.setEnabled(true);
        await controller.confirmRecoverySaved();
        for (final name in cloudSyncBucketNames) {
          controller.scheduler.noteSuccess(name);
        }
        local.resetCounts();

        // Mark both settings and history dirty while off Wi-Fi so only
        // settings becomes due.
        controller.scheduler.noteWrite('settings');
        controller.scheduler.noteWrite('history');
        clock.advance(const Duration(seconds: 45));
        expect(controller.scheduler.dueBuckets(), <String>['settings']);

        await controller.flushAutomatic();
        expect(local.readCount, 1);
        expect(local.lastReadBuckets, <String>{'settings'});
      },
    );

    test(
      'cloud sync recommend split, merge, and stitch preserve imp for v1 and v2 and resolve conflicts by style at',
      () {
        // v1 round-trip with imp: false
        final v1Raw = jsonEncode(<String, Object?>{
          'v': 1,
          'enabled': true,
          'imp': false,
          'at': 1000,
        });
        final splitV1 = splitRecommendDocument(v1Raw);
        expect(splitV1.document['imp'], isFalse);
        final stitchedV1 =
            jsonDecode(
                  stitchRecommendProperty(
                    currentRaw: null,
                    recommend: splitV1.document,
                  ),
                )
                as Map<String, Object?>;
        expect(stitchedV1['imp'], isFalse);

        // v1 + v1 merge preserves imp from newer timestamp
        final mergedV1 = mergeCloudSyncBucket(
          'recommend',
          <String, Object?>{'v': 1, 'enabled': true, 'imp': false, 'at': 1000},
          <String, Object?>{'v': 1, 'enabled': true, 'imp': true, 'at': 2000},
        );
        expect(mergedV1.document['v'], 1);
        expect(mergedV1.document['imp'], isTrue);

        // v2 split, merge (conflict resolved by style at), and stitch
        final localV2Raw = jsonEncode(<String, Object?>{
          'v': 2,
          'enabled': true,
          'activeStyleId': 'default',
          'seq': 2,
          'styles': <Map<String, Object?>>[
            <String, Object?>{
              'id': 'default',
              'name': '综合',
              'imp': false,
              'at': 3000,
            },
            <String, Object?>{
              'id': 's1',
              'name': '纯爱',
              'imp': true,
              'at': 1000,
            },
          ],
        });
        final remoteV2Raw = jsonEncode(<String, Object?>{
          'v': 2,
          'enabled': true,
          'activeStyleId': 'default',
          'seq': 2,
          'styles': <Map<String, Object?>>[
            <String, Object?>{
              'id': 'default',
              'name': '综合',
              'imp': true,
              'at': 2000,
            },
            <String, Object?>{
              'id': 's1',
              'name': '纯爱',
              'imp': false,
              'at': 4000,
            },
          ],
        });

        final localSplit = splitRecommendDocument(localV2Raw);
        final remoteSplit = splitRecommendDocument(remoteV2Raw);
        final mergedV2 = mergeCloudSyncBucket(
          'recommend',
          localSplit.document,
          remoteSplit.document,
        );
        final stitchedV2 =
            jsonDecode(
                  stitchRecommendProperty(
                    currentRaw: localV2Raw,
                    recommend: mergedV2.document,
                  ),
                )
                as Map<String, Object?>;
        final styles = (stitchedV2['styles'] as List).cast<Map>();
        final byId = <String, Map>{
          for (final style in styles) style['id'] as String: style,
        };
        // default: local at 3000 > remote at 2000 => imp: false
        expect(byId['default']?['imp'], isFalse);
        // s1: remote at 4000 > local at 1000 => imp: false
        expect(byId['s1']?['imp'], isFalse);

        // v1 promoted into v2 during merge preserves v1 imp
        final promoted = mergeCloudSyncBucket('recommend', <String, Object?>{
          'v': 1,
          'enabled': true,
          'imp': false,
          'at': 5000,
        }, remoteSplit.document);
        final promotedStyles = (promoted.document['styles'] as List)
            .cast<Map>();
        final promotedDefault = promotedStyles.firstWhere(
          (s) => s['id'] == 'default',
        );
        expect(promotedDefault['imp'], isFalse);
      },
    );

    test('holds large buckets until wifi and battery allow them', () {
      final clock = ManualCloudSyncClock(DateTime.utc(2026, 1, 1));
      final cellular = CloudSyncScheduler(
        clock: clock,
        connectivity: const CloudSyncConnectivitySnapshot(onWifi: false),
      );
      cellular.noteWrite('history');
      cellular.noteWrite('settings');
      clock.advance(const Duration(seconds: 45));
      expect(cellular.dueBuckets(), <String>['settings']);
      expect(cellular.allowsUpload('history'), isFalse);
      expect(cellular.allowsUpload('recommend_folder'), isFalse);
      final low = CloudSyncScheduler(
        clock: clock,
        connectivity: const CloudSyncConnectivitySnapshot(
          onWifi: true,
          lowBattery: true,
        ),
      );
      expect(low.allowsUpload('history'), isFalse);
      expect(low.allowsUpload('settings'), isTrue);
    });

    test(
      'putBucket accepts metadata-only 200 response and detects sha256 mismatch',
      () async {
        final server = _FakeSyncServer();
        final client = CloudSyncClient(
          baseUrl: 'https://sync.example',
          httpClient: _RecordingClient(server),
          tokenReader: () async => 'sync-token-1',
        );
        final payload = Uint8List.fromList(utf8.encode('opaque-ciphertext'));
        final expectedSha = sha256.convert(payload).toString();

        final saved = await client.putBucket(
          name: 'settings',
          ciphertext: payload,
          ifMatch: 0,
        );
        expect(saved.rev, 1);
        expect(saved.ciphertext, payload);
        expect(saved.sha256, expectedSha);
        expect(saved.updatedAt, 1700000000000);

        server.putResponseSha256Override = '0' * 64;
        await expectLater(
          () => client.putBucket(
            name: 'settings',
            ciphertext: payload,
            ifMatch: 1,
          ),
          throwsA(
            isA<CloudSyncProtocolException>().having(
              (error) => error.message,
              'message',
              '云端密文校验失败',
            ),
          ),
        );
      },
    );

    test(
      'putBucket and getBucket offload wire codec via runner and preserve exact PUT JSON, 409, and metadata-only 200 fallback',
      () async {
        final server = _FakeSyncServer();
        var runnerCalls = 0;
        Future<R> countingRunner<Q, R>(
          R Function(Q message) callback,
          Q message,
        ) async {
          runnerCalls++;
          return callback(message);
        }

        final worker = CloudSyncCryptoWorker(runner: countingRunner);
        final client = CloudSyncClient(
          baseUrl: 'https://sync.example',
          httpClient: _RecordingClient(server),
          tokenReader: () async => 'sync-token-1',
          cryptoRunner: countingRunner,
        );

        // 1. Pre-encoded upload from CloudSyncCryptoWorker.sealDocument:
        //    putBucket skips encode task and only runs decode task (1 runner call).
        final key = generateDataKey(random: Random(71));
        final sealed = await worker.sealDocument(
          bucket: 'settings',
          document: <String, Object?>{'v': 1, 'showViewedMark': true},
          dataKey: key,
        );
        expect(sealed.ciphertext, isNotNull);
        expect(
          sealed.ciphertextSha256,
          sha256.convert(sealed.ciphertext!).toString(),
        );
        final expectedWireJson = jsonEncode(<String, Object?>{
          'sha256': sealed.ciphertextSha256,
          'ciphertext': base64Encode(sealed.ciphertext!),
        });
        expect(sealed.wireBodyBytes, utf8.encode(expectedWireJson));

        runnerCalls = 0;
        final savedPreEncoded = await client.putBucket(
          name: 'settings',
          ciphertext: sealed.ciphertext!,
          ifMatch: 0,
          ciphertextSha256: sealed.ciphertextSha256,
          wireBodyBytes: sealed.wireBodyBytes,
        );
        expect(runnerCalls, 1);
        expect(server.calls.last.body, expectedWireJson);
        expect(savedPreEncoded.rev, 1);
        expect(savedPreEncoded.ciphertext, sealed.ciphertext);
        expect(savedPreEncoded.sha256, sealed.ciphertextSha256);

        // 2. Fallback putBucket without pre-encoded bytes invokes runner twice
        //    (1 encode + 1 decode) and sends identical wire JSON.
        final rawPayload = Uint8List.fromList(utf8.encode('raw-fallback-blob'));
        final rawSha = sha256.convert(rawPayload).toString();
        final expectedRawWireJson = jsonEncode(<String, Object?>{
          'sha256': rawSha,
          'ciphertext': base64Encode(rawPayload),
        });
        runnerCalls = 0;
        final savedRaw = await client.putBucket(
          name: 'themes',
          ciphertext: rawPayload,
          ifMatch: 0,
        );
        expect(runnerCalls, 2);
        expect(server.calls.last.body, expectedRawWireJson);
        expect(savedRaw.rev, 1);
        expect(savedRaw.ciphertext, rawPayload);
        expect(savedRaw.sha256, rawSha);

        // 3. 409 conflict decoding runs through runner and returns remote bucket.
        runnerCalls = 0;
        await expectLater(
          () => client.putBucket(
            name: 'settings',
            ciphertext: sealed.ciphertext!,
            ifMatch: 0,
            ciphertextSha256: sealed.ciphertextSha256,
            wireBodyBytes: sealed.wireBodyBytes,
          ),
          throwsA(
            isA<CloudSyncConflict>()
                .having((c) => c.remote.rev, 'rev', 1)
                .having(
                  (c) => c.remote.ciphertext,
                  'ciphertext',
                  sealed.ciphertext,
                )
                .having(
                  (c) => c.remote.sha256,
                  'sha256',
                  sealed.ciphertextSha256,
                ),
          ),
        );
        expect(runnerCalls, 1);

        // 4. getBucket 200 decodes via runner; 404 returns null with 0 runner calls.
        runnerCalls = 0;
        final fetched = await client.getBucket('settings');
        expect(runnerCalls, 1);
        expect(fetched, isNotNull);
        expect(fetched!.rev, 1);
        expect(fetched.ciphertext, sealed.ciphertext);
        expect(fetched.sha256, sealed.ciphertextSha256);

        runnerCalls = 0;
        expect(await client.getBucket('history'), isNull);
        expect(runnerCalls, 0);
      },
    );

    test(
      'getBucket and putBucket preserve CloudSyncProtocolException messages across real isolate boundary',
      () async {
        Future<void> expectGetError(
          http.Client httpClient,
          String expectedMessage,
        ) async {
          final client = CloudSyncClient(
            baseUrl: 'https://sync.example',
            httpClient: httpClient,
            tokenReader: () async => 'sync-token-1',
          );
          await expectLater(
            () => client.getBucket('settings'),
            throwsA(
              isA<CloudSyncProtocolException>().having(
                (error) => error.message,
                'message',
                expectedMessage,
              ),
            ),
          );
        }

        // Invalid JSON
        await expectGetError(
          _FixedResponseClient(200, '{not-json'),
          '同步服务返回了无法读取的内容',
        );
        // Missing rev
        await expectGetError(
          _FixedResponseClient(
            200,
            jsonEncode(<String, Object?>{
              'ciphertext': base64Encode(<int>[1]),
            }),
          ),
          '同步服务没有返回修订号',
        );
        // Invalid base64
        await expectGetError(
          _FixedResponseClient(
            200,
            jsonEncode(<String, Object?>{'rev': 1, 'ciphertext': '%%%bad%%%'}),
          ),
          '云端密文无法读取',
        );
        // Empty ciphertext
        await expectGetError(
          _FixedResponseClient(
            200,
            jsonEncode(<String, Object?>{'rev': 1, 'ciphertext': ''}),
          ),
          '云端密文为空',
        );
        // SHA-256 mismatch
        await expectGetError(
          _FixedResponseClient(
            200,
            jsonEncode(<String, Object?>{
              'rev': 1,
              'ciphertext': base64Encode(utf8.encode('hello')),
              'sha256': '0' * 64,
            }),
          ),
          '云端密文校验失败',
        );
      },
    );
  });

  group('controller', () {
    test('merges a 409 and retries with the new revision', () async {
      final rig = _Rig();
      rig.local.properties[cloudSyncRecommendKey] = _recommend(
        <String, Object?>{
          '10': <String, Object?>{
            'v': 1,
            'tags': <String>['keep'],
            'at': 200,
          },
        },
      );
      await rig.enable();
      final code = rig.controller.recoveryCode!;
      await rig.controller.confirmRecoverySaved();
      final key = _dataKey(rig.secrets);
      rig.server.buckets['recommend'] = _Stored(
        7,
        sealCloudSyncEnvelope(
          bucket: 'recommend',
          plaintext: utf8.encode(
            _recommend(<String, Object?>{
              '10': <String, Object?>{
                'v': -1,
                'tags': <String>['old'],
                'at': 100,
              },
              '11': <String, Object?>{
                'v': 1,
                'tags': <String>['new'],
                'at': 300,
              },
            }),
          ),
          dataKey: key,
          wrappedKey: _wrapped(rig.secrets),
          random: Random(8),
        ),
      );
      _setRev(rig.local, 'recommend', 3);
      await rig.controller.load();
      await rig.controller.syncNow();
      final puts = rig.server.calls
          .where(
            (call) => call.method == 'PUT' && call.path.endsWith('/recommend'),
          )
          .toList();
      // Pull-before-push fetches remote rev 7 and merges before pushing with If-Match: 7.
      expect(puts.map((call) => call.ifMatch), <String>['7']);
      expect(puts.last.authorization, 'Bearer sync-token-1');
      final session = rig.server.calls.singleWhere(
        (call) => call.method == 'POST' && call.path.endsWith('/v1/session'),
      );
      expect(session.authorization, isNull);
      expect(session.body.contains(_cookie), isTrue);
      expect(session.body.contains('password'), isFalse);
      _expectCookieAbsent(rig);
      expect(
        rig.local.properties[cloudSyncDeviceMetaKey]!.contains(code),
        isFalse,
      );
      final uploaded =
          jsonDecode(
                utf8.decode(
                  openCloudSyncEnvelope(
                    bucket: 'recommend',
                    gzipped: rig.server.buckets['recommend']!.bytes,
                    dataKey: key,
                  ).plaintext,
                ),
              )
              as Map<String, dynamic>;
      final feedback = _defaultFeedback(uploaded.cast<String, Object?>());
      expect((feedback['10'] as Map)['v'], 1);
      expect(feedback.containsKey('11'), isTrue);
      expect(rig.controller.error, isNull);
      expect(rig.controller.message, '同步已完成');
    });

    test('stops after two automatic conflict retries', () async {
      final rig = _Rig();
      rig.local.properties[cloudSyncRecommendKey] = _recommend(
        <String, Object?>{
          '10': <String, Object?>{
            'v': 1,
            'tags': <String>['keep'],
            'at': 200,
          },
        },
      );
      await rig.enable();
      await rig.controller.confirmRecoverySaved();
      rig.server.alwaysConflict = true;
      rig.server.buckets['recommend'] = _Stored(
        7,
        sealCloudSyncEnvelope(
          bucket: 'recommend',
          plaintext: utf8.encode(
            _recommend(<String, Object?>{
              '11': <String, Object?>{
                'v': 1,
                'tags': <String>['extra'],
                'at': 1,
              },
            }),
          ),
          dataKey: _dataKey(rig.secrets),
          random: Random(8),
        ),
      );
      _setRev(rig.local, 'recommend', 3);
      await rig.controller.load();
      await rig.controller.syncNow();
      final puts = rig.server.calls.where((call) => call.method == 'PUT');
      expect(puts, hasLength(3));
      expect(rig.controller.error, '连续冲突已停止，本地修改还在');
      expect(rig.local.properties[cloudSyncRecommendKey], contains('keep'));
    });

    test('debounces automatic flush and backs off after a failure', () async {
      final rig = _Rig();
      rig.local.properties['showViewedMark'] = 'true';
      await rig.enable();
      await rig.controller.confirmRecoverySaved();
      await rig.controller.flushAutomatic();
      expect(rig.server.calls.where((call) => call.method == 'PUT'), isEmpty);
      rig.clock.advance(const Duration(seconds: 44));
      await rig.controller.flushAutomatic();
      expect(rig.server.calls.where((call) => call.method == 'PUT'), isEmpty);
      rig.clock.advance(const Duration(seconds: 1));
      CloudSyncActivity.enterReader();
      await rig.controller.flushAutomatic();
      expect(rig.server.calls.where((call) => call.method == 'PUT'), isEmpty);
      CloudSyncActivity.leaveReader();
      await rig.controller.flushAutomatic();
      expect(
        rig.server.calls.where((call) => call.method == 'PUT'),
        hasLength(1),
      );
      rig.local.properties['showViewedMark'] = 'false';
      rig.controller.scheduler.noteWrite('settings');
      rig.clock.advance(const Duration(seconds: 45));
      rig.server.failPuts = 1;
      await rig.controller.flushAutomatic();
      expect(
        rig.server.calls.where((call) => call.method == 'PUT'),
        hasLength(2),
      );
      rig.clock.advance(const Duration(minutes: 14));
      await rig.controller.flushAutomatic();
      expect(
        rig.server.calls.where((call) => call.method == 'PUT'),
        hasLength(2),
      );
      rig.clock.advance(const Duration(minutes: 1));
      await rig.controller.flushAutomatic();
      expect(
        rig.server.calls.where((call) => call.method == 'PUT'),
        hasLength(3),
      );
    });

    test(
      'skips large buckets off wifi and can restore with the recovery code',
      () async {
        final rig = _Rig(onWifi: false);
        rig.local.properties['showViewedMark'] = 'true';
        rig.local.history.add(
          const CloudSyncHistoryRow(id: 15, title: 'read', page: 2, at: 50),
        );
        await rig.enable();
        final code = rig.controller.recoveryCode!;
        await rig.controller.confirmRecoverySaved();
        await rig.controller.syncNow();
        expect(rig.server.buckets.containsKey('settings'), isTrue);
        expect(rig.server.buckets.containsKey('history'), isFalse);
        expect(
          rig.controller.buckets
              .firstWhere((bucket) => bucket.name == 'history')
              .detail,
          '等待 Wi-Fi 且电量充足后再同步',
        );
        final other = _Rig(server: rig.server);
        await other.controller.load();
        await other.controller.setServerUrl('https://sync.example');
        await other.controller.restoreWithRecoveryCode(code);
        expect(other.local.properties['showViewedMark'], 'true');
        expect(
          other.secrets.values.values.join('\n').contains(_cookie),
          isFalse,
        );
        expect(other.controller.message, '已用恢复码解开云端数据');
      },
    );

    test('pairs a second device and sign-out keeps reading data', () async {
      final rig = _Rig();
      rig.local.properties[cloudSyncRecommendKey] = _recommend(
        <String, Object?>{
          '10': <String, Object?>{
            'v': 1,
            'tags': <String>['keep'],
            'at': 5,
          },
        },
      );
      await rig.enable();
      await rig.controller.confirmRecoverySaved();
      await rig.controller.syncNow();
      await rig.controller.showPairCode();
      expect(rig.controller.pairCode, '654321');
      final other = _Rig(server: rig.server);
      await other.controller.load();
      await other.controller.setServerUrl('https://sync.example');
      await other.controller.joinWithPairCode('654321');
      expect(other.local.properties[cloudSyncRecommendKey], contains('keep'));
      rig.server.failDelete = true;
      await rig.controller.signOut();
      expect(rig.controller.message, '云端会话没有删掉，本机同步凭证已清除');
      expect(rig.secrets.values, isEmpty);
      expect(rig.local.properties[cloudSyncRecommendKey], contains('keep'));
      expect(rig.local.properties['showViewedMark'], isNull);
    });

    test(
      'corrupt recommend JSON does not block syncing other buckets',
      () async {
        final rig = _Rig();
        rig.local.properties['showViewedMark'] = 'true';
        rig.local.properties[cloudSyncRecommendKey] = '{not valid json';
        await rig.enable();
        await rig.controller.confirmRecoverySaved();
        await rig.controller.syncNow();
        expect(rig.server.buckets.containsKey('settings'), isTrue);
        expect(rig.server.buckets.containsKey('recommend'), isFalse);
        final recStatus = rig.controller.buckets.firstWhere(
          (bucket) => bucket.name == 'recommend',
        );
        expect(recStatus.state, 'error');
      },
    );

    test(
      'flushAutomatic is single-flight while a push is in progress',
      () async {
        final rig = _Rig();
        rig.local.properties['showViewedMark'] = 'true';
        final gate = Completer<void>();
        rig.server.putGate = gate;
        await rig.enable();
        await rig.controller.confirmRecoverySaved();
        rig.clock.advance(const Duration(seconds: 45));
        final first = rig.controller.flushAutomatic();
        await Future<void>.delayed(Duration.zero);
        final second = rig.controller.flushAutomatic();
        await Future<void>.delayed(Duration.zero);
        gate.complete();
        await Future.wait(<Future<void>>[first, second]);
        final puts = rig.server.calls.where((call) => call.method == 'PUT');
        expect(puts, hasLength(1));
      },
    );

    test(
      'flushAutomatic sanitizes domain and unexpected errors instead of storing raw exception strings',
      () async {
        final rig = _Rig();
        rig.local.properties['showViewedMark'] = 'true';
        await rig.enable();
        await rig.controller.confirmRecoverySaved();

        rig.clock.advance(const Duration(seconds: 45));
        rig.server.failPuts = 1;
        await rig.controller.flushAutomatic();
        final domainError = rig.controller.buckets
            .firstWhere((bucket) => bucket.name == 'settings')
            .detail;
        expect(domainError, '同步服务返回 500');
        expect(domainError, isNot(contains('CloudSyncProtocolException')));

        rig.clock.advance(const Duration(minutes: 15));
        rig.local.throwOnRead = StateError('raw local storage failure');
        await rig.controller.flushAutomatic();
        final unexpectedError = rig.controller.buckets
            .firstWhere((bucket) => bucket.name == 'settings')
            .detail;
        expect(unexpectedError, '同步没有完成');
        expect(unexpectedError, isNot(contains('StateError')));
        expect(unexpectedError, isNot(contains('raw local storage failure')));

        // Also verify outer catch path when _requireReadyConfig throws unexpectedly.
        final brokenRig = _Rig(
          loginReader: () async => throw StateError('unexpected login error'),
        );
        await brokenRig.secrets.write(
          cloudSyncDataKeyName,
          base64Encode(generateDataKey()),
        );
        brokenRig.controller.loggedIn = true;
        brokenRig.controller.serverUrl = 'https://sync.example';
        brokenRig.controller.enabled = true;
        brokenRig.controller.scheduler.noteWrite(
          'settings',
          at: brokenRig.clock.now(),
        );
        brokenRig.clock.advance(const Duration(seconds: 45));
        await brokenRig.controller.flushAutomatic();
        final outerError = brokenRig.controller.buckets
            .firstWhere((bucket) => bucket.name == 'settings')
            .detail;
        expect(outerError, '同步没有完成');
        expect(outerError, isNot(contains('unexpected login error')));
      },
    );

    test(
      'syncNow reads local once, uses one HTTP client lifecycle, and persists metadata once across 8 buckets',
      () async {
        final local = _CountingLocalStore();
        _populateAllEightBuckets(local);
        final server = _FakeSyncServer();
        var createdClients = 0;
        var closedClients = 0;
        final controller = CloudSyncController(
          secrets: MemoryCloudSyncSecretStore(),
          local: local,
          clock: ManualCloudSyncClock(DateTime.utc(2026, 1, 1)),
          connectivity: const CloudSyncConnectivitySnapshot(onWifi: true),
          loginReader: () async => const CloudSyncLogin(
            loggedIn: true,
            nicename: 'reader',
            origin: 'https://www.wnacg.buzz',
            cookie: _cookie,
          ),
          httpClientFactory: () {
            createdClients++;
            return _TrackingClient(server, onClose: () => closedClients++);
          },
          cryptoWorker: const CloudSyncCryptoWorker.inline(),
        );
        await controller.load();
        await controller.setServerUrl('https://sync.example');
        await controller.setEnabled(true);
        await controller.confirmRecoverySaved();

        local.resetCounts();
        createdClients = 0;
        closedClients = 0;

        await controller.syncNow();

        expect(controller.error, isNull);
        expect(controller.message, '同步已完成');
        expect(server.buckets.keys.toSet(), cloudSyncBucketNames.toSet());
        expect(local.readCount, 1);
        expect(local.metaWriteCount, 1);
        expect(createdClients, 1);
        expect(closedClients, 1);
      },
    );

    test(
      'flushAutomatic and restoreFromCloud batch reads, client lifecycle, and metadata writes',
      () async {
        final local = _CountingLocalStore();
        _populateAllEightBuckets(local);
        final clock = ManualCloudSyncClock(DateTime.utc(2026, 1, 1));
        final server = _FakeSyncServer();
        var createdClients = 0;
        var closedClients = 0;
        final controller = CloudSyncController(
          secrets: MemoryCloudSyncSecretStore(),
          local: local,
          clock: clock,
          connectivity: const CloudSyncConnectivitySnapshot(onWifi: true),
          loginReader: () async => const CloudSyncLogin(
            loggedIn: true,
            nicename: 'reader',
            origin: 'https://www.wnacg.buzz',
            cookie: _cookie,
          ),
          httpClientFactory: () {
            createdClients++;
            return _TrackingClient(server, onClose: () => closedClients++);
          },
          cryptoWorker: const CloudSyncCryptoWorker.inline(),
        );
        await controller.load();
        await controller.setServerUrl('https://sync.example');
        await controller.setEnabled(true);
        await controller.confirmRecoverySaved();

        clock.advance(const Duration(seconds: 45));
        local.resetCounts();
        createdClients = 0;
        closedClients = 0;

        await controller.flushAutomatic();

        expect(server.buckets.keys.toSet(), cloudSyncBucketNames.toSet());
        expect(local.readCount, 1);
        expect(local.metaWriteCount, 1);
        expect(createdClients, 1);
        expect(closedClients, 1);

        local.resetCounts();
        createdClients = 0;
        closedClients = 0;

        await controller.restoreFromCloud();

        expect(controller.error, isNull);
        expect(controller.message, '已从云端合并到本机');
        expect(local.readCount, 1);
        expect(local.metaWriteCount, 1);
        expect(createdClients, 1);
        expect(closedClients, 1);
      },
    );

    test(
      'syncNow persists metadata for earlier buckets when a later bucket fails',
      () async {
        final local = _CountingLocalStore();
        _populateAllEightBuckets(local);
        final server = _FakeSyncServer()..failPutBucket = 'recommend';
        final controller = CloudSyncController(
          secrets: MemoryCloudSyncSecretStore(),
          local: local,
          clock: ManualCloudSyncClock(DateTime.utc(2026, 1, 1)),
          connectivity: const CloudSyncConnectivitySnapshot(onWifi: true),
          loginReader: () async => const CloudSyncLogin(
            loggedIn: true,
            nicename: 'reader',
            origin: 'https://www.wnacg.buzz',
            cookie: _cookie,
          ),
          httpClient: _RecordingClient(server),
          cryptoWorker: const CloudSyncCryptoWorker.inline(),
        );
        await controller.load();
        await controller.setServerUrl('https://sync.example');
        await controller.setEnabled(true);
        await controller.confirmRecoverySaved();

        local.resetCounts();
        await controller.syncNow();

        expect(controller.error, isNotNull);
        expect(local.readCount, 1);
        expect(local.metaWriteCount, 1);
        final meta = decodeCloudSyncMeta(
          local.properties[cloudSyncDeviceMetaKey],
        );
        final revs = meta['revs'] as Map<String, Object?>;
        final digests = meta['digests'] as Map<String, Object?>;
        final syncedAt = meta['syncedAt'] as Map<String, Object?>;
        expect(revs['settings'], 1);
        expect(revs['themes'], 1);
        expect(digests['settings'], isA<String>());
        expect(digests['themes'], isA<String>());
        expect(syncedAt['settings'], isA<int>());
        expect(syncedAt['themes'], isA<int>());
        expect(revs.containsKey('recommend'), isFalse);
      },
    );

    test(
      'flushAutomatic persists metadata for succeeded buckets and errors for failed buckets in one write',
      () async {
        final local = _CountingLocalStore();
        _populateAllEightBuckets(local);
        final clock = ManualCloudSyncClock(DateTime.utc(2026, 1, 1));
        final server = _FakeSyncServer()..failPutBucket = 'recommend';
        final controller = CloudSyncController(
          secrets: MemoryCloudSyncSecretStore(),
          local: local,
          clock: clock,
          connectivity: const CloudSyncConnectivitySnapshot(onWifi: true),
          loginReader: () async => const CloudSyncLogin(
            loggedIn: true,
            nicename: 'reader',
            origin: 'https://www.wnacg.buzz',
            cookie: _cookie,
          ),
          httpClient: _RecordingClient(server),
          cryptoWorker: const CloudSyncCryptoWorker.inline(),
        );
        await controller.load();
        await controller.setServerUrl('https://sync.example');
        await controller.setEnabled(true);
        await controller.confirmRecoverySaved();

        clock.advance(const Duration(seconds: 45));
        local.resetCounts();
        await controller.flushAutomatic();

        expect(local.readCount, 1);
        expect(local.metaWriteCount, 1);
        final meta = decodeCloudSyncMeta(
          local.properties[cloudSyncDeviceMetaKey],
        );
        final revs = meta['revs'] as Map<String, Object?>;
        final errors = meta['errors'] as Map<String, Object?>;
        expect(revs['settings'], 1);
        expect(revs['themes'], 1);
        expect(revs['history'], 1);
        expect(revs.containsKey('recommend'), isFalse);
        expect(errors['recommend'], isA<String>());
      },
    );

    test(
      'syncNow and restoreFromCloud batch crypto runner calls and read session token once per cycle',
      () async {
        final local = _CountingLocalStore();
        _populateAllEightBuckets(local);
        final secrets = _CountingSecretStore();
        final server = _FakeSyncServer();
        var runnerCalls = 0;
        final worker = CloudSyncCryptoWorker(
          runner: <Q, R>(R Function(Q message) callback, Q message) async {
            runnerCalls++;
            return callback(message);
          },
        );
        final controller = CloudSyncController(
          secrets: secrets,
          local: local,
          clock: ManualCloudSyncClock(DateTime.utc(2026, 1, 1)),
          connectivity: const CloudSyncConnectivitySnapshot(onWifi: true),
          loginReader: () async => const CloudSyncLogin(
            loggedIn: true,
            nicename: 'reader',
            origin: 'https://www.wnacg.buzz',
            cookie: _cookie,
          ),
          httpClient: _RecordingClient(server),
          cryptoWorker: worker,
        );
        await controller.load();
        await controller.setServerUrl('https://sync.example');
        await controller.setEnabled(true);
        await controller.confirmRecoverySaved();

        // First syncNow (obtains session token and pushes all 8 buckets):
        // 1 batched sealDocuments call (pre-encodes wire bodies) + 8 putBucket response decodes.
        runnerCalls = 0;
        secrets.resetCounts();
        await controller.syncNow();
        expect(controller.error, isNull);
        expect(server.buckets.keys.toSet(), cloudSyncBucketNames.toSet());
        expect(runnerCalls, 9);
        expect(secrets.readCounts[cloudSyncTokenName], 1);

        // Second syncNow with existing token and 1 modified bucket:
        // 8 rev-check getBucket response decodes (0 decryptions since revs match)
        // + 1 batched sealDocuments call + 1 putBucket response decode.
        local.properties['showViewedMark'] = 'false';
        runnerCalls = 0;
        secrets.resetCounts();
        await controller.syncNow();
        expect(controller.error, isNull);
        expect(runnerCalls, 10);
        expect(secrets.readCounts[cloudSyncTokenName], 1);

        // restoreFromCloud with uploadMerged=true:
        // 8 getBucket response decodes + 1 open batch + 1 seal batch (digest-skipped), 0 PUTs, 1 token read.
        runnerCalls = 0;
        secrets.resetCounts();
        final putsBeforeRestore = server.calls
            .where((call) => call.method == 'PUT')
            .length;
        final revsBeforeRestore = <String, int>{
          for (final entry in server.buckets.entries)
            entry.key: entry.value.rev,
        };
        await controller.restoreFromCloud();
        expect(controller.error, isNull);
        expect(runnerCalls, 10);
        expect(
          server.calls.where((call) => call.method == 'PUT').length,
          putsBeforeRestore,
        );
        for (final entry in revsBeforeRestore.entries) {
          expect(server.buckets[entry.key]!.rev, entry.value);
        }
        expect(secrets.readCounts[cloudSyncTokenName], 1);
      },
    );

    test(
      'restoreWithRecoveryCode, joinWithPairCode, and restoreFromCloud emit 0 PUTs and 0 rev bumps on unchanged 8-bucket state',
      () async {
        final server = _FakeSyncServer();
        final clock = ManualCloudSyncClock(DateTime.utc(2026, 1, 1));

        // Seed all 8 buckets from Device A.
        final localA = MemoryCloudSyncLocalStore();
        _populateAllEightBuckets(localA);
        final deviceA = CloudSyncController(
          secrets: MemoryCloudSyncSecretStore(),
          local: localA,
          clock: clock,
          connectivity: const CloudSyncConnectivitySnapshot(onWifi: true),
          loginReader: () async => const CloudSyncLogin(
            loggedIn: true,
            nicename: 'reader',
            origin: 'https://www.wnacg.buzz',
            cookie: _cookie,
          ),
          httpClient: _RecordingClient(server),
          cryptoWorker: const CloudSyncCryptoWorker.inline(),
        );
        await deviceA.load();
        await deviceA.setServerUrl('https://sync.example');
        await deviceA.setEnabled(true);
        final recoveryCode = deviceA.recoveryCode!;
        await deviceA.confirmRecoverySaved();
        await deviceA.syncNow();
        expect(deviceA.error, isNull);
        expect(server.buckets.keys.toSet(), cloudSyncBucketNames.toSet());
        final initialRevs = <String, int>{
          for (final entry in server.buckets.entries)
            entry.key: entry.value.rev,
        };

        int putCount() =>
            server.calls.where((call) => call.method == 'PUT').length;

        // 1. Already-synced restoreFromCloud emits 0 PUTs and 0 rev bumps.
        final putsBeforeSynced = putCount();
        await deviceA.restoreFromCloud();
        expect(deviceA.error, isNull);
        expect(putCount(), putsBeforeSynced);
        for (final name in cloudSyncBucketNames) {
          expect(server.buckets[name]!.rev, initialRevs[name]);
        }

        // Subsequent syncNow after restoreFromCloud also emits 0 PUTs (digests persisted).
        await deviceA.syncNow();
        expect(deviceA.error, isNull);
        expect(putCount(), putsBeforeSynced);

        // 2. Fresh device restoreWithRecoveryCode emits 0 PUTs and 0 rev bumps.
        final localB = MemoryCloudSyncLocalStore();
        final deviceB = CloudSyncController(
          secrets: MemoryCloudSyncSecretStore(),
          local: localB,
          clock: clock,
          connectivity: const CloudSyncConnectivitySnapshot(onWifi: true),
          loginReader: () async => const CloudSyncLogin(
            loggedIn: true,
            nicename: 'reader',
            origin: 'https://www.wnacg.buzz',
            cookie: _cookie,
          ),
          httpClient: _RecordingClient(server),
          cryptoWorker: const CloudSyncCryptoWorker.inline(),
        );
        await deviceB.load();
        await deviceB.setServerUrl('https://sync.example');
        final putsBeforeRecovery = putCount();
        await deviceB.restoreWithRecoveryCode(recoveryCode);
        expect(deviceB.error, isNull);
        expect(putCount(), putsBeforeRecovery);
        for (final name in cloudSyncBucketNames) {
          expect(server.buckets[name]!.rev, initialRevs[name]);
        }
        expect(localB.properties['showViewedMark'], 'true');
        expect(localB.history, hasLength(1));
        final metaB = decodeCloudSyncMeta(
          localB.properties[cloudSyncDeviceMetaKey],
        );
        expect(
          (metaB['digests'] as Map).keys.toSet(),
          cloudSyncBucketNames.toSet(),
        );

        // 3. Fresh device joinWithPairCode emits 0 PUTs and 0 rev bumps.
        await deviceA.showPairCode();
        final pairCode = deviceA.pairCode!;
        final localC = MemoryCloudSyncLocalStore();
        final deviceC = CloudSyncController(
          secrets: MemoryCloudSyncSecretStore(),
          local: localC,
          clock: clock,
          connectivity: const CloudSyncConnectivitySnapshot(onWifi: true),
          loginReader: () async => const CloudSyncLogin(
            loggedIn: true,
            nicename: 'reader',
            origin: 'https://www.wnacg.buzz',
            cookie: _cookie,
          ),
          httpClient: _RecordingClient(server),
          cryptoWorker: const CloudSyncCryptoWorker.inline(),
        );
        await deviceC.load();
        await deviceC.setServerUrl('https://sync.example');
        final putsBeforePair = putCount();
        await deviceC.joinWithPairCode(pairCode);
        expect(deviceC.error, isNull);
        expect(putCount(), putsBeforePair);
        for (final name in cloudSyncBucketNames) {
          expect(server.buckets[name]!.rev, initialRevs[name]);
        }
        expect(localC.properties['showViewedMark'], 'true');
        expect(localC.history, hasLength(1));
      },
    );

    test(
      'restoreWithRecoveryCode, joinWithPairCode, and restoreFromCloud upload only the 1 bucket with unsynced local edits',
      () async {
        final server = _FakeSyncServer();
        final clock = ManualCloudSyncClock(DateTime.utc(2026, 1, 1));

        final localA = MemoryCloudSyncLocalStore();
        _populateAllEightBuckets(localA);
        final deviceA = CloudSyncController(
          secrets: MemoryCloudSyncSecretStore(),
          local: localA,
          clock: clock,
          connectivity: const CloudSyncConnectivitySnapshot(onWifi: true),
          loginReader: () async => const CloudSyncLogin(
            loggedIn: true,
            nicename: 'reader',
            origin: 'https://www.wnacg.buzz',
            cookie: _cookie,
          ),
          httpClient: _RecordingClient(server),
          cryptoWorker: const CloudSyncCryptoWorker.inline(),
        );
        await deviceA.load();
        await deviceA.setServerUrl('https://sync.example');
        await deviceA.setEnabled(true);
        final recoveryCode = deviceA.recoveryCode!;
        await deviceA.confirmRecoverySaved();
        await deviceA.syncNow();
        expect(deviceA.error, isNull);

        List<_Call> putsSince(int index) => server.calls
            .sublist(index)
            .where((c) => c.method == 'PUT')
            .toList();

        // 1. restoreWithRecoveryCode with unsynced local edit in history only.
        final localB = MemoryCloudSyncLocalStore();
        localB.history.add(
          const CloudSyncHistoryRow(
            id: 99,
            title: 'local-only',
            page: 5,
            at: 99,
          ),
        );
        final deviceB = CloudSyncController(
          secrets: MemoryCloudSyncSecretStore(),
          local: localB,
          clock: clock,
          connectivity: const CloudSyncConnectivitySnapshot(onWifi: true),
          loginReader: () async => const CloudSyncLogin(
            loggedIn: true,
            nicename: 'reader',
            origin: 'https://www.wnacg.buzz',
            cookie: _cookie,
          ),
          httpClient: _RecordingClient(server),
          cryptoWorker: const CloudSyncCryptoWorker.inline(),
        );
        await deviceB.load();
        await deviceB.setServerUrl('https://sync.example');
        final mark1 = server.calls.length;
        await deviceB.restoreWithRecoveryCode(recoveryCode);
        expect(deviceB.error, isNull);
        final puts1 = putsSince(mark1);
        expect(puts1, hasLength(1));
        expect(puts1.single.path, endsWith('/history'));
        expect(server.buckets['history']!.rev, 2);
        for (final name in cloudSyncBucketNames.where((n) => n != 'history')) {
          expect(server.buckets[name]!.rev, 1);
        }

        // 2. joinWithPairCode with unsynced local edit in history only.
        await deviceA.showPairCode();
        final pairCode = deviceA.pairCode!;
        final localC = MemoryCloudSyncLocalStore();
        localC.history.add(
          const CloudSyncHistoryRow(
            id: 100,
            title: 'pair-local',
            page: 1,
            at: 100,
          ),
        );
        final deviceC = CloudSyncController(
          secrets: MemoryCloudSyncSecretStore(),
          local: localC,
          clock: clock,
          connectivity: const CloudSyncConnectivitySnapshot(onWifi: true),
          loginReader: () async => const CloudSyncLogin(
            loggedIn: true,
            nicename: 'reader',
            origin: 'https://www.wnacg.buzz',
            cookie: _cookie,
          ),
          httpClient: _RecordingClient(server),
          cryptoWorker: const CloudSyncCryptoWorker.inline(),
        );
        await deviceC.load();
        await deviceC.setServerUrl('https://sync.example');
        final mark2 = server.calls.length;
        await deviceC.joinWithPairCode(pairCode);
        expect(deviceC.error, isNull);
        final puts2 = putsSince(mark2);
        expect(puts2, hasLength(1));
        expect(puts2.single.path, endsWith('/history'));
        expect(server.buckets['history']!.rev, 3);
        for (final name in cloudSyncBucketNames.where((n) => n != 'history')) {
          expect(server.buckets[name]!.rev, 1);
        }

        // 3. restoreFromCloud on Device A after editing 1 setting locally.
        await deviceA.restoreFromCloud();
        clock.advance(const Duration(seconds: 5));
        localA.properties['showViewedMark'] = 'false';
        final mark3 = server.calls.length;
        await deviceA.restoreFromCloud();
        expect(deviceA.error, isNull);
        final puts3 = putsSince(mark3);
        expect(puts3, hasLength(1));
        expect(puts3.single.path, endsWith('/settings'));
        expect(server.buckets['settings']!.rev, 2);
      },
    );

    test(
      'multi-device unchanged restore causes 0 HTTP 409 conflicts on second device single-setting syncNow',
      () async {
        final server = _FakeSyncServer();
        final clock = ManualCloudSyncClock(DateTime.utc(2026, 1, 1));

        CloudSyncController makeDevice(MemoryCloudSyncLocalStore local) {
          return CloudSyncController(
            secrets: MemoryCloudSyncSecretStore(),
            local: local,
            clock: clock,
            connectivity: const CloudSyncConnectivitySnapshot(onWifi: true),
            loginReader: () async => const CloudSyncLogin(
              loggedIn: true,
              nicename: 'reader',
              origin: 'https://www.wnacg.buzz',
              cookie: _cookie,
            ),
            httpClient: _RecordingClient(server),
            cryptoWorker: const CloudSyncCryptoWorker.inline(),
          );
        }

        // Device A initializes and syncs all 8 buckets.
        final localA = MemoryCloudSyncLocalStore();
        _populateAllEightBuckets(localA);
        final deviceA = makeDevice(localA);
        await deviceA.load();
        await deviceA.setServerUrl('https://sync.example');
        await deviceA.setEnabled(true);
        await deviceA.confirmRecoverySaved();
        await deviceA.syncNow();
        expect(deviceA.error, isNull);

        // Device B pairs and is synced at the same revisions.
        await deviceA.showPairCode();
        final localB = MemoryCloudSyncLocalStore();
        final deviceB = makeDevice(localB);
        await deviceB.load();
        await deviceB.setServerUrl('https://sync.example');
        await deviceB.joinWithPairCode(deviceA.pairCode!);
        expect(deviceB.error, isNull);

        // Device A runs an unchanged restoreFromCloud — must not bump revisions.
        final revBefore = server.buckets['settings']!.rev;
        await deviceA.restoreFromCloud();
        expect(deviceA.error, isNull);
        expect(server.buckets['settings']!.rev, revBefore);

        // Device B edits a single setting and calls syncNow — must succeed with 0 409 conflicts.
        clock.advance(const Duration(seconds: 10));
        localB.properties['showViewedMark'] = 'false';
        final callMark = server.calls.length;
        await deviceB.syncNow();
        expect(deviceB.error, isNull);
        final settingsPuts = server.calls
            .sublist(callMark)
            .where(
              (call) => call.method == 'PUT' && call.path.endsWith('/settings'),
            )
            .toList();
        // Exactly 1 PUT (no 409 retry) with If-Match matching revBefore.
        expect(settingsPuts, hasLength(1));
        expect(settingsPuts.single.ifMatch, '$revBefore');
        expect(server.buckets['settings']!.rev, revBefore + 1);
      },
    );

    test(
      'bounded concurrency caps PUTs to 2 non-history + 1 history and GETs to 4 in-flight',
      () async {
        final local = _CountingLocalStore();
        _populateAllEightBuckets(local);
        final server = _FakeSyncServer()
          ..requestDelay = const Duration(milliseconds: 12);
        final controller = CloudSyncController(
          secrets: MemoryCloudSyncSecretStore(),
          local: local,
          clock: ManualCloudSyncClock(DateTime.utc(2026, 1, 1)),
          connectivity: const CloudSyncConnectivitySnapshot(onWifi: true),
          loginReader: () async => const CloudSyncLogin(
            loggedIn: true,
            nicename: 'reader',
            origin: 'https://www.wnacg.buzz',
            cookie: _cookie,
          ),
          httpClient: _RecordingClient(server),
          cryptoWorker: const CloudSyncCryptoWorker.inline(),
        );
        await controller.load();
        await controller.setServerUrl('https://sync.example');
        await controller.setEnabled(true);
        await controller.confirmRecoverySaved();

        server.resetConcurrencyStats();
        await controller.syncNow();
        expect(controller.error, isNull);
        expect(server.buckets.keys.toSet(), cloudSyncBucketNames.toSet());
        expect(server.maxConcurrentNonHistoryPuts, 2);
        expect(server.maxConcurrentHistoryPuts, 1);
        expect(server.maxConcurrentTotalPuts, lessThanOrEqualTo(3));

        server.resetConcurrencyStats();
        await controller.restoreFromCloud();
        expect(controller.error, isNull);
        expect(server.maxConcurrentGets, lessThanOrEqualTo(4));
        expect(server.maxConcurrentGets, greaterThanOrEqualTo(2));
        expect(server.maxConcurrentNonHistoryPuts, lessThanOrEqualTo(2));
        expect(server.maxConcurrentHistoryPuts, lessThanOrEqualTo(1));
      },
    );

    test(
      'concurrent 409 conflicts on multiple buckets merge without losing local writes and respect retry cap',
      () async {
        final rig = _Rig();
        rig.local.properties['showViewedMark'] = 'true';
        rig.local.properties['viewLog_clean'] = '100';
        rig.local.properties[cloudSyncRecommendKey] = _recommend(
          <String, Object?>{
            '10': <String, Object?>{
              'v': 1,
              'tags': <String>['keep'],
              'at': 200,
            },
          },
        );
        await rig.enable();
        await rig.controller.confirmRecoverySaved();
        final key = _dataKey(rig.secrets);

        rig.server.buckets['settings'] = _Stored(
          5,
          sealCloudSyncEnvelope(
            bucket: 'settings',
            plaintext: utf8.encode(
              jsonEncode(<String, Object?>{
                'v': 1,
                'keys': <String, Object?>{
                  'showViewedMark': <String, Object?>{
                    'value': 'false',
                    'at': 1,
                  },
                  'viewLog_clean': <String, Object?>{
                    'value': '250',
                    'at': 9999999999999,
                    'clearsHistory': true,
                  },
                },
              }),
            ),
            dataKey: key,
            wrappedKey: _wrapped(rig.secrets),
            random: Random(81),
          ),
        );
        rig.server.buckets['recommend'] = _Stored(
          7,
          sealCloudSyncEnvelope(
            bucket: 'recommend',
            plaintext: utf8.encode(
              _recommend(<String, Object?>{
                '11': <String, Object?>{
                  'v': 1,
                  'tags': <String>['remote'],
                  'at': 300,
                },
              }),
            ),
            dataKey: key,
            wrappedKey: _wrapped(rig.secrets),
            random: Random(82),
          ),
        );
        rig.server.requestDelay = const Duration(milliseconds: 5);
        await rig.controller.syncNow();
        expect(rig.controller.error, isNull);
        expect(rig.controller.viewLogCleanNotice, cloudSyncViewLogCleanNotice);
        expect(rig.local.properties['viewLog_clean'], '250');
        expect(rig.local.properties[cloudSyncRecommendKey], contains('keep'));
        expect(rig.local.properties[cloudSyncRecommendKey], contains('remote'));

        // Exhausting retries on persistent 409 surfaces CloudSyncConflictExhausted message.
        rig.server.alwaysConflict = true;
        rig.local.properties['showViewedMark'] = 'false';
        await rig.controller.syncNow();
        expect(rig.controller.error, '连续冲突已停止，本地修改还在');
      },
    );

    test(
      'HTTP 401 clears token cache and cancels queued transfers while flushAutomatic isolates non-auth errors',
      () async {
        // Direct CloudSyncClient cache clear on 401.
        final authServer = _FakeSyncServer()..failAllWithStatus = 401;
        var tokenReads = 0;
        final directClient = CloudSyncClient(
          baseUrl: 'https://sync.example',
          httpClient: _RecordingClient(authServer),
          tokenReader: () async {
            tokenReads++;
            return 'tok-$tokenReads';
          },
        );
        await expectLater(
          () => directClient.getBucket('settings'),
          throwsA(
            isA<CloudSyncProtocolException>().having(
              (e) => e.statusCode,
              'statusCode',
              401,
            ),
          ),
        );
        expect(tokenReads, 1);
        // Next request must re-read token because 401 cleared cache.
        authServer.failAllWithStatus = null;
        await directClient.getBucket('settings');
        expect(tokenReads, 2);
        // Subsequent request reuses cached token.
        await directClient.getBucket('themes');
        expect(tokenReads, 2);

        // Controller syncNow on 401 deletes token once and stops queued PUTs.
        final local = _CountingLocalStore();
        _populateAllEightBuckets(local);
        final secrets = _CountingSecretStore();
        final server = _FakeSyncServer()
          ..requestDelay = const Duration(milliseconds: 5);
        final controller = CloudSyncController(
          secrets: secrets,
          local: local,
          clock: ManualCloudSyncClock(DateTime.utc(2026, 1, 1)),
          connectivity: const CloudSyncConnectivitySnapshot(onWifi: true),
          loginReader: () async => const CloudSyncLogin(
            loggedIn: true,
            nicename: 'reader',
            origin: 'https://www.wnacg.buzz',
            cookie: _cookie,
          ),
          httpClient: _RecordingClient(server),
          cryptoWorker: const CloudSyncCryptoWorker.inline(),
        );
        await controller.load();
        await controller.setServerUrl('https://sync.example');
        await controller.setEnabled(true);
        await controller.confirmRecoverySaved();
        await secrets.write(cloudSyncTokenName, 'expired-token');

        server.failAllWithStatus = 401;
        secrets.resetCounts();
        await controller.syncNow();
        expect(controller.error, '同步凭证已失效');
        expect(secrets.deleteCounts[cloudSyncTokenName], 1);
        final attemptedPuts = server.calls
            .where((c) => c.method == 'PUT')
            .length;
        // At most 3 initial in-flight PUTs (2 non-history + 1 history); queued buckets cancelled.
        expect(attemptedPuts, lessThanOrEqualTo(3));

        // flushAutomatic isolates non-auth errors per bucket without blocking siblings.
        server.calls.clear();
        server.failAllWithStatus = null;
        server.failPutBucket = 'themes';
        await secrets.write(cloudSyncTokenName, 'fresh-token');
        final clock = ManualCloudSyncClock(DateTime.utc(2026, 1, 1));
        final flushController = CloudSyncController(
          secrets: secrets,
          local: local,
          clock: clock,
          connectivity: const CloudSyncConnectivitySnapshot(onWifi: true),
          loginReader: () async => const CloudSyncLogin(
            loggedIn: true,
            nicename: 'reader',
            origin: 'https://www.wnacg.buzz',
            cookie: _cookie,
          ),
          httpClient: _RecordingClient(server),
          cryptoWorker: const CloudSyncCryptoWorker.inline(),
        );
        await flushController.load();
        await flushController.setServerUrl('https://sync.example');
        await flushController.setEnabled(true);
        await flushController.confirmRecoverySaved();
        clock.advance(const Duration(seconds: 45));
        await flushController.flushAutomatic();
        expect(server.buckets.containsKey('settings'), isTrue);
        expect(server.buckets.containsKey('history'), isTrue);
        expect(server.buckets.containsKey('themes'), isFalse);
        // Failed bucket is backed off while succeeded buckets are cleared.
        clock.advance(const Duration(minutes: 14));
        expect(flushController.scheduler.dueBuckets(), isEmpty);
        clock.advance(const Duration(minutes: 1));
        expect(flushController.scheduler.dueBuckets(), <String>['themes']);
      },
    );
  });

  group('client diagnostics', () {
    test('reports distinct transport and session auth errors', () async {
      Future<Object> capture(http.Client httpClient) async {
        final client = CloudSyncClient(
          baseUrl: 'https://sync.example',
          httpClient: httpClient,
        );
        try {
          await client.openSession(
            origin: 'https://www.wnacg.buzz',
            cookie: _cookie,
          );
          fail('expected CloudSyncProtocolException');
        } on CloudSyncProtocolException catch (error) {
          return error.message;
        } finally {
          client.close();
        }
      }

      expect(
        await capture(_ThrowingClient(TimeoutException('timeout'))),
        '连接同步服务超时',
      );
      expect(
        await capture(_ThrowingClient(const HandshakeException('tls boom'))),
        '同步服务 TLS 握手失败',
      );
      expect(
        await capture(
          _ThrowingClient(
            const SocketException('Failed host lookup: sync.example'),
          ),
        ),
        '无法解析同步服务域名',
      );
      expect(
        await capture(_FixedResponseClient(401, '{"error":"not_logged_in"}')),
        '官网登录状态已失效，请重新登录官网',
      );
      expect(
        await capture(_FixedResponseClient(403, '{"error":"cloudflare"}')),
        '同步服务校验官网登录时被拦截，请稍后重试',
      );
      expect(
        await capture(
          _FixedResponseClient(403, '{"error":"origin_not_allowed"}'),
        ),
        '同步服务不允许当前官网分流域名',
      );
    });
  });

  group('crypto worker', () {
    test(
      'preserves wire compatibility and CloudSyncCryptoException messages across isolate boundary',
      () async {
        const worker = CloudSyncCryptoWorker();
        final key = generateDataKey(random: Random(41));
        final wrappedKey = wrapDataKey(
          dataKey: key,
          recoveryCode: generateRecoveryCode(random: Random(42)),
          random: Random(43),
        );

        final sealedDoc = await worker.sealDocument(
          bucket: 'settings',
          document: <String, Object?>{'v': 1, 'ok': true},
          dataKey: key,
          wrappedKey: wrappedKey,
        );
        expect(sealedDoc.skippedUnchanged, isFalse);
        expect(sealedDoc.ciphertext, isNotNull);

        final skippedDoc = await worker.sealDocument(
          bucket: 'settings',
          document: <String, Object?>{'v': 1, 'ok': true},
          dataKey: key,
          wrappedKey: wrappedKey,
          skipIfDigestMatches: sealedDoc.digest,
        );
        expect(skippedDoc.skippedUnchanged, isTrue);
        expect(skippedDoc.ciphertext, isNull);

        expect(await worker.peekWrappedKey(sealedDoc.ciphertext!), wrappedKey);
        final openedDoc = await worker.openDocument(
          bucket: 'settings',
          ciphertext: sealedDoc.ciphertext!,
          dataKey: key,
        );
        expect(openedDoc.document['ok'], isTrue);
        expect(openedDoc.wrappedKey, wrappedKey);

        final tampered = Uint8List.fromList(sealedDoc.ciphertext!)
          ..[sealedDoc.ciphertext!.length - 1] ^= 0x01;
        await expectLater(
          () => worker.openDocument(
            bucket: 'settings',
            ciphertext: tampered,
            dataKey: key,
          ),
          throwsA(
            isA<CloudSyncCryptoException>().having(
              (error) => error.message,
              'message',
              '密文已被篡改或密钥不正确',
            ),
          ),
        );

        final nonMapEnvelope = sealCloudSyncEnvelope(
          bucket: 'settings',
          plaintext: Uint8List.fromList(utf8.encode('[1, 2, 3]')),
          dataKey: key,
        );
        await expectLater(
          () => worker.openDocument(
            bucket: 'settings',
            ciphertext: nonMapEnvelope,
            dataKey: key,
          ),
          throwsA(
            isA<CloudSyncCryptoException>().having(
              (error) => error.message,
              'message',
              '密文已被篡改或密钥不正确',
            ),
          ),
        );

        await expectLater(
          () => worker.sealDocument(
            bucket: 'settings',
            document: <String, Object?>{
              'payload': 'x' * (cloudSyncPlainLimitBytes + 1),
            },
            dataKey: key,
          ),
          throwsA(
            isA<CloudSyncCryptoException>().having(
              (error) => error.message,
              'message',
              '同步内容超过单桶大小上限',
            ),
          ),
        );

        final pairBlob = await worker.wrapDataKeyForPairCode(
          dataKey: key,
          code: '654321',
        );
        expect(
          await worker.unwrapDataKeyForPairCode(
            wrapped: pairBlob,
            code: '654321',
          ),
          key,
        );
        await expectLater(
          () => worker.unwrapDataKeyForPairCode(
            wrapped: pairBlob,
            code: '000000',
          ),
          throwsA(
            isA<CloudSyncCryptoException>().having(
              (error) => error.message,
              'message',
              '配对码无法解开数据密钥',
            ),
          ),
        );
      },
    );

    test(
      'keeps main isolate timer responsive during pairing PBKDF2 and 1 MiB document work',
      () async {
        const worker = CloudSyncCryptoWorker();
        final key = generateDataKey(random: Random(51));
        final payloadBytes = Uint8List(768 * 1024);
        for (var i = 0; i < payloadBytes.length; i++) {
          payloadBytes[i] = (i * 31 + 17) & 0xff;
        }
        final document = <String, Object?>{
          'v': 1,
          'blob': base64Encode(payloadBytes),
        };

        Future<int> countTicksDuring(Future<void> Function() work) async {
          var ticks = 0;
          final timer = Timer.periodic(
            const Duration(milliseconds: 2),
            (_) => ticks++,
          );
          try {
            await work();
          } finally {
            timer.cancel();
          }
          return ticks;
        }

        late Uint8List pairBlob;
        final pairWrapTicks = await countTicksDuring(() async {
          pairBlob = await worker.wrapDataKeyForPairCode(
            dataKey: key,
            code: '123456',
          );
        });
        expect(pairWrapTicks, greaterThanOrEqualTo(3));

        late Uint8List unwrapped;
        final pairUnwrapTicks = await countTicksDuring(() async {
          unwrapped = await worker.unwrapDataKeyForPairCode(
            wrapped: pairBlob,
            code: '123456',
          );
        });
        expect(unwrapped, key);
        expect(pairUnwrapTicks, greaterThanOrEqualTo(3));

        late SealedCloudSyncDocument sealed;
        final sealTicks = await countTicksDuring(() async {
          sealed = await worker.sealDocument(
            bucket: 'history',
            document: document,
            dataKey: key,
          );
        });
        expect(sealed.ciphertext, isNotNull);
        expect(sealTicks, greaterThanOrEqualTo(3));

        late OpenedCloudSyncDocument opened;
        final openTicks = await countTicksDuring(() async {
          opened = await worker.openDocument(
            bucket: 'history',
            ciphertext: sealed.ciphertext!,
            dataKey: key,
          );
        });
        expect(opened.document, document);
        expect(openTicks, greaterThanOrEqualTo(3));
      },
    );

    test(
      'sealDocuments and openDocuments process batches in one runner call with skipIfDigestMatches and error propagation',
      () async {
        const worker = CloudSyncCryptoWorker();
        final key = generateDataKey(random: Random(61));
        final wrappedKey = wrapDataKey(
          dataKey: key,
          recoveryCode: generateRecoveryCode(random: Random(62)),
          random: Random(63),
        );
        final sealed = await worker.sealDocuments(
          documents: <CloudSyncSealDocumentInput>[
            const CloudSyncSealDocumentInput(
              bucket: 'settings',
              document: <String, Object?>{'v': 1, 'a': 1},
            ),
            const CloudSyncSealDocumentInput(
              bucket: 'themes',
              document: <String, Object?>{'v': 1, 'light': 'x'},
            ),
          ],
          dataKey: key,
          wrappedKey: wrappedKey,
        );
        expect(sealed.keys.toSet(), <String>{'settings', 'themes'});
        expect(sealed['settings']!.skippedUnchanged, isFalse);
        expect(sealed['themes']!.skippedUnchanged, isFalse);

        // Second seal skips settings when digest matches, seals themes when changed.
        final secondSeal = await worker.sealDocuments(
          documents: <CloudSyncSealDocumentInput>[
            CloudSyncSealDocumentInput(
              bucket: 'settings',
              document: const <String, Object?>{'v': 1, 'a': 1},
              skipIfDigestMatches: sealed['settings']!.digest,
            ),
            const CloudSyncSealDocumentInput(
              bucket: 'themes',
              document: <String, Object?>{'v': 1, 'light': 'y'},
              skipIfDigestMatches: 'different-digest',
            ),
          ],
          dataKey: key,
          wrappedKey: wrappedKey,
        );
        expect(secondSeal['settings']!.skippedUnchanged, isTrue);
        expect(secondSeal['themes']!.skippedUnchanged, isFalse);

        final opened = await worker.openDocuments(
          documents: <CloudSyncOpenDocumentInput>[
            CloudSyncOpenDocumentInput(
              bucket: 'settings',
              ciphertext: sealed['settings']!.ciphertext!,
            ),
            CloudSyncOpenDocumentInput(
              bucket: 'themes',
              ciphertext: secondSeal['themes']!.ciphertext!,
            ),
          ],
          dataKey: key,
        );
        expect(opened['settings']!.document['a'], 1);
        expect(opened['settings']!.wrappedKey, wrappedKey);
        expect(opened['settings']!.digest, sealed['settings']!.digest);
        expect(opened['themes']!.document['light'], 'y');
        expect(opened['themes']!.digest, secondSeal['themes']!.digest);

        final tampered = Uint8List.fromList(sealed['settings']!.ciphertext!)
          ..[sealed['settings']!.ciphertext!.length - 1] ^= 0x01;
        await expectLater(
          () => worker.openDocuments(
            documents: <CloudSyncOpenDocumentInput>[
              CloudSyncOpenDocumentInput(
                bucket: 'settings',
                ciphertext: tampered,
              ),
            ],
            dataKey: key,
          ),
          throwsA(
            isA<CloudSyncCryptoException>().having(
              (error) => error.message,
              'message',
              '密文已被篡改或密钥不正确',
            ),
          ),
        );
      },
    );
  });

  group('screen', () {
    test('requires an injected model', () {
      expect(() => CloudSyncScreen(), throwsA(isA<StateError>()));
    });

    testWidgets(
      'logged-out state shows login card, hides sync controls, and reloads after login',
      (tester) async {
        final model = _FakeSyncModel(loggedIn: false)
          ..buckets = <CloudSyncBucketStatus>[
            for (final name in cloudSyncBucketNames)
              CloudSyncBucketStatus(
                name: name,
                label: cloudSyncBucketLabels[name] ?? name,
                state: 'idle',
                detail: '尚未同步',
              ),
          ];
        var loginCalls = 0;
        await _pump(
          tester,
          model,
          onLogin: (_) async {
            loginCalls += 1;
            model.loggedIn = true;
            model.nicename = 'reader';
            return true;
          },
        );
        expect(
          find.byKey(const Key('cloud_sync_signed_out_card')),
          findsOneWidget,
        );
        expect(find.text('请先登录'), findsOneWidget);
        expect(find.textContaining('请先登录 wnacg 官网'), findsOneWidget);
        expect(find.byKey(const Key('cloud_sync_login')), findsOneWidget);
        expect(find.byKey(const Key('cloud_sync_server_url')), findsNothing);
        expect(find.byKey(const Key('cloud_sync_enabled')), findsNothing);
        expect(
          find.byKey(const Key('cloud_sync_pairing_section')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('cloud_sync_recovery_input')),
          findsNothing,
        );
        expect(find.byKey(const Key('cloud_sync_pair_input')), findsNothing);
        expect(
          find.byKey(const Key('cloud_sync_bucket_settings')),
          findsNothing,
        );
        expect(find.byKey(const Key('cloud_sync_now')), findsNothing);
        expect(find.byKey(const Key('cloud_sync_restore')), findsNothing);
        expect(find.byKey(const Key('cloud_sync_sign_out')), findsNothing);

        final loadCountBefore = model.loadCalls;
        await tester.tap(find.byKey(const Key('cloud_sync_login')));
        await tester.pumpAndSettle();
        expect(loginCalls, 1);
        expect(model.loadCalls, loadCountBefore + 1);
        expect(
          find.byKey(const Key('cloud_sync_signed_out_card')),
          findsNothing,
        );
        expect(find.byKey(const Key('cloud_sync_server_url')), findsOneWidget);
        expect(
          find.byKey(const Key('cloud_sync_custom_passphrase_card')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('cloud_sync_enabled')), findsNothing);
        expect(find.text('reader'), findsOneWidget);
      },
    );

    testWidgets(
      'first-run setup hides active management controls and places custom passphrase card below server URL',
      (tester) async {
        final model = _FakeSyncModel(loggedIn: true, nicename: 'reader')
          ..buckets = <CloudSyncBucketStatus>[
            for (final name in cloudSyncBucketNames)
              CloudSyncBucketStatus(
                name: name,
                label: cloudSyncBucketLabels[name] ?? name,
                state: 'idle',
                detail: '尚未同步',
              ),
          ];
        await _pump(tester, model);

        expect(find.byKey(const Key('cloud_sync_server_url')), findsOneWidget);
        expect(
          find.byKey(const Key('cloud_sync_custom_passphrase_card')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('cloud_sync_first_run_join_card')),
          findsOneWidget,
        );
        expect(find.text('使用此口令开启'), findsOneWidget);
        expect(find.text('随机生成'), findsOneWidget);
        expect(find.text('用配对码加入'), findsOneWidget);
        expect(find.text('用口令/恢复码恢复'), findsOneWidget);

        // First-run setup omits premature management controls.
        expect(find.byKey(const Key('cloud_sync_enabled')), findsNothing);
        expect(
          find.byKey(const Key('cloud_sync_pairing_section')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('cloud_sync_pairing_existing_section')),
          findsNothing,
        );
        expect(find.byKey(const Key('cloud_sync_now')), findsNothing);
        expect(find.byKey(const Key('cloud_sync_restore')), findsNothing);
        expect(
          find.byKey(const Key('cloud_sync_readiness_hint')),
          findsNothing,
        );
        expect(find.byKey(const Key('cloud_sync_sign_out')), findsNothing);
        for (final name in cloudSyncBucketNames) {
          expect(find.byKey(Key('cloud_sync_bucket_$name')), findsNothing);
        }

        // Custom passphrase card sits directly below server URL, above join card.
        final urlBottom = tester
            .getBottomLeft(find.byKey(const Key('cloud_sync_server_url')))
            .dy;
        final passphraseTop = tester
            .getTopLeft(
              find.byKey(const Key('cloud_sync_custom_passphrase_card')),
            )
            .dy;
        final joinTop = tester
            .getTopLeft(find.byKey(const Key('cloud_sync_first_run_join_card')))
            .dy;
        expect(passphraseTop, greaterThan(urlBottom));
        expect(joinTop, greaterThan(passphraseTop));
      },
    );

    testWidgets('enable shows the recovery code and the actions run', (
      tester,
    ) async {
      final model = _FakeSyncModel(loggedIn: true, nicename: 'reader')
        ..buckets = <CloudSyncBucketStatus>[
          for (final name in cloudSyncBucketNames)
            CloudSyncBucketStatus(
              name: name,
              label: cloudSyncBucketLabels[name] ?? name,
              state: 'idle',
              detail: '尚未同步',
            ),
        ];
      await _pump(tester, model);
      expect(find.text('reader'), findsOneWidget);
      expect(
        find.byKey(const Key('cloud_sync_first_run_join_card')),
        findsOneWidget,
      );
      await tester.enterText(
        find.byKey(const Key('cloud_sync_server_url')),
        'http://bad.example',
      );
      await tester.tap(
        find.byKey(const Key('cloud_sync_random_recovery_shortcut')),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('https://'), findsWidgets);
      expect(model.calls, isEmpty);
      await tester.enterText(
        find.byKey(const Key('cloud_sync_server_url')),
        'https://sync.example',
      );
      await tester.tap(
        find.byKey(const Key('cloud_sync_random_recovery_shortcut')),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('cloud_sync_recovery_code')), findsOneWidget);
      expect(find.text('我已保存恢复码'), findsOneWidget);
      expect(find.byKey(const Key('cloud_sync_enabled')), findsNothing);
      expect(find.byKey(const Key('cloud_sync_now')), findsNothing);
      expect(find.byKey(const Key('cloud_sync_sign_out')), findsNothing);
      await tester.tap(find.byKey(const Key('cloud_sync_copy_recovery')));
      await tester.pumpAndSettle();
      expect(model.copied, isNotNull);
      expect(model.copied, startsWith('WNCG-'));
      await tester.tap(find.byKey(const Key('cloud_sync_confirm_recovery')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const Key('cloud_sync_confirm_recovery_confirm')),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('cloud_sync_recovery_code')), findsNothing);
      expect(find.byKey(const Key('cloud_sync_enabled')), findsOneWidget);
      expect(
        find.byKey(const Key('cloud_sync_pairing_section')),
        findsOneWidget,
      );
      expect(find.text('设置'), findsOneWidget);
      expect(find.text('阅读历史'), findsOneWidget);
      await tester.tap(find.byKey(const Key('cloud_sync_now')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('cloud_sync_restore')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('cloud_sync_restore_confirm')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('cloud_sync_sign_out')));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.textContaining('数据密钥'), findsWidgets);
      expect(find.textContaining('恢复码'), findsWidgets);
      expect(model.calls, isNot(contains('signOut')));

      await tester.tap(find.byKey(const Key('cloud_sync_sign_out_cancel')));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(model.calls, isNot(contains('signOut')));

      await tester.tap(find.byKey(const Key('cloud_sync_sign_out')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('cloud_sync_sign_out_confirm')));
      await tester.pumpAndSettle();
      expect(
        model.calls,
        containsAll(<String>['syncNow', 'restore', 'signOut']),
      );
    });

    testWidgets('busy state renders progress indicator and disables controls', (
      tester,
    ) async {
      final model = _FakeSyncModel(loggedIn: true, nicename: 'reader')
        ..hasLocalKey = true
        ..enabled = true
        ..busy = true;
      await _pump(tester, model);
      expect(
        find.byKey(const Key('cloud_sync_busy_indicator')),
        findsOneWidget,
      );
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(
        tester
            .widget<SwitchListTile>(find.byKey(const Key('cloud_sync_enabled')))
            .onChanged,
        isNull,
      );
      expect(
        tester
            .widget<FilledButton>(find.byKey(const Key('cloud_sync_now')))
            .onPressed,
        isNull,
      );
      expect(
        tester
            .widget<OutlinedButton>(find.byKey(const Key('cloud_sync_restore')))
            .onPressed,
        isNull,
      );
      expect(
        tester
            .widget<TextButton>(find.byKey(const Key('cloud_sync_sign_out')))
            .onPressed,
        isNull,
      );
    });

    testWidgets('a lost recovery code tells the user to start again', (
      tester,
    ) async {
      final model = _FakeSyncModel(loggedIn: true)
        ..enabled = true
        ..hasLocalKey = true
        ..needsRecoveryConfirm = true;
      await _pump(tester, model);
      expect(find.textContaining('只展示一次'), findsOneWidget);
      expect(find.byKey(const Key('cloud_sync_sign_out')), findsOneWidget);
      expect(find.byKey(const Key('cloud_sync_enabled')), findsNothing);
      expect(find.byKey(const Key('cloud_sync_now')), findsNothing);
    });

    test(
      'controller _guard clears stale message on error and clears error on new message',
      () async {
        final rig = _Rig();
        _populateAllEightBuckets(rig.local);
        await rig.enable();
        await rig.controller.confirmRecoverySaved();
        expect(rig.controller.message, isNotNull);
        expect(rig.controller.error, isNull);

        rig.server.failAllWithStatus = 500;
        await rig.controller.syncNow();
        expect(rig.controller.error, isNotNull);
        expect(rig.controller.message, isNull);

        rig.server.failAllWithStatus = null;
        await rig.controller.syncNow();
        expect(rig.controller.error, isNull);
        expect(rig.controller.message, '同步已完成');

        await rig.controller.setServerUrl('http://invalid.example');
        expect(rig.controller.error, isNotNull);
        expect(rig.controller.message, isNull);
      },
    );

    testWidgets(
      'commits valid URL on focus loss and before pairing, recovery, sync, and restore actions without Submit',
      (tester) async {
        final model = _FakeSyncModel(loggedIn: true, nicename: 'reader')
          ..enabled = true
          ..confirmed = true;
        await _pump(tester, model);

        // Typing a valid URL and tapping syncNow commits URL before action.
        await tester.enterText(
          find.byKey(const Key('cloud_sync_server_url')),
          'https://sync-one.example',
        );
        await tester.tap(find.byKey(const Key('cloud_sync_now')));
        await tester.pumpAndSettle();
        expect(model.serverUrl, 'https://sync-one.example');
        expect(model.calls, contains('syncNow:https://sync-one.example'));

        // Typing another valid URL and tapping restoreFromCloud commits URL first.
        await tester.enterText(
          find.byKey(const Key('cloud_sync_server_url')),
          'https://sync-two.example',
        );
        await tester.tap(find.byKey(const Key('cloud_sync_restore')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('cloud_sync_restore_confirm')));
        await tester.pumpAndSettle();
        expect(model.serverUrl, 'https://sync-two.example');
        expect(model.calls, contains('restore:https://sync-two.example'));

        // Expand pairing section and test pairing/recovery actions commit URL.
        await tester.tap(find.byKey(const Key('cloud_sync_pairing_section')));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('cloud_sync_server_url')),
          'https://sync-three.example',
        );
        await tester.tap(find.text('生成配对码'));
        await tester.pumpAndSettle();
        expect(
          model.calls,
          contains('showPairCode:https://sync-three.example'),
        );

        await tester.enterText(
          find.byKey(const Key('cloud_sync_server_url')),
          'https://sync-four.example',
        );
        await tester.enterText(
          find.byKey(const Key('cloud_sync_pair_input')),
          '123456',
        );
        await tester.tap(find.text('用配对码加入'));
        await tester.pumpAndSettle();
        expect(model.calls, contains('joinPair:https://sync-four.example'));

        await tester.enterText(
          find.byKey(const Key('cloud_sync_server_url')),
          'https://sync-five.example',
        );
        await tester.enterText(
          find.byKey(const Key('cloud_sync_recovery_input')),
          'WNCG-TEST',
        );
        await tester.tap(find.text('用口令/恢复码恢复'));
        await tester.pumpAndSettle();
        expect(model.calls, contains('restoreCode:https://sync-five.example'));

        // Focus loss also commits the URL automatically.
        await tester.enterText(
          find.byKey(const Key('cloud_sync_server_url')),
          'https://sync-blur.example',
        );
        await tester.tap(find.byKey(const Key('cloud_sync_pair_input')));
        await tester.pumpAndSettle();
        expect(model.serverUrl, 'https://sync-blur.example');
      },
    );

    testWidgets(
      'invalid URL aborts action, pins error banner above scrolled list, and banner is dismissible',
      (tester) async {
        final model = _FakeSyncModel(loggedIn: true, nicename: 'reader')
          ..enabled = true
          ..confirmed = true
          ..serverUrl = 'https://sync.example'
          ..buckets = <CloudSyncBucketStatus>[
            for (final name in cloudSyncBucketNames)
              CloudSyncBucketStatus(
                name: name,
                label: cloudSyncBucketLabels[name] ?? name,
                state: 'idle',
                detail: '尚未同步',
              ),
          ];
        tester.view.physicalSize = const Size(400, 640);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          MaterialApp(home: CloudSyncScreen(model: model)),
        );
        await tester.pump();

        await tester.enterText(
          find.byKey(const Key('cloud_sync_server_url')),
          'http://insecure.example',
        );
        // Scroll down to the bottom actions.
        await tester.scrollUntilVisible(
          find.byKey(const Key('cloud_sync_now')),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(find.byKey(const Key('cloud_sync_now')));
        await tester.pumpAndSettle();

        // Action was aborted and error banner is pinned at top of viewport.
        expect(model.calls, isEmpty);
        final bannerFinder = find.byKey(const Key('cloud_sync_status_banner'));
        expect(bannerFinder, findsOneWidget);
        expect(tester.getTopLeft(bannerFinder).dy, lessThan(120));
        expect(
          find.descendant(
            of: bannerFinder,
            matching: find.textContaining('https://'),
          ),
          findsOneWidget,
        );

        // Dismiss button hides the pinned banner.
        await tester.tap(find.byKey(const Key('cloud_sync_banner_dismiss')));
        await tester.pumpAndSettle();
        expect(bannerFinder, findsNothing);
      },
    );

    testWidgets(
      'paused management state keeps switch and disables sync/restore with readiness hint until resumed',
      (tester) async {
        final model = _FakeSyncModel(loggedIn: true, nicename: 'reader')
          ..serverUrl = 'https://sync.example'
          ..hasLocalKey = true
          ..confirmed = true
          ..enabled = false
          ..buckets = <CloudSyncBucketStatus>[
            for (final name in cloudSyncBucketNames)
              CloudSyncBucketStatus(
                name: name,
                label: cloudSyncBucketLabels[name] ?? name,
                state: 'idle',
                detail: '尚未同步',
              ),
          ];
        await _pump(tester, model);

        expect(find.byKey(const Key('cloud_sync_enabled')), findsOneWidget);
        expect(
          find.byKey(const Key('cloud_sync_custom_passphrase_card')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('cloud_sync_pairing_section')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('cloud_sync_bucket_settings')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('cloud_sync_sign_out')), findsOneWidget);
        expect(
          tester
              .widget<FilledButton>(find.byKey(const Key('cloud_sync_now')))
              .onPressed,
          isNull,
        );
        expect(
          tester
              .widget<OutlinedButton>(
                find.byKey(const Key('cloud_sync_restore')),
              )
              .onPressed,
          isNull,
        );
        expect(
          find.byKey(const Key('cloud_sync_readiness_hint')),
          findsOneWidget,
        );
        expect(find.textContaining('开启云同步'), findsWidgets);

        await tester.tap(find.byKey(const Key('cloud_sync_enabled')));
        await tester.pumpAndSettle();

        expect(model.enabled, isTrue);
        expect(
          tester
              .widget<FilledButton>(find.byKey(const Key('cloud_sync_now')))
              .onPressed,
          isNotNull,
        );
        expect(
          tester
              .widget<OutlinedButton>(
                find.byKey(const Key('cloud_sync_restore')),
              )
              .onPressed,
          isNotNull,
        );
        expect(
          find.byKey(const Key('cloud_sync_readiness_hint')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'shared masked passphrase fields obscure by default and toggle with consistent visibility icons',
      (tester) async {
        // 1. First-run setup: custom passphrase + recovery input both obscured by default.
        final setupModel = _FakeSyncModel(loggedIn: true, nicename: 'reader');
        await _pump(tester, setupModel);

        Future<void> verifyMaskedField({
          required Key fieldKey,
          required Key toggleKey,
        }) async {
          TextField field() => tester.widget<TextField>(find.byKey(fieldKey));
          IconButton toggle() =>
              tester.widget<IconButton>(find.byKey(toggleKey));

          expect(field().obscureText, isTrue);
          expect(toggle().tooltip, '显示口令');
          expect((toggle().icon as Icon).icon, Icons.visibility_outlined);

          await tester.tap(find.byKey(toggleKey));
          await tester.pump();
          expect(field().obscureText, isFalse);
          expect(toggle().tooltip, '隐藏口令');
          expect((toggle().icon as Icon).icon, Icons.visibility_off_outlined);

          await tester.tap(find.byKey(toggleKey));
          await tester.pump();
          expect(field().obscureText, isTrue);
          expect(toggle().tooltip, '显示口令');
          expect((toggle().icon as Icon).icon, Icons.visibility_outlined);
        }

        await verifyMaskedField(
          fieldKey: const Key('cloud_sync_custom_passphrase_input'),
          toggleKey: const Key(
            'cloud_sync_custom_passphrase_toggle_visibility',
          ),
        );
        await verifyMaskedField(
          fieldKey: const Key('cloud_sync_recovery_input'),
          toggleKey: const Key('cloud_sync_recovery_toggle_visibility'),
        );

        // 2. Decrypt error recovery card: mismatch input uses the exact same convention.
        setupModel
          ..hasLocalKey = true
          ..enabled = true
          ..confirmed = true
          ..error = '密文已被篡改或密钥不正确';
        setupModel.notifyListeners();
        await tester.pumpAndSettle();
        await verifyMaskedField(
          fieldKey: const Key('cloud_sync_mismatch_recovery_input'),
          toggleKey: const Key('cloud_sync_mismatch_toggle_visibility'),
        );
      },
    );

    test(
      'CloudSyncController.hasLocalKey reflects local key presence across setup, pause, and sign-out',
      () async {
        final rig = _Rig();
        await rig.controller.load();
        expect(rig.controller.hasLocalKey, isFalse);
        expect(rig.controller.enabled, isFalse);

        await rig.controller.setServerUrl('https://sync.example');
        await rig.controller.enableWithRecoveryCode('CustomPass2026!');
        expect(rig.controller.hasLocalKey, isTrue);
        expect(rig.controller.enabled, isTrue);

        // Pausing keeps the local key intact.
        await rig.controller.setEnabled(false);
        expect(rig.controller.enabled, isFalse);
        expect(rig.controller.hasLocalKey, isTrue);

        // Signing out clears the local key.
        await rig.controller.signOut();
        expect(rig.controller.enabled, isFalse);
        expect(rig.controller.hasLocalKey, isFalse);
      },
    );

    testWidgets(
      'PopScope blocks Back navigation while recoveryCode is visible and confirms before leaving',
      (tester) async {
        final model = _FakeSyncModel(loggedIn: true, nicename: 'reader')
          ..enabled = true
          ..needsRecoveryConfirm = true
          ..recoveryCode = 'WNCG-AAAA-BBBB';

        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () {
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => CloudSyncScreen(model: model),
                      ),
                    );
                  },
                  child: const Text('打开云同步'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('打开云同步'));
        await tester.pumpAndSettle();
        expect(find.byType(CloudSyncScreen), findsOneWidget);

        // Press Back via AppBar back button -> confirmation dialog appears.
        await tester.tap(find.byType(BackButton));
        await tester.pumpAndSettle();
        expect(find.text('尚未确认保存恢复码'), findsOneWidget);
        expect(find.byType(CloudSyncScreen), findsOneWidget);

        // Cancel stays on CloudSyncScreen.
        await tester.tap(find.byKey(const Key('cloud_sync_leave_cancel')));
        await tester.pumpAndSettle();
        expect(find.byType(CloudSyncScreen), findsOneWidget);

        // Press Back again and confirm -> pops back to previous route.
        await tester.tap(find.byType(BackButton));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('cloud_sync_leave_confirm')));
        await tester.pumpAndSettle();
        expect(find.byType(CloudSyncScreen), findsNothing);
        expect(find.text('打开云同步'), findsOneWidget);
      },
    );

    testWidgets(
      'recovery panel uses primary copy button and secondary confirm button with uncopied warning dialog',
      (tester) async {
        final model = _FakeSyncModel(loggedIn: true, nicename: 'reader')
          ..enabled = true
          ..needsRecoveryConfirm = true
          ..recoveryCode = 'WNCG-8K4P-2M9Q-7V3X-5N1R';
        await _pump(tester, model);

        expect(
          tester.widget(find.byKey(const Key('cloud_sync_copy_recovery'))),
          isA<FilledButton>(),
        );
        expect(
          tester.widget(find.byKey(const Key('cloud_sync_confirm_recovery'))),
          isA<OutlinedButton>(),
        );

        // Tapping confirm before copying shows dialog with extra uncopied warning.
        await tester.tap(find.byKey(const Key('cloud_sync_confirm_recovery')));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(
          find.byKey(const Key('cloud_sync_confirm_recovery_uncopied_warning')),
          findsOneWidget,
        );

        // Cancelling keeps recovery code and does not call confirmRecoverySaved().
        await tester.tap(
          find.byKey(const Key('cloud_sync_confirm_recovery_cancel')),
        );
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(model.confirmed, isFalse);
        expect(
          find.byKey(const Key('cloud_sync_recovery_code')),
          findsOneWidget,
        );

        // After copying, confirmation dialog omits the uncopied warning and confirms.
        await tester.tap(find.byKey(const Key('cloud_sync_copy_recovery')));
        await tester.pumpAndSettle();
        expect(model.copied, 'WNCG-8K4P-2M9Q-7V3X-5N1R');

        await tester.tap(find.byKey(const Key('cloud_sync_confirm_recovery')));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(
          find.byKey(const Key('cloud_sync_confirm_recovery_uncopied_warning')),
          findsNothing,
        );
        await tester.tap(
          find.byKey(const Key('cloud_sync_confirm_recovery_confirm')),
        );
        await tester.pumpAndSettle();
        expect(model.confirmed, isTrue);
        expect(find.byKey(const Key('cloud_sync_recovery_code')), findsNothing);
      },
    );

    testWidgets(
      'validates server URL inline on edit and expands self-hosted setup help',
      (tester) async {
        final model = _FakeSyncModel(loggedIn: true, nicename: 'reader');
        await _pump(tester, model);

        // Setup help is collapsed by default and expands on tap.
        expect(
          find.byKey(const Key('cloud_sync_setup_help_content')),
          findsNothing,
        );
        await tester.tap(find.byKey(const Key('cloud_sync_setup_help_toggle')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('cloud_sync_setup_help_content')),
          findsOneWidget,
        );
        expect(find.textContaining('自建'), findsWidgets);
        expect(find.textContaining('HTTPS'), findsWidgets);

        // Typing an invalid URL shows inline error immediately without tapping sync.
        await tester.enterText(
          find.byKey(const Key('cloud_sync_server_url')),
          'http://example.com',
        );
        await tester.pump();
        final invalidField = tester.widget<TextField>(
          find.byKey(const Key('cloud_sync_server_url')),
        );
        expect(invalidField.decoration?.errorText, '同步服务地址必须使用 https://');
        expect(model.calls, isEmpty);

        // Fixing to a valid HTTPS URL clears the inline error.
        await tester.enterText(
          find.byKey(const Key('cloud_sync_server_url')),
          'https://sync.example.com',
        );
        await tester.pump();
        final validField = tester.widget<TextField>(
          find.byKey(const Key('cloud_sync_server_url')),
        );
        expect(validField.decoration?.errorText, isNull);
      },
    );

    testWidgets(
      'restore from cloud requires merge-semantics confirmation and isolates error-styled sign-out below divider',
      (tester) async {
        final model = _FakeSyncModel(loggedIn: true, nicename: 'reader')
          ..enabled = true
          ..confirmed = true
          ..serverUrl = 'https://sync.example.com';
        await _pump(tester, model);

        // Tapping restore opens confirmation dialog explaining merge behavior.
        await tester.tap(find.byKey(const Key('cloud_sync_restore')));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(find.textContaining('合并'), findsWidgets);
        expect(model.calls, isNot(contains('restore')));

        // Cancel aborts restoreFromCloud().
        await tester.tap(find.byKey(const Key('cloud_sync_restore_cancel')));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(model.calls, isNot(contains('restore')));

        // Confirm executes restoreFromCloud().
        await tester.tap(find.byKey(const Key('cloud_sync_restore')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('cloud_sync_restore_confirm')));
        await tester.pumpAndSettle();
        expect(model.calls, contains('restore'));

        // Sign-out sits below a divider and uses error color styling.
        final dividerFinder = find.byKey(
          const Key('cloud_sync_sign_out_divider'),
        );
        final signOutFinder = find.byKey(const Key('cloud_sync_sign_out'));
        expect(dividerFinder, findsOneWidget);
        expect(signOutFinder, findsOneWidget);
        expect(
          tester.getTopLeft(signOutFinder).dy,
          greaterThan(tester.getTopLeft(dividerFinder).dy),
        );
        final signOutButton = tester.widget<TextButton>(signOutFinder);
        final element = tester.element(signOutFinder);
        final expectedErrorColor = Theme.of(element).colorScheme.error;
        expect(
          signOutButton.style?.foregroundColor?.resolve(<WidgetState>{}),
          expectedErrorColor,
        );
      },
    );

    testWidgets(
      'pairing splits existing-device and new-device subsections with selectable copyable pair code and expiry note',
      (tester) async {
        final model = _FakeSyncModel(loggedIn: true, nicename: 'reader')
          ..enabled = true
          ..confirmed = true
          ..serverUrl = 'https://sync.example.com'
          ..pairCode = '482915';
        await _pump(tester, model);

        final existingSection = find.byKey(
          const Key('cloud_sync_pairing_existing_section'),
        );
        final newSection = find.byKey(
          const Key('cloud_sync_pairing_new_section'),
        );
        expect(existingSection, findsOneWidget);
        expect(newSection, findsOneWidget);

        // Generated 6-digit pair code is selectable, copyable, and shows 5-minute expiry.
        final pairCodeFinder = find.descendant(
          of: existingSection,
          matching: find.byKey(const Key('cloud_sync_pair_code')),
        );
        expect(pairCodeFinder, findsOneWidget);
        expect(tester.widget(pairCodeFinder), isA<SelectableText>());
        expect(
          find.descendant(of: existingSection, matching: find.text('482915')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: existingSection, matching: find.text('5 分钟内有效')),
          findsOneWidget,
        );

        final copyPairFinder = find.descendant(
          of: existingSection,
          matching: find.byKey(const Key('cloud_sync_copy_pair_code')),
        );
        expect(copyPairFinder, findsOneWidget);
        await tester.tap(copyPairFinder);
        await tester.pumpAndSettle();
        expect(model.copied, '482915');

        // New-device inputs and actions live in the new-device subsection.
        expect(
          find.descendant(
            of: newSection,
            matching: find.byKey(const Key('cloud_sync_pair_input')),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: newSection,
            matching: find.byKey(const Key('cloud_sync_recovery_input')),
          ),
          findsOneWidget,
        );
      },
    );
  });

  group('account scoping, migration, write hooks, and bucket fixes', () {
    test(
      'account switch isolates secrets, tokens, and metadata, and switching back resumes without recovery code',
      () async {
        final dir = await Directory.systemTemp.createTemp('wnacg_cs_scope_');
        addTearDown(() async {
          await storage.closeStorage();
          if (await dir.exists()) {
            await dir.delete(recursive: true);
          }
        });
        await storage.initStorage(root: dir.path);

        String? activeScope = 'scope_account_a';
        var activeName = 'userA';
        var loggedIn = true;
        final server = _FakeSyncServer();
        final secrets = MemoryCloudSyncSecretStore();
        final local = StorageCloudSyncLocalStore(
          scopeProvider: () => activeScope,
        );
        final clock = ManualCloudSyncClock(DateTime.utc(2026, 1, 1));
        final controller = CloudSyncController(
          secrets: secrets,
          local: local,
          clock: clock,
          connectivity: const CloudSyncConnectivitySnapshot(onWifi: true),
          accountScopeProvider: () => activeScope,
          loginReader: () async => loggedIn
              ? CloudSyncLogin(
                  loggedIn: true,
                  nicename: activeName,
                  origin: 'https://www.wnacg.buzz',
                  cookie: _cookie,
                  accountScope: activeScope,
                )
              : const CloudSyncLogin.signedOut(),
          httpClient: _RecordingClient(server),
        );

        await controller.load();
        await controller.setServerUrl('https://sync-a.example');
        await controller.setEnabled(true);
        await controller.confirmRecoverySaved();
        expect(controller.enabled, isTrue);
        expect(
          secrets.values.containsKey(
            cloudSyncStorageKey('scope_account_a.$cloudSyncDataKeyName'),
          ),
          isTrue,
        );
        expect(
          secrets.values.containsKey(
            cloudSyncStorageKey('scope_account_a.$cloudSyncTokenName'),
          ),
          isTrue,
        );

        // Logout to guest scope: guest must not reuse account A's token or stay enabled.
        activeScope = null;
        loggedIn = false;
        await controller.handleAccountSessionChanged(
          previousScope: 'scope_account_a',
          nextScope: null,
        );
        expect(controller.enabled, isFalse);
        expect(controller.loggedIn, isFalse);
        expect(controller.serverUrl, isEmpty);

        // Switch to account B: completely isolated from account A.
        activeScope = 'scope_account_b';
        activeName = 'userB';
        loggedIn = true;
        await controller.handleAccountSessionChanged(
          previousScope: null,
          nextScope: 'scope_account_b',
        );
        expect(controller.enabled, isFalse);
        expect(controller.serverUrl, isEmpty);
        expect(
          secrets.values.containsKey(
            cloudSyncStorageKey('scope_account_b.$cloudSyncDataKeyName'),
          ),
          isFalse,
        );

        // Switch back to account A: resumes automatically without recovery code.
        activeScope = 'scope_account_a';
        activeName = 'userA';
        await controller.handleAccountSessionChanged(
          previousScope: 'scope_account_b',
          nextScope: 'scope_account_a',
        );
        expect(controller.enabled, isTrue);
        expect(controller.needsRecoveryConfirm, isFalse);
        expect(controller.serverUrl, 'https://sync-a.example');
      },
    );

    test(
      'first launch after upgrade migrates legacy unscoped secrets and device metadata once into active account scope',
      () async {
        final dir = await Directory.systemTemp.createTemp('wnacg_cs_migrate_');
        addTearDown(() async {
          await storage.closeStorage();
          if (await dir.exists()) {
            await dir.delete(recursive: true);
          }
        });
        await storage.initStorage(root: dir.path);

        final legacyKey = generateDataKey();
        final secrets = MemoryCloudSyncSecretStore();
        await secrets.write(cloudSyncDataKeyName, base64Encode(legacyKey));
        await secrets.write(cloudSyncTokenName, 'legacy-token');
        await storage.writeProperty(
          cloudSyncDeviceMetaKey,
          jsonEncode(<String, Object?>{
            'v': 1,
            'serverUrl': 'https://legacy.example',
            'enabled': true,
            'recoveryConfirmed': true,
          }),
        );

        String? activeScope = 'migrated_scope_a';
        final local = StorageCloudSyncLocalStore(
          scopeProvider: () => activeScope,
        );
        final controller = CloudSyncController(
          secrets: secrets,
          local: local,
          clock: ManualCloudSyncClock(DateTime.utc(2026, 1, 1)),
          connectivity: const CloudSyncConnectivitySnapshot(onWifi: true),
          accountScopeProvider: () => activeScope,
          loginReader: () async => CloudSyncLogin(
            loggedIn: true,
            nicename: 'legacyUser',
            origin: 'https://www.wnacg.buzz',
            cookie: _cookie,
            accountScope: activeScope,
          ),
          httpClient: _RecordingClient(_FakeSyncServer()),
        );

        await controller.load();
        expect(controller.enabled, isTrue);
        expect(controller.serverUrl, 'https://legacy.example');
        expect(await secrets.read(cloudSyncDataKeyName), isNull);
        expect(await secrets.read(cloudSyncTokenName), isNull);
        expect(
          await secrets.read('migrated_scope_a.$cloudSyncDataKeyName'),
          base64Encode(legacyKey),
        );
        expect(
          await secrets.read('migrated_scope_a.$cloudSyncTokenName'),
          'legacy-token',
        );
        expect(await storage.readProperty(cloudSyncDeviceMetaKey), isEmpty);

        // Account B must not inherit migrated legacy secrets or metadata.
        activeScope = 'other_scope_b';
        await controller.handleAccountSessionChanged(
          previousScope: 'migrated_scope_a',
          nextScope: 'other_scope_b',
        );
        expect(controller.enabled, isFalse);
        expect(controller.serverUrl, isEmpty);
      },
    );

    test(
      'local storage commits mark only affected buckets dirty while inbound Cloud Sync writes suppress notifications',
      () async {
        final dir = await Directory.systemTemp.createTemp('wnacg_cs_hooks_');
        addTearDown(() async {
          configureSharedCloudSyncControllerForTest(null);
          await storage.closeStorage();
          if (await dir.exists()) {
            await dir.delete(recursive: true);
          }
        });
        await storage.initStorage(root: dir.path);

        const scope = 'hooks_scope_a';
        final server = _FakeSyncServer();
        final secrets = MemoryCloudSyncSecretStore();
        final local = StorageCloudSyncLocalStore(scopeProvider: () => scope);
        final clock = ManualCloudSyncClock(DateTime.utc(2026, 1, 1));
        final controller = CloudSyncController(
          secrets: secrets,
          local: local,
          clock: clock,
          connectivity: const CloudSyncConnectivitySnapshot(onWifi: true),
          accountScopeProvider: () => scope,
          loginReader: () async => const CloudSyncLogin(
            loggedIn: true,
            nicename: 'hookUser',
            origin: 'https://www.wnacg.buzz',
            cookie: _cookie,
            accountScope: scope,
          ),
          httpClient: _RecordingClient(server),
          automatic: false,
        );
        configureSharedCloudSyncControllerForTest(controller);
        registerCloudSyncWriteHooks();

        await controller.load();
        await controller.setServerUrl('https://sync-hooks.example');
        await controller.setEnabled(true);
        await controller.confirmRecoverySaved();
        controller.scheduler.reset();

        // Local setting write marks only 'settings' dirty.
        await storage.writeProperty('showViewedMark', 'true');
        clock.advance(const Duration(seconds: 46));
        expect(controller.scheduler.dueBuckets(), <String>['settings']);
        await controller.flushAutomatic();
        expect(controller.scheduler.dueBuckets(), isEmpty);

        // Local recommend feedback write marks only 'recommend' dirty.
        await storage.upsertRecommendFeedbackRow(
          const storage.RecommendFeedbackRow(
            accountScope: scope,
            styleId: 'default',
            workId: 88,
            vote: -1,
            tagsJson: '[]',
            updatedAt: 1700000000088,
          ),
        );
        clock.advance(const Duration(seconds: 46));
        expect(controller.scheduler.dueBuckets(), <String>['recommend']);
        controller.scheduler.reset();

        // Local history write marks only 'history' dirty.
        await history_store.saveViewInfo(
          const ComicSimple(
            id: 99,
            cover: 'https://example.test/99.jpg',
            title: 'History Comic',
            favouriteId: 0,
          ),
          initialRank: 2,
        );
        clock.advance(const Duration(seconds: 46));
        expect(controller.scheduler.dueBuckets(), <String>['history']);
        controller.scheduler.reset();

        // Inbound Cloud Sync writes must NOT re-dirty any buckets.
        await local.writeProperties(<String, String>{
          'showViewedMark': 'false',
          portableDiscoverEnabledKey: 'true',
        });
        await local.writeHistory(const <CloudSyncHistoryRow>[
          CloudSyncHistoryRow(
            id: 100,
            title: 'Remote Comic',
            page: 4,
            at: 1700000000100,
          ),
        ]);
        clock.advance(const Duration(seconds: 46));
        expect(controller.scheduler.dueBuckets(), isEmpty);
      },
    );

    test(
      'discover bucket exports, merges, and materializes feedExclusionsEnabled and parses legacy payloads without it',
      () {
        final exported = exportCloudSyncBuckets(
          properties: const <String, String>{
            cloudSyncDiscoverEnabledKey: 'true',
            cloudSyncDiscoverFeedExclusionsEnabledKey: 'true',
          },
          history: const <CloudSyncHistoryRow>[],
          stamps: const CloudSyncStampBook(),
          nowMs: 1000,
          bucketNames: const <String>{'discover'},
        );
        final discoverDoc = exported.buckets['discover']!;
        expect(cloudSyncBucketIsEmpty('discover', discoverDoc), isFalse);
        expect((discoverDoc['feedExclusionsEnabled'] as Map)['value'], 'true');

        final merged = mergeCloudSyncBucket(
          'discover',
          discoverDoc,
          <String, Object?>{
            'v': 1,
            'feedExclusionsEnabled': <String, Object?>{
              'value': 'false',
              'at': 2000,
            },
          },
        );
        final materialized = materializeCloudSyncBuckets(
          currentProperties: const <String, String>{},
          buckets: <String, Map<String, Object?>>{'discover': merged.document},
        );
        expect(
          materialized.properties[cloudSyncDiscoverFeedExclusionsEnabledKey],
          'false',
        );

        // Older cloud snapshot without feedExclusionsEnabled parses cleanly.
        final legacyMaterialized = materializeCloudSyncBuckets(
          currentProperties: const <String, String>{},
          buckets: <String, Map<String, Object?>>{
            'discover': <String, Object?>{
              'v': 1,
              'enabled': <String, Object?>{'value': 'true', 'at': 500},
            },
          },
        );
        expect(
          legacyMaterialized.properties.containsKey(
            cloudSyncDiscoverFeedExclusionsEnabledKey,
          ),
          isFalse,
        );
      },
    );

    test(
      'recommend bucket merge preserves empty-tag dislikes and drops empty-tag likes or non-list tags',
      () {
        final localDoc = <String, Object?>{
          'v': 2,
          'enabled': true,
          'activeStyleId': 'default',
          'styles': <Map<String, Object?>>[
            <String, Object?>{
              'id': 'default',
              'name': '综合',
              'feedback': <String, Object?>{
                '101': <String, Object?>{
                  'v': -1,
                  'tags': const <String>[],
                  'at': 100,
                },
                '102': <String, Object?>{
                  'v': 1,
                  'tags': const <String>[],
                  'at': 100,
                },
                '103': <String, Object?>{
                  'v': -1,
                  'tags': 'not-a-list',
                  'at': 100,
                },
              },
            },
          ],
        };
        final remoteDoc = <String, Object?>{
          'v': 2,
          'enabled': true,
          'activeStyleId': 'default',
          'styles': <Map<String, Object?>>[
            <String, Object?>{
              'id': 'default',
              'name': '综合',
              'feedback': <String, Object?>{
                '104': <String, Object?>{
                  'v': -1,
                  'tags': const <Object?>[42, null],
                  'at': 200,
                },
                '105': <String, Object?>{
                  'v': 1,
                  'tags': const <String>['日常'],
                  'at': 200,
                },
              },
            },
          ],
        };

        final merged = mergeCloudSyncBucket('recommend', localDoc, remoteDoc);
        final fb = _defaultFeedback(merged.document);
        expect(fb.containsKey('101'), isTrue);
        expect((fb['101'] as Map)['v'], -1);
        expect((fb['101'] as Map)['tags'], const <String>[]);
        expect(fb.containsKey('102'), isFalse);
        expect(fb.containsKey('103'), isFalse);
        expect(fb.containsKey('104'), isTrue);
        expect((fb['104'] as Map)['tags'], const <String>[]);
        expect(fb.containsKey('105'), isTrue);
      },
    );
  });
}

Uint8List _hex(String text) {
  final out = Uint8List(text.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(text.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

Map<String, Object?> _defaultFeedback(Map<String, Object?> document) {
  final direct = document['feedback'];
  if (direct is Map) {
    return direct.map((key, value) => MapEntry(key.toString(), value));
  }
  final styles = document['styles'];
  if (styles is! List) {
    return <String, Object?>{};
  }
  for (final raw in styles) {
    if (raw is Map && raw['id'] == 'default' && raw['feedback'] is Map) {
      final feedback = raw['feedback'] as Map;
      return feedback.map((key, value) => MapEntry(key.toString(), value));
    }
  }
  return <String, Object?>{};
}

String _recommend(Map<String, Object?> feedback) {
  return jsonEncode(<String, Object?>{
    'v': 2,
    'enabled': true,
    'activeStyleId': 'default',
    'styles': <Map<String, Object?>>[
      <String, Object?>{
        'id': 'default',
        'name': '综合',
        'at': 20,
        'feedback': feedback,
      },
    ],
    'at': 20,
    'rev': 1,
    'seq': 1,
  });
}

Uint8List _dataKey(MemoryCloudSyncSecretStore secrets) {
  return Uint8List.fromList(
    base64Decode(secrets.values[cloudSyncStorageKey(cloudSyncDataKeyName)]!),
  );
}

Uint8List _wrapped(MemoryCloudSyncSecretStore secrets) {
  return Uint8List.fromList(
    base64Decode(secrets.values[cloudSyncStorageKey(cloudSyncWrappedKeyName)]!),
  );
}

void _setRev(MemoryCloudSyncLocalStore local, String bucket, int rev) {
  final meta =
      jsonDecode(local.properties[cloudSyncDeviceMetaKey]!)
          as Map<String, dynamic>;
  meta['revs'] = <String, int>{bucket: rev};
  local.properties[cloudSyncDeviceMetaKey] = jsonEncode(meta);
}

void _expectCookieAbsent(_Rig rig) {
  expect(rig.secrets.values.values.join('\n').contains(_cookie), isFalse);
  expect(
    rig.local.properties[cloudSyncDeviceMetaKey]!.contains(_cookie),
    isFalse,
  );
}

class _Stored {
  _Stored(this.rev, this.bytes);

  final int rev;
  final Uint8List bytes;
}

class _Call {
  _Call({
    required this.method,
    required this.path,
    required this.body,
    required this.ifMatch,
    required this.authorization,
  });

  final String method;
  final String path;
  final String body;
  final String? ifMatch;
  final String? authorization;
}

class _FakeSyncServer {
  final List<_Call> calls = <_Call>[];
  final Map<String, _Stored> buckets = <String, _Stored>{};
  String? pairBlob;
  bool alwaysConflict = false;
  int failPuts = 0;
  String? failPutBucket;
  int? failAllWithStatus;
  bool failDelete = false;
  String? putResponseSha256Override;
  Completer<void>? putGate;
  Duration? requestDelay;
  int _activeGets = 0;
  int _activeHistoryPuts = 0;
  int _activeNonHistoryPuts = 0;
  int maxConcurrentGets = 0;
  int maxConcurrentHistoryPuts = 0;
  int maxConcurrentNonHistoryPuts = 0;
  int maxConcurrentTotalPuts = 0;

  void resetConcurrencyStats() {
    _activeGets = 0;
    _activeHistoryPuts = 0;
    _activeNonHistoryPuts = 0;
    maxConcurrentGets = 0;
    maxConcurrentHistoryPuts = 0;
    maxConcurrentNonHistoryPuts = 0;
    maxConcurrentTotalPuts = 0;
  }

  Future<http.StreamedResponse> handle(http.BaseRequest request) async {
    final body = request is http.Request ? request.body : '';
    final call = _Call(
      method: request.method,
      path: request.url.path,
      body: body,
      ifMatch: request.headers['if-match'],
      authorization: request.headers['authorization'],
    );
    calls.add(call);
    if (request.method == 'POST' && request.url.path.endsWith('/v1/session')) {
      return _json(200, <String, Object?>{
        'token': 'sync-token-1',
        'sync_user_id': 'user-1',
        'nicename': 'reader',
      });
    }
    if (request.method == 'DELETE' &&
        request.url.path.endsWith('/v1/session')) {
      if (failDelete) {
        return _json(500, const <String, Object?>{});
      }
      return _json(204, const <String, Object?>{});
    }
    if (request.method == 'POST' && request.url.path.endsWith('/v1/pair')) {
      final decoded = body.isEmpty
          ? const <String, Object?>{}
          : (jsonDecode(body) as Map).map(
              (key, value) => MapEntry(key.toString(), value),
            );
      final action = decoded['action'];
      if (action == 'create') {
        return _json(200, const <String, Object?>{
          'code': '654321',
          'expires_at': 1700000000,
        });
      }
      if (action == 'offer') {
        pairBlob = decoded['blob'] as String;
        return _json(200, const <String, Object?>{'ok': true});
      }
      return _json(200, <String, Object?>{'ok': true, 'blob': pairBlob ?? ''});
    }
    final name = request.url.path.split('/').last;
    if (request.method == 'GET') {
      _activeGets++;
      if (_activeGets > maxConcurrentGets) {
        maxConcurrentGets = _activeGets;
      }
      try {
        if (requestDelay != null) {
          await Future<void>.delayed(requestDelay!);
        }
        if (failAllWithStatus != null) {
          return _json(failAllWithStatus!, const <String, Object?>{});
        }
        final stored = buckets[name];
        if (stored == null) {
          return _json(404, const <String, Object?>{});
        }
        return _json(200, _bucketJson(stored));
      } finally {
        _activeGets--;
      }
    }
    if (request.method == 'PUT') {
      if (name == 'history') {
        _activeHistoryPuts++;
        if (_activeHistoryPuts > maxConcurrentHistoryPuts) {
          maxConcurrentHistoryPuts = _activeHistoryPuts;
        }
      } else {
        _activeNonHistoryPuts++;
        if (_activeNonHistoryPuts > maxConcurrentNonHistoryPuts) {
          maxConcurrentNonHistoryPuts = _activeNonHistoryPuts;
        }
      }
      final totalPuts = _activeHistoryPuts + _activeNonHistoryPuts;
      if (totalPuts > maxConcurrentTotalPuts) {
        maxConcurrentTotalPuts = totalPuts;
      }
      try {
        if (putGate != null) {
          final pending = putGate!;
          putGate = null;
          await pending.future;
        }
        if (requestDelay != null) {
          await Future<void>.delayed(requestDelay!);
        }
        if (failAllWithStatus != null) {
          return _json(failAllWithStatus!, const <String, Object?>{});
        }
        if (failPuts > 0) {
          failPuts -= 1;
          return _json(500, const <String, Object?>{});
        }
        if (failPutBucket == name) {
          return _json(500, const <String, Object?>{});
        }
        final decoded = jsonDecode(body) as Map<String, dynamic>;
        final bytes = Uint8List.fromList(
          base64Decode(decoded['ciphertext'] as String),
        );
        final current = buckets[name];
        final sent = int.tryParse(call.ifMatch ?? '');
        if (current != null && (alwaysConflict || sent != current.rev)) {
          return _json(409, _bucketJson(current));
        }
        final saved = _Stored((current?.rev ?? 0) + 1, bytes);
        buckets[name] = saved;
        return _json(200, _bucketMetaJson(saved));
      } finally {
        if (name == 'history') {
          _activeHistoryPuts--;
        } else {
          _activeNonHistoryPuts--;
        }
      }
    }
    return _json(404, const <String, Object?>{});
  }

  Map<String, Object?> _bucketJson(_Stored stored) {
    return <String, Object?>{
      'rev': stored.rev,
      'ciphertext': base64Encode(stored.bytes),
      'sha256': sha256.convert(stored.bytes).toString(),
      'updated_at': 1700000000000,
    };
  }

  Map<String, Object?> _bucketMetaJson(_Stored stored) {
    return <String, Object?>{
      'rev': stored.rev,
      'sha256':
          putResponseSha256Override ?? sha256.convert(stored.bytes).toString(),
      'updated_at': 1700000000000,
    };
  }
}

http.StreamedResponse _json(int status, Map<String, Object?> body) {
  return http.StreamedResponse(
    Stream<List<int>>.value(utf8.encode(jsonEncode(body))),
    status,
    headers: const <String, String>{'content-type': 'application/json'},
  );
}

class _RecordingClient extends http.BaseClient {
  _RecordingClient(this.server);

  final _FakeSyncServer server;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    return server.handle(request);
  }
}

class _FlakyLocalStore extends MemoryCloudSyncLocalStore {
  Object? throwOnRead;

  @override
  Future<CloudSyncLocalSnapshot> read({Set<String>? buckets}) async {
    if (throwOnRead != null) {
      final error = throwOnRead!;
      throwOnRead = null;
      throw error;
    }
    return super.read(buckets: buckets);
  }
}

class _TrackingClient extends _RecordingClient {
  _TrackingClient(super.server, {required this.onClose});

  final void Function() onClose;

  @override
  void close() {
    onClose();
    super.close();
  }
}

class _CountingLocalStore extends MemoryCloudSyncLocalStore {
  int readCount = 0;
  int metaWriteCount = 0;
  Set<String>? lastReadBuckets;

  void resetCounts() {
    readCount = 0;
    metaWriteCount = 0;
    lastReadBuckets = null;
  }

  @override
  Future<CloudSyncLocalSnapshot> read({Set<String>? buckets}) {
    readCount++;
    lastReadBuckets = buckets == null ? null : Set<String>.from(buckets);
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

class _CountingSecretStore extends MemoryCloudSyncSecretStore {
  final Map<String, int> readCounts = <String, int>{};
  final Map<String, int> deleteCounts = <String, int>{};

  void resetCounts() {
    readCounts.clear();
    deleteCounts.clear();
  }

  @override
  Future<String?> read(String name) {
    readCounts[name] = (readCounts[name] ?? 0) + 1;
    return super.read(name);
  }

  @override
  Future<void> delete(String name) {
    deleteCounts[name] = (deleteCounts[name] ?? 0) + 1;
    return super.delete(name);
  }
}

Uint8List _referencePoly1305BigInt(Uint8List message, Uint8List key) {
  final polyP = (BigInt.one << 130) - BigInt.from(5);
  final two128 = BigInt.one << 128;
  final rBytes = Uint8List.fromList(key.sublist(0, 16));
  rBytes[3] &= 15;
  rBytes[7] &= 15;
  rBytes[11] &= 15;
  rBytes[15] &= 15;
  rBytes[4] &= 252;
  rBytes[8] &= 252;
  rBytes[12] &= 252;

  BigInt leBigInt(Uint8List bytes) {
    var value = BigInt.zero;
    for (var i = bytes.length - 1; i >= 0; i--) {
      value = (value << 8) | BigInt.from(bytes[i]);
    }
    return value;
  }

  final r = leBigInt(rBytes);
  final s = leBigInt(Uint8List.fromList(key.sublist(16, 32)));
  var acc = BigInt.zero;
  for (var offset = 0; offset < message.length; offset += 16) {
    final take = message.length - offset < 16 ? message.length - offset : 16;
    final block = Uint8List(take + 1);
    block.setRange(0, take, message, offset);
    block[take] = 1;
    acc = ((acc + leBigInt(block)) * r) % polyP;
  }
  acc = (acc + s) % two128;
  final out = Uint8List(16);
  var current = acc;
  final mask = BigInt.from(0xff);
  for (var i = 0; i < 16; i++) {
    out[i] = (current & mask).toInt();
    current = current >> 8;
  }
  return out;
}

void _populateAllEightBuckets(MemoryCloudSyncLocalStore local) {
  final lists = encodeReadingList(<SharedWork>[
    const SharedWork(id: 3, title: 'listed'),
  ]);
  local.properties.addAll(<String, String>{
    'showViewedMark': 'true',
    cloudSyncThemeLightKey: '{"seed":1}',
    cloudSyncRecommendKey: jsonEncode(<String, Object?>{
      'v': 2,
      'enabled': true,
      'activeStyleId': 'default',
      'styles': <Map<String, Object?>>[
        <String, Object?>{
          'id': 'default',
          'name': '综合',
          'at': 5,
          'feedback': <String, Object?>{
            '42': <String, Object?>{
              'v': 1,
              'tags': <String>['soft'],
              'at': 9,
            },
          },
          'folder': <String, Object?>{
            'fid': 1,
            'name': 'fav',
            'ids': <int>[4, 5, 6],
            'whole': true,
          },
        },
      ],
      'at': 6,
      'seq': 2,
    }),
    cloudSyncListsKey: jsonEncode(<String, Object?>{
      'v': 1,
      'lists': <Map<String, String>>[
        <String, String>{'id': 'l1', 'name': 'mine', 'works': lists},
      ],
    }),
    cloudSyncShelfKey: jsonEncode(<String, Object?>{
      'v': 1,
      'items': <String, Object?>{
        '9': <String, Object?>{
          't': 'later',
          'tags': <String>['mark'],
          'at': 4,
        },
      },
    }),
    cloudSyncDiscoverEnabledKey: 'true',
    cloudSyncDiscoverUpdatesKey: jsonEncode(<String, Object?>{
      'v': 1,
      'rules': <Map<String, String>>[
        <String, String>{'id': 'u1', 'name': 'follow'},
      ],
    }),
  });
  local.history.add(
    const CloudSyncHistoryRow(id: 2, title: 'second', page: 3, at: 8),
  );
}

class _Rig {
  _Rig({
    this.onWifi = true,
    _FakeSyncServer? server,
    Future<CloudSyncLogin> Function()? loginReader,
  }) : clock = ManualCloudSyncClock(DateTime.utc(2026, 1, 1)),
       secrets = MemoryCloudSyncSecretStore(),
       local = _FlakyLocalStore(),
       server = server ?? _FakeSyncServer() {
    client = _RecordingClient(this.server);
    controller = CloudSyncController(
      secrets: secrets,
      local: local,
      clock: clock,
      connectivity: CloudSyncConnectivitySnapshot(onWifi: onWifi),
      loginReader:
          loginReader ??
          () async => const CloudSyncLogin(
            loggedIn: true,
            nicename: 'reader',
            origin: 'https://www.wnacg.buzz',
            cookie: _cookie,
          ),
      httpClient: client,
    );
  }

  final bool onWifi;
  final ManualCloudSyncClock clock;
  final MemoryCloudSyncSecretStore secrets;
  final _FlakyLocalStore local;
  final _FakeSyncServer server;
  late final _RecordingClient client;
  late final CloudSyncController controller;

  Future<void> enable() async {
    await controller.load();
    await controller.setServerUrl('https://sync.example');
    await controller.setEnabled(true);
  }
}

class _FakeSyncModel extends CloudSyncScreenModel {
  _FakeSyncModel({required this.loggedIn, this.nicename});

  @override
  bool ready = false;

  @override
  bool loggedIn;

  @override
  String? nicename;

  @override
  String serverUrl = '';

  @override
  bool enabled = false;

  @override
  bool hasLocalKey = false;

  @override
  bool busy = false;

  @override
  String? recoveryCode;

  @override
  bool needsRecoveryConfirm = false;

  @override
  String? message;

  @override
  String? error;

  @override
  String? viewLogCleanNotice;

  @override
  String? pairCode;

  @override
  List<CloudSyncBucketStatus> buckets = const <CloudSyncBucketStatus>[];

  final List<String> calls = <String>[];
  String? copied;
  bool confirmed = false;
  int loadCalls = 0;

  @override
  Future<void> load() async {
    loadCalls += 1;
    ready = true;
    notifyListeners();
  }

  @override
  Future<void> setServerUrl(String url) async {
    final trimmed = url.trim();
    if (trimmed.isNotEmpty && !trimmed.startsWith('https://')) {
      error = '同步服务地址必须使用 https://';
      notifyListeners();
      return;
    }
    serverUrl = trimmed;
    error = null;
    notifyListeners();
  }

  @override
  Future<void> setEnabled(bool value) async {
    calls.add('setEnabled:$value');
    if (!loggedIn) {
      error = '请先登录 wnacg 官网，再开启云同步';
      notifyListeners();
      return;
    }
    if (value && !serverUrl.startsWith('https://')) {
      error = '同步服务地址必须使用 https://';
      notifyListeners();
      return;
    }
    enabled = value;
    if (value) {
      hasLocalKey = true;
    }
    if (value && !confirmed) {
      recoveryCode = 'WNCG-AAAA-BBBB-CCCC-DDDD-EEEE-FFFF-GGGG-HHHH';
      needsRecoveryConfirm = true;
    }
    notifyListeners();
  }

  @override
  Future<void> confirmRecoverySaved() async {
    confirmed = true;
    recoveryCode = null;
    needsRecoveryConfirm = false;
    notifyListeners();
  }

  @override
  Future<void> restoreWithRecoveryCode(String code) async {
    calls.add('restoreCode:$serverUrl');
    notifyListeners();
  }

  @override
  Future<void> showPairCode() async {
    calls.add('showPairCode:$serverUrl');
    notifyListeners();
  }

  @override
  Future<void> joinWithPairCode(String code) async {
    calls.add('joinPair:$serverUrl');
    notifyListeners();
  }

  @override
  Future<void> syncNow() async {
    calls.add('syncNow');
    calls.add('syncNow:$serverUrl');
    notifyListeners();
  }

  @override
  Future<void> restoreFromCloud() async {
    calls.add('restore');
    calls.add('restore:$serverUrl');
    notifyListeners();
  }

  @override
  Future<void> signOut() async {
    calls.add('signOut');
    enabled = false;
    hasLocalKey = false;
    recoveryCode = null;
    needsRecoveryConfirm = false;
    notifyListeners();
  }

  @override
  Future<void> copyText(String text) async {
    copied = text;
    message = '已复制';
    notifyListeners();
  }
}

Future<void> _pump(
  WidgetTester tester,
  CloudSyncScreenModel model, {
  Future<bool> Function(BuildContext context)? onLogin,
}) async {
  tester.view.physicalSize = const Size(1200, 2800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      home: CloudSyncScreen(model: model, onLogin: onLogin),
    ),
  );
  await tester.pump();
}

class _ThrowingClient extends http.BaseClient {
  _ThrowingClient(this.error);

  final Object error;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    throw error;
  }
}

class _FixedResponseClient extends http.BaseClient {
  _FixedResponseClient(this.statusCode, this.body);

  final int statusCode;
  final String body;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    return http.StreamedResponse(
      Stream<List<int>>.value(utf8.encode(body)),
      statusCode,
      headers: const <String, String>{'content-type': 'application/json'},
    );
  }
}
