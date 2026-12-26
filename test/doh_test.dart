import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/doh.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/configs/doh.dart';

/// Builds a valid RFC 1035 DNS response packet containing the given answers.
Uint8List _buildDnsResponse({
  required String host,
  required int queryType,
  required List<({int type, int ttl, Uint8List rdata})> answers,
  int rcode = 0,
  bool isResponse = true,
  bool useCompressionPointer = true,
}) {
  final builder = BytesBuilder(copy: false);
  final flags = (isResponse ? 0x8180 : 0x0100) | (rcode & 0x0F);
  // Header
  builder.add(<int>[
    0x00, 0x00, // ID
    (flags >> 8) & 0xFF, flags & 0xFF,
    0x00, 0x01, // QDCOUNT = 1
    (answers.length >> 8) & 0xFF, answers.length & 0xFF, // ANCOUNT
    0x00, 0x00, // NSCOUNT
    0x00, 0x00, // ARCOUNT
  ]);
  // Question
  for (final label in host.split('.')) {
    final bytes = ascii.encode(label);
    builder.addByte(bytes.length);
    builder.add(bytes);
  }
  builder.addByte(0x00);
  builder.add(<int>[
    (queryType >> 8) & 0xFF, queryType & 0xFF,
    0x00, 0x01, // IN
  ]);
  // Answers
  for (final answer in answers) {
    if (useCompressionPointer) {
      builder.add(const <int>[0xC0, 0x0C]); // Pointer to question name
    } else {
      for (final label in host.split('.')) {
        final bytes = ascii.encode(label);
        builder.addByte(bytes.length);
        builder.add(bytes);
      }
      builder.addByte(0x00);
    }
    builder.add(<int>[
      (answer.type >> 8) & 0xFF,
      answer.type & 0xFF,
      0x00, 0x01, // IN
      (answer.ttl >> 24) & 0xFF,
      (answer.ttl >> 16) & 0xFF,
      (answer.ttl >> 8) & 0xFF,
      answer.ttl & 0xFF,
      (answer.rdata.length >> 8) & 0xFF,
      answer.rdata.length & 0xFF,
    ]);
    builder.add(answer.rdata);
  }
  return builder.takeBytes();
}

int _extractQueryType(Uint8List wireQuery) {
  var offset = 12;
  while (offset < wireQuery.length && wireQuery[offset] != 0) {
    offset += 1 + wireQuery[offset];
  }
  offset += 1; // root label
  final data = ByteData.sublistView(wireQuery);
  return data.getUint16(offset);
}

void main() {
  group('DNS wire format & validation', () {
    test(
      'encodes and decodes A and AAAA records with compression pointers',
      () {
        final aQuery = encodeDnsQuery(
          'www.wnacg.buzz',
          recordType: dnsRecordTypeA,
        );
        expect(_extractQueryType(aQuery), dnsRecordTypeA);

        final aPacket = _buildDnsResponse(
          host: 'www.wnacg.buzz',
          queryType: dnsRecordTypeA,
          answers: <({int type, int ttl, Uint8List rdata})>[
            (
              type: dnsRecordTypeA,
              ttl: 300,
              rdata: Uint8List.fromList(const <int>[104, 21, 10, 20]),
            ),
          ],
        );
        final aRecords = decodeDnsResponse(aPacket);
        expect(aRecords, hasLength(1));
        expect(aRecords.first.address.address, '104.21.10.20');
        expect(aRecords.first.ttlSeconds, 300);

        final aaaaPacket = _buildDnsResponse(
          host: 'www.wnacg.buzz',
          queryType: dnsRecordTypeAaaa,
          answers: <({int type, int ttl, Uint8List rdata})>[
            (
              type: dnsRecordTypeAaaa,
              ttl: 600,
              rdata: InternetAddress('2606:4700:3030::6815:a14').rawAddress,
            ),
          ],
        );
        final aaaaRecords = decodeDnsResponse(aaaaPacket);
        expect(aaaaRecords, hasLength(1));
        expect(aaaaRecords.first.address.type, InternetAddressType.IPv6);
        expect(aaaaRecords.first.ttlSeconds, 600);
      },
    );

    test(
      'rejects malformed, truncated, non-zero RCODE, and pointer-loop packets',
      () {
        expect(
          () => decodeDnsResponse(Uint8List.fromList(const <int>[1, 2, 3])),
          throwsA(isA<DohException>()),
        );
        final nxDomain = _buildDnsResponse(
          host: 'example.com',
          queryType: dnsRecordTypeA,
          answers: const [],
          rcode: 3,
        );
        expect(() => decodeDnsResponse(nxDomain), throwsA(isA<DohException>()));

        // Compression pointer loop at offset 12 pointing to offset 12.
        final loopPacket = Uint8List.fromList(const <int>[
          0x00,
          0x00,
          0x81,
          0x80,
          0x00,
          0x01,
          0x00,
          0x00,
          0x00,
          0x00,
          0x00,
          0x00,
          0xC0,
          0x0C,
          0x00,
          0x01,
          0x00,
          0x01,
        ]);
        expect(
          () => decodeDnsResponse(loopPacket),
          throwsA(isA<DohException>()),
        );
      },
    );

    test(
      'filters private, loopback, link-local, and multicast IP addresses',
      () {
        expect(
          isPublicRoutableAddress(InternetAddress('104.21.10.20')),
          isTrue,
        );
        expect(isPublicRoutableAddress(InternetAddress('1.1.1.1')), isTrue);
        expect(
          isPublicRoutableAddress(InternetAddress('2606:4700:4700::1111')),
          isTrue,
        );

        for (final blocked in const <String>[
          '127.0.0.1',
          '10.0.0.1',
          '172.16.0.1',
          '192.168.1.1',
          '169.254.1.1',
          '100.64.0.1',
          '0.0.0.0',
          '224.0.0.1',
          '::1',
          '::',
          'fc00::1',
          'fe80::1',
          'ff02::1',
          '::ffff:127.0.0.1',
          '::ffff:192.168.1.10',
        ]) {
          expect(
            isPublicRoutableAddress(InternetAddress(blocked)),
            isFalse,
            reason: '$blocked must be rejected as non-public',
          );
        }
      },
    );
  });

  group('DohResolver cache, TTL, and security guardrails', () {
    test('clamps TTL to [60s, 3600s] and expires entries accurately', () async {
      var now = DateTime.utc(2026, 1, 1, 12, 0, 0);
      var queryCalls = 0;

      final resolver = DohResolver(
        clock: () => now,
        queryTransport:
            ({
              required Uri endpoint,
              required Uint8List wireQuery,
              required List<String> bootstrapIps,
              required Duration timeout,
            }) async {
              queryCalls++;
              expect(endpoint.scheme, 'https');
              expect(bootstrapIps, isNotEmpty);
              final qType = _extractQueryType(wireQuery);
              if (qType == dnsRecordTypeA) {
                return _buildDnsResponse(
                  host: 'short-ttl.example',
                  queryType: dnsRecordTypeA,
                  answers: <({int type, int ttl, Uint8List rdata})>[
                    (
                      type: dnsRecordTypeA,
                      ttl: 5, // Below minimum -> clamped to 60s
                      rdata: Uint8List.fromList(const <int>[93, 184, 216, 34]),
                    ),
                  ],
                );
              }
              return _buildDnsResponse(
                host: 'short-ttl.example',
                queryType: dnsRecordTypeAaaa,
                answers: const [],
              );
            },
      );

      final first = await resolver.resolve(
        'short-ttl.example',
        provider: DohProvider.cloudflare,
      );
      expect(first.map((a) => a.address), <String>['93.184.216.34']);
      expect(queryCalls, 2); // 1 A + 1 AAAA

      // 30s later: still cached because 5s TTL was clamped up to 60s.
      now = now.add(const Duration(seconds: 30));
      final second = await resolver.resolve(
        'short-ttl.example',
        provider: DohProvider.cloudflare,
      );
      expect(second.map((a) => a.address), <String>['93.184.216.34']);
      expect(queryCalls, 2);

      // 61s total: expired -> re-queried.
      now = now.add(const Duration(seconds: 31));
      await resolver.resolve(
        'short-ttl.example',
        provider: DohProvider.cloudflare,
      );
      expect(queryCalls, 4);
    });

    test('evicts oldest entries once cache exceeds 256 hosts', () async {
      var queries = 0;
      final resolver = DohResolver(
        queryTransport:
            ({
              required Uri endpoint,
              required Uint8List wireQuery,
              required List<String> bootstrapIps,
              required Duration timeout,
            }) async {
              queries++;
              final qType = _extractQueryType(wireQuery);
              if (qType == dnsRecordTypeA) {
                return _buildDnsResponse(
                  host: 'h.example',
                  queryType: dnsRecordTypeA,
                  answers: <({int type, int ttl, Uint8List rdata})>[
                    (
                      type: dnsRecordTypeA,
                      ttl: 300,
                      rdata: Uint8List.fromList(const <int>[93, 184, 216, 34]),
                    ),
                  ],
                );
              }
              return _buildDnsResponse(
                host: 'h.example',
                queryType: dnsRecordTypeAaaa,
                answers: const [],
              );
            },
      );

      for (var i = 0; i < dohMaxCacheEntries + 10; i++) {
        await resolver.resolve('host$i.example', provider: DohProvider.google);
      }
      expect(resolver.cacheLength, dohMaxCacheEntries);

      final beforeHit = queries;
      // Most recent host is still cached.
      await resolver.resolve(
        'host${dohMaxCacheEntries + 9}.example',
        provider: DohProvider.google,
      );
      expect(queries, beforeHit);

      // Evicted oldest host requires a fresh query.
      await resolver.resolve('host0.example', provider: DohProvider.google);
      expect(queries, beforeHit + 2);
    });

    test('rejects private or loopback resolved IPs for public hosts', () async {
      final resolver = DohResolver(
        queryTransport:
            ({
              required Uri endpoint,
              required Uint8List wireQuery,
              required List<String> bootstrapIps,
              required Duration timeout,
            }) async {
              final qType = _extractQueryType(wireQuery);
              if (qType == dnsRecordTypeA) {
                return _buildDnsResponse(
                  host: 'poisoned.example',
                  queryType: dnsRecordTypeA,
                  answers: <({int type, int ttl, Uint8List rdata})>[
                    (
                      type: dnsRecordTypeA,
                      ttl: 300,
                      rdata: Uint8List.fromList(const <int>[127, 0, 0, 1]),
                    ),
                    (
                      type: dnsRecordTypeA,
                      ttl: 300,
                      rdata: Uint8List.fromList(const <int>[192, 168, 1, 5]),
                    ),
                  ],
                );
              }
              return _buildDnsResponse(
                host: 'poisoned.example',
                queryType: dnsRecordTypeAaaa,
                answers: const [],
              );
            },
      );

      await expectLater(
        () => resolver.resolve('poisoned.example', provider: DohProvider.quad9),
        throwsA(isA<DohException>()),
      );
    });

    test(
      'connectionFactory connects to DoH-resolved IP with original host for TLS SNI',
      () async {
        final resolver = DohResolver(
          queryTransport:
              ({
                required Uri endpoint,
                required Uint8List wireQuery,
                required List<String> bootstrapIps,
                required Duration timeout,
              }) async {
                final qType = _extractQueryType(wireQuery);
                if (qType == dnsRecordTypeA) {
                  return _buildDnsResponse(
                    host: 'www.wnacg.buzz',
                    queryType: dnsRecordTypeA,
                    answers: <({int type, int ttl, Uint8List rdata})>[
                      (
                        type: dnsRecordTypeA,
                        ttl: 300,
                        rdata: Uint8List.fromList(const <int>[104, 21, 55, 88]),
                      ),
                    ],
                  );
                }
                return _buildDnsResponse(
                  host: 'www.wnacg.buzz',
                  queryType: dnsRecordTypeAaaa,
                  answers: const [],
                );
              },
        );

        final connectedTargets = <(InternetAddress, int)>[];
        final sniHosts = <String>[];

        // Create a local loopback server solely to obtain a real Socket instance
        // while intercepting the target address and TLS upgrade arguments.
        final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(server.close);

        final factory = createDohConnectionFactory(
          provider: DohProvider.cloudflare,
          resolver: resolver,
          socketConnector: (InternetAddress address, int port) async {
            connectedTargets.add((address, port));
            return Socket.connect(InternetAddress.loopbackIPv4, server.port);
          },
          secureSocketUpgrader: (Socket raw, {required String host}) async {
            sniHosts.add(host);
            return raw;
          },
        );

        final task = await factory(
          Uri.parse('https://www.wnacg.buzz/albums.html'),
          null,
          null,
        );
        final socket = await task.socket;
        await socket.close();

        expect(connectedTargets, hasLength(1));
        expect(connectedTargets.first.$1.address, '104.21.55.88');
        expect(connectedTargets.first.$2, 443);
        expect(sniHosts, <String>['www.wnacg.buzz']);
      },
    );
  });

  group('DoH persistence and lifecycle', () {
    late Directory root;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('wnacg_doh_test_');
      await initStorage(root: root.path);
      activeDohProvider = DohProvider.off;
      defaultDohResolver.clearCache();
    });

    tearDown(() async {
      activeDohProvider = DohProvider.off;
      defaultDohResolver.clearCache();
      await closeStorage();
      if (await root.exists()) {
        await root.delete(recursive: true);
      }
    });

    test(
      'defaults to off on cold start with zero DoH calls and persists changes across reload',
      () async {
        await initDoh();
        expect(currentDohProvider, DohProvider.off);
        expect(currentDohProvider.isEnabled, isFalse);

        // Switching to Cloudflare persists and reports change.
        final changed = await applyDohProvider(DohProvider.cloudflare);
        expect(changed, isTrue);
        expect(currentDohProvider, DohProvider.cloudflare);

        // Simulate restart: reset in-memory state and re-run initDoh().
        activeDohProvider = DohProvider.off;
        await initDoh();
        expect(currentDohProvider, DohProvider.cloudflare);

        // Switching back to off clears cache and persists.
        final switchedOff = await applyDohProvider(DohProvider.off);
        expect(switchedOff, isTrue);
        expect(currentDohProvider, DohProvider.off);
        expect(defaultDohResolver.cacheLength, 0);

        activeDohProvider = DohProvider.adguard;
        await initDoh();
        expect(currentDohProvider, DohProvider.off);
      },
    );

    test(
      'applyDohProvider recycles owned AccountService HTTP client for subsequent requests',
      () async {
        addTearDown(account.resetAccountServiceForTest);

        const host = 'https://mirror-a.example';
        final store = _InMemorySessionStore();
        final createdClients = <_DohTrackingClient>[];

        final service = account.AccountService(
          store: store,
          clientFactory: () {
            final tracking = _DohTrackingClient(
              providerAtCreation: activeDohProvider,
              inner: MockClient(
                (_) async => http.Response.bytes(
                  utf8.encode(
                    '<!doctype html><html><body>'
                    '<div class="user_name">AliceTester</div>'
                    '<a href="/users-logout.html">退出</a>'
                    '</body></html>',
                  ),
                  200,
                ),
              ),
            );
            createdClients.add(tracking);
            return tracking;
          },
        );
        account.configureAccountServiceForTest(service);
        await store.writeCookie(host, 'session=doh123');
        expect(createdClients, isEmpty);

        await account.loginUser(host: host);
        expect(createdClients, hasLength(1));
        expect(createdClients[0].providerAtCreation, DohProvider.off);
        expect(createdClients[0].closeCount, 0);

        await applyDohProvider(DohProvider.cloudflare);
        expect(createdClients[0].closeCount, 1);

        await account.loginUser(host: host);
        expect(createdClients, hasLength(2));
        expect(createdClients[1].providerAtCreation, DohProvider.cloudflare);
        expect(createdClients[1].closeCount, 0);

        await applyDohProvider(DohProvider.off);
        expect(createdClients[1].closeCount, 1);
      },
    );
  });
}

class _InMemorySessionStore implements account.SessionStore {
  final Map<String, String> _entries = <String, String>{};

  @override
  Future<String?> readCookie(String origin) async {
    return _entries[account.normalizeHttpsOrigin(origin)];
  }

  @override
  Future<void> writeCookie(String origin, String cookieHeader) async {
    _entries[account.normalizeHttpsOrigin(origin)] = account
        .sanitizeCookieHeader(cookieHeader);
  }

  @override
  Future<void> deleteCookie(String origin) async {
    _entries.remove(account.normalizeHttpsOrigin(origin));
  }
}

class _DohTrackingClient extends http.BaseClient {
  _DohTrackingClient({
    required this.providerAtCreation,
    required http.Client inner,
  }) : _inner = inner;

  final DohProvider providerAtCreation;
  final http.Client _inner;
  int closeCount = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    return _inner.send(request);
  }

  @override
  void close() {
    closeCount++;
    _inner.close();
    super.close();
  }
}
