import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

/// Minimum and maximum clamped TTL for cached DNS records (60s..3600s).
const Duration minDohCacheTtl = Duration(seconds: 60);
const Duration maxDohCacheTtl = Duration(seconds: 3600);

/// Maximum number of host entries retained in the in-memory DoH cache.
const int dohMaxCacheEntries = 256;

/// Default timeout for a single DoH wire query.
const Duration defaultDohQueryTimeout = Duration(seconds: 5);

/// Bounded idle timeout for pooled DoH bootstrap HTTP connections.
const Duration defaultDohIdleTimeout = Duration(seconds: 15);

/// Maximum response payload size accepted from a DoH endpoint (64 KiB).
const int maxDohResponseBytes = 64 * 1024;

/// Preset DNS-over-HTTPS providers supported by the app.
enum DohProvider {
  off(
    storageValue: 'off',
    label: '关闭 (默认)',
    description: '使用系统默认 DNS',
    endpointUrl: null,
    bootstrapIps: <String>[],
  ),
  cloudflare(
    storageValue: 'cloudflare',
    label: 'Cloudflare',
    description: '1.1.1.1 · cloudflare-dns.com',
    endpointUrl: 'https://cloudflare-dns.com/dns-query',
    bootstrapIps: <String>[
      '1.1.1.1',
      '1.0.0.1',
      '2606:4700:4700::1111',
      '2606:4700:4700::1001',
    ],
  ),
  google(
    storageValue: 'google',
    label: 'Google',
    description: '8.8.8.8 · dns.google',
    endpointUrl: 'https://dns.google/dns-query',
    bootstrapIps: <String>[
      '8.8.8.8',
      '8.8.4.4',
      '2001:4860:4860::8888',
      '2001:4860:4860::8844',
    ],
  ),
  quad9(
    storageValue: 'quad9',
    label: 'Quad9',
    description: '9.9.9.9 · dns.quad9.net',
    endpointUrl: 'https://dns.quad9.net/dns-query',
    bootstrapIps: <String>[
      '9.9.9.9',
      '149.112.112.112',
      '2620:fe::fe',
      '2620:fe::9',
    ],
  ),
  adguard(
    storageValue: 'adguard',
    label: 'AdGuard',
    description: '94.140.14.14 · dns.adguard-dns.com',
    endpointUrl: 'https://dns.adguard-dns.com/dns-query',
    bootstrapIps: <String>[
      '94.140.14.14',
      '94.140.15.15',
      '2a10:50c0::ad1:ff',
      '2a10:50c0::ad2:ff',
    ],
  );

  const DohProvider({
    required this.storageValue,
    required this.label,
    required this.description,
    required this.endpointUrl,
    required this.bootstrapIps,
  });

  final String storageValue;
  final String label;
  final String description;
  final String? endpointUrl;
  final List<String> bootstrapIps;

  bool get isEnabled => this != DohProvider.off;

  Uri? get endpointUri => endpointUrl == null ? null : Uri.parse(endpointUrl!);
}

/// Parses a persisted storage value into a [DohProvider], defaulting to
/// [DohProvider.off] for empty or unrecognized values.
DohProvider parseDohProvider(String? raw) {
  final normalized = raw?.trim().toLowerCase() ?? '';
  for (final provider in DohProvider.values) {
    if (provider.storageValue == normalized) {
      return provider;
    }
  }
  return DohProvider.off;
}

/// Exception thrown when DNS-over-HTTPS resolution fails or returns invalid
/// or disallowed records.
class DohException implements Exception {
  const DohException(this.message);

  final String message;

  @override
  String toString() => 'DohException: $message';
}

/// Parsed DNS address answer from an RFC 1035 / RFC 8484 wire response.
class DohAddressRecord {
  const DohAddressRecord({required this.address, required this.ttlSeconds});

  final InternetAddress address;
  final int ttlSeconds;
}

/// Low-level transport callback for sending an RFC 8484 `application/dns-message`
/// query to [endpoint] using [bootstrapIps].
typedef DohQueryTransport =
    Future<Uint8List> Function({
      required Uri endpoint,
      required Uint8List wireQuery,
      required List<String> bootstrapIps,
      required Duration timeout,
    });

/// Low-level TCP socket connector hook for testing [HttpClient.connectionFactory].
typedef DohSocketConnector =
    Future<Socket> Function(InternetAddress address, int port);

/// Low-level TLS upgrade hook for testing SNI / hostname verification.
typedef DohSecureSocketUpgrader =
    Future<Socket> Function(Socket socket, {required String host});

const int dnsRecordTypeA = 1;
const int dnsRecordTypeAaaa = 28;
const int _dnsClassIn = 1;

/// Encodes a standard RFC 1035 DNS query message for [host] and [recordType]
/// (`1` for A, `28` for AAAA). Uses message ID `0` per RFC 8484 Section 4.1.
Uint8List encodeDnsQuery(String host, {required int recordType}) {
  final normalized = _normalizeDnsQueryHost(host);
  if (normalized == null) {
    throw DohException('Invalid DNS host: $host');
  }
  if (recordType != dnsRecordTypeA && recordType != dnsRecordTypeAaaa) {
    throw DohException('Unsupported DNS record type: $recordType');
  }

  final labels = normalized.split('.');
  final builder = BytesBuilder(copy: false);
  // Header: ID=0, Flags=0x0100 (RD=1), QDCOUNT=1, ANCOUNT=0, NSCOUNT=0, ARCOUNT=0.
  builder.add(const <int>[
    0x00,
    0x00,
    0x01,
    0x00,
    0x00,
    0x01,
    0x00,
    0x00,
    0x00,
    0x00,
    0x00,
    0x00,
  ]);
  for (final label in labels) {
    final bytes = ascii.encode(label);
    if (bytes.isEmpty || bytes.length > 63) {
      throw DohException('Invalid DNS label length in host: $host');
    }
    builder.addByte(bytes.length);
    builder.add(bytes);
  }
  builder.addByte(0x00); // Root label terminator.
  builder.add(<int>[
    (recordType >> 8) & 0xFF,
    recordType & 0xFF,
    (_dnsClassIn >> 8) & 0xFF,
    _dnsClassIn & 0xFF,
  ]);
  return builder.takeBytes();
}

/// Decodes A and AAAA answer records from an RFC 1035 / RFC 8484 wire response.
///
/// Rejects truncated, malformed, non-response, or non-NOERROR DNS messages.
List<DohAddressRecord> decodeDnsResponse(Uint8List packet) {
  if (packet.length < 12) {
    throw const DohException('DNS response shorter than 12-byte header');
  }
  final data = ByteData.sublistView(packet);
  final flags = data.getUint16(2);
  final isResponse = (flags & 0x8000) != 0;
  final rcode = flags & 0x000F;
  if (!isResponse) {
    throw const DohException('DNS wire message is not a response');
  }
  if (rcode != 0) {
    throw DohException('DNS response error code: $rcode');
  }

  final qdCount = data.getUint16(4);
  final anCount = data.getUint16(6);
  var offset = 12;

  for (var i = 0; i < qdCount; i++) {
    offset = _skipDnsName(packet, offset);
    if (offset + 4 > packet.length) {
      throw const DohException('Truncated DNS question section');
    }
    offset += 4; // QTYPE + QCLASS
  }

  final records = <DohAddressRecord>[];
  for (var i = 0; i < anCount; i++) {
    offset = _skipDnsName(packet, offset);
    if (offset + 10 > packet.length) {
      throw const DohException('Truncated DNS answer header');
    }
    final type = data.getUint16(offset);
    final rrClass = data.getUint16(offset + 2);
    final ttl = data.getUint32(offset + 4);
    final rdLength = data.getUint16(offset + 8);
    offset += 10;
    if (offset + rdLength > packet.length) {
      throw const DohException('Truncated DNS answer rdata');
    }

    if (rrClass == _dnsClassIn) {
      if (type == dnsRecordTypeA && rdLength == 4) {
        final raw = Uint8List.sublistView(packet, offset, offset + 4);
        records.add(
          DohAddressRecord(
            address: InternetAddress.fromRawAddress(
              raw,
              type: InternetAddressType.IPv4,
            ),
            ttlSeconds: ttl,
          ),
        );
      } else if (type == dnsRecordTypeAaaa && rdLength == 16) {
        final raw = Uint8List.sublistView(packet, offset, offset + 16);
        records.add(
          DohAddressRecord(
            address: InternetAddress.fromRawAddress(
              raw,
              type: InternetAddressType.IPv6,
            ),
            ttlSeconds: ttl,
          ),
        );
      }
    }
    offset += rdLength;
  }

  return records;
}

int _skipDnsName(Uint8List packet, int startOffset) {
  var offset = startOffset;
  var jumped = false;
  var endOffset = startOffset;
  var hops = 0;
  const maxHops = 32;

  while (true) {
    if (offset >= packet.length) {
      throw const DohException('DNS name extends past packet end');
    }
    final length = packet[offset];
    if (length == 0) {
      if (!jumped) {
        endOffset = offset + 1;
      }
      return endOffset;
    }
    if ((length & 0xC0) == 0xC0) {
      if (offset + 1 >= packet.length) {
        throw const DohException('Truncated DNS compression pointer');
      }
      final pointer = ((length & 0x3F) << 8) | packet[offset + 1];
      if (pointer >= packet.length) {
        throw const DohException('DNS compression pointer out of bounds');
      }
      if (!jumped) {
        endOffset = offset + 2;
        jumped = true;
      }
      offset = pointer;
      hops++;
      if (hops > maxHops) {
        throw const DohException('DNS compression pointer loop detected');
      }
      continue;
    }
    if ((length & 0xC0) != 0) {
      throw const DohException('Invalid DNS label compression flags');
    }
    offset += 1 + length;
    if (offset > packet.length) {
      throw const DohException('DNS label extends past packet end');
    }
  }
}

final RegExp _dnsHostnamePattern = RegExp(
  r'^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$',
);

String? _normalizeDnsQueryHost(String raw) {
  var host = raw.trim().toLowerCase();
  if (host.endsWith('.')) {
    host = host.substring(0, host.length - 1);
  }
  if (host.isEmpty || host.length > 253) {
    return null;
  }
  if (InternetAddress.tryParse(host) != null) {
    return null;
  }
  if (!_dnsHostnamePattern.hasMatch(host)) {
    return null;
  }
  return host;
}

/// Returns `true` when [address] is a globally routable public IP address.
///
/// Rejects loopback, RFC 1918 private, CGNAT, link-local, unspecified,
/// multicast, documentation/benchmark, and reserved ranges.
bool isPublicRoutableAddress(InternetAddress address) {
  final raw = address.rawAddress;
  if (address.type == InternetAddressType.IPv4 && raw.length == 4) {
    return _isPublicIpv4(raw[0], raw[1], raw[2], raw[3]);
  }
  if (address.type == InternetAddressType.IPv6 && raw.length == 16) {
    return _isPublicIpv6(raw);
  }
  return false;
}

bool _isPublicIpv4(int a, int b, int c, int d) {
  if (a == 0) return false; // 0.0.0.0/8 (unspecified / this network)
  if (a == 10) return false; // 10.0.0.0/8 (RFC 1918 private)
  if (a == 100 && (b >= 64 && b <= 127)) return false; // 100.64.0.0/10 (CGNAT)
  if (a == 127) return false; // 127.0.0.0/8 (loopback)
  if (a == 169 && b == 254) return false; // 169.254.0.0/16 (link-local)
  if (a == 172 && (b >= 16 && b <= 31)) return false; // 172.16.0.0/12 (private)
  if (a == 192 && b == 0 && c == 0) {
    return false; // 192.0.0.0/24 (IETF protocol)
  }
  if (a == 192 && b == 0 && c == 2) return false; // 192.0.2.0/24 (TEST-NET-1)
  if (a == 192 && b == 168) return false; // 192.168.0.0/16 (private)
  if (a == 198 && (b == 18 || b == 19)) return false; // 198.18.0.0/15
  if (a == 198 && b == 51 && c == 100) return false; // 198.51.100.0/24
  if (a == 203 && b == 0 && c == 113) return false; // 203.0.113.0/24
  if (a >= 224) return false; // 224.0.0.0/4 multicast & 240.0.0.0/4 reserved
  return true;
}

bool _isPublicIpv6(Uint8List raw) {
  var allZero = true;
  for (var i = 0; i < 16; i++) {
    if (raw[i] != 0) {
      allZero = false;
      break;
    }
  }
  if (allZero) return false; // :: (unspecified)

  // ::1 (loopback)
  var isLoopback = true;
  for (var i = 0; i < 15; i++) {
    if (raw[i] != 0) {
      isLoopback = false;
      break;
    }
  }
  if (isLoopback && raw[15] == 1) return false;

  // ::ffff:0:0/96 (IPv4-mapped IPv6)
  var isIpv4Mapped = true;
  for (var i = 0; i < 10; i++) {
    if (raw[i] != 0) {
      isIpv4Mapped = false;
      break;
    }
  }
  if (isIpv4Mapped && raw[10] == 0xFF && raw[11] == 0xFF) {
    return _isPublicIpv4(raw[12], raw[13], raw[14], raw[15]);
  }

  final firstByte = raw[0];
  final secondByte = raw[1];
  if ((firstByte & 0xFE) == 0xFC) return false; // fc00::/7 (unique local)
  if (firstByte == 0xFE && (secondByte & 0xC0) == 0x80) {
    return false; // fe80::/10 (link-local)
  }
  if (firstByte == 0xFF) {
    return false; // ff00::/8 (multicast)
  }
  // 2001:db8::/32 (documentation)
  if (firstByte == 0x20 &&
      secondByte == 0x01 &&
      raw[2] == 0x0D &&
      raw[3] == 0xB8) {
    return false;
  }
  return true;
}

/// Clamps a raw DNS TTL in seconds to `[minDohCacheTtl, maxDohCacheTtl]`.
Duration clampDohTtl(int ttlSeconds) {
  final minSec = minDohCacheTtl.inSeconds;
  final maxSec = maxDohCacheTtl.inSeconds;
  final clamped = ttlSeconds.clamp(minSec, maxSec);
  return Duration(seconds: clamped);
}

class _DohCacheEntry {
  const _DohCacheEntry({required this.addresses, required this.expiresAt});

  final List<InternetAddress> addresses;
  final DateTime expiresAt;
}

/// Pure-Dart DNS-over-HTTPS resolver with bounded LRU memory caching, TTL
/// clamping, in-flight deduplication, bootstrap-IP TLS transport, and public
/// IP validation.
class DohResolver {
  DohResolver({
    DohQueryTransport? queryTransport,
    DateTime Function()? clock,
    this.maxCacheEntries = dohMaxCacheEntries,
    this.queryTimeout = defaultDohQueryTimeout,
    @visibleForTesting DohSocketConnector? bootstrapSocketConnector,
    @visibleForTesting DohSecureSocketUpgrader? bootstrapSecureSocketUpgrader,
  }) : _customQueryTransport = queryTransport,
       _clock = clock ?? DateTime.now,
       _bootstrapSocketConnector = bootstrapSocketConnector,
       _bootstrapSecureSocketUpgrader = bootstrapSecureSocketUpgrader;

  final DohQueryTransport? _customQueryTransport;
  final DateTime Function() _clock;
  final int maxCacheEntries;
  final Duration queryTimeout;
  final DohSocketConnector? _bootstrapSocketConnector;
  final DohSecureSocketUpgrader? _bootstrapSecureSocketUpgrader;

  final LinkedHashMap<String, _DohCacheEntry> _cache =
      LinkedHashMap<String, _DohCacheEntry>();
  final Map<String, Future<List<InternetAddress>>> _inFlight =
      <String, Future<List<InternetAddress>>>{};
  final Map<String, HttpClient> _pooledClients = <String, HttpClient>{};

  @visibleForTesting
  int get cacheLength => _cache.length;

  @visibleForTesting
  int get pooledClientCount => _pooledClients.length;

  /// Clears all cached DNS entries and detaches any tracked in-flight lookups.
  void clearCache() {
    _cache.clear();
    _inFlight.clear();
  }

  /// Closes and clears all pooled bootstrap [HttpClient] instances.
  void close({bool force = false}) {
    if (_pooledClients.isEmpty) {
      return;
    }
    final clients = _pooledClients.values.toList(growable: false);
    _pooledClients.clear();
    for (final client in clients) {
      client.close(force: force);
    }
  }

  /// Resolves [host] via [provider], returning cached or freshly queried
  /// public IPv4/IPv6 addresses.
  Future<List<InternetAddress>> resolve(
    String host, {
    required DohProvider provider,
  }) async {
    if (!provider.isEnabled) {
      throw const DohException('DoH provider is disabled');
    }
    final endpoint = provider.endpointUri;
    if (endpoint == null || endpoint.scheme.toLowerCase() != 'https') {
      throw const DohException('DoH endpoint must use HTTPS');
    }
    final normalizedHost = _normalizeDnsQueryHost(host);
    if (normalizedHost == null) {
      throw DohException('Invalid host for DoH resolution: $host');
    }

    final cacheKey = '${provider.storageValue}:$normalizedHost';
    final now = _clock();
    final cached = _cache[cacheKey];
    if (cached != null) {
      if (now.isBefore(cached.expiresAt)) {
        // Refresh LRU order on cache hit.
        _cache.remove(cacheKey);
        _cache[cacheKey] = cached;
        return cached.addresses;
      }
      _cache.remove(cacheKey);
    }

    final existing = _inFlight[cacheKey];
    if (existing != null) {
      return existing;
    }

    final task = _queryAndCache(
      cacheKey: cacheKey,
      host: normalizedHost,
      endpoint: endpoint,
      bootstrapIps: provider.bootstrapIps,
    );
    _inFlight[cacheKey] = task;
    try {
      return await task;
    } finally {
      if (identical(_inFlight[cacheKey], task)) {
        _inFlight.remove(cacheKey);
      }
    }
  }

  Future<List<InternetAddress>> _queryAndCache({
    required String cacheKey,
    required String host,
    required Uri endpoint,
    required List<String> bootstrapIps,
  }) async {
    if (endpoint.scheme.toLowerCase() != 'https') {
      throw const DohException('Non-HTTPS DoH endpoint rejected');
    }
    final results = await Future.wait<List<DohAddressRecord>?>(
      <Future<List<DohAddressRecord>?>>[
        _queryRecordType(
          host: host,
          recordType: dnsRecordTypeA,
          endpoint: endpoint,
          bootstrapIps: bootstrapIps,
        ),
        _queryRecordType(
          host: host,
          recordType: dnsRecordTypeAaaa,
          endpoint: endpoint,
          bootstrapIps: bootstrapIps,
        ),
      ],
    );

    final aRecords = results[0];
    final aaaaRecords = results[1];
    if (aRecords == null && aaaaRecords == null) {
      throw DohException('DoH resolution failed for $host');
    }

    final combined = <DohAddressRecord>[...?aRecords, ...?aaaaRecords];
    final validAddresses = <InternetAddress>[];
    final seenRaw = <String>{};
    int? minTtlSeconds;

    for (final record in combined) {
      if (!isPublicRoutableAddress(record.address)) {
        continue;
      }
      if (seenRaw.add(record.address.address)) {
        validAddresses.add(record.address);
      }
      if (minTtlSeconds == null || record.ttlSeconds < minTtlSeconds) {
        minTtlSeconds = record.ttlSeconds;
      }
    }

    if (validAddresses.isEmpty) {
      throw DohException('DoH returned no valid public IP addresses for $host');
    }

    final immutable = List<InternetAddress>.unmodifiable(validAddresses);
    final ttl = clampDohTtl(minTtlSeconds ?? minDohCacheTtl.inSeconds);
    _putCache(
      cacheKey,
      _DohCacheEntry(addresses: immutable, expiresAt: _clock().add(ttl)),
    );
    return immutable;
  }

  Future<List<DohAddressRecord>?> _queryRecordType({
    required String host,
    required int recordType,
    required Uri endpoint,
    required List<String> bootstrapIps,
  }) async {
    try {
      final wireQuery = encodeDnsQuery(host, recordType: recordType);
      final transport = _customQueryTransport ?? _bootstrapDohTransport;
      final responseBytes = await transport(
        endpoint: endpoint,
        wireQuery: wireQuery,
        bootstrapIps: bootstrapIps,
        timeout: queryTimeout,
      );
      return decodeDnsResponse(responseBytes);
    } catch (_) {
      return null;
    }
  }

  void _putCache(String key, _DohCacheEntry entry) {
    if (maxCacheEntries <= 0) {
      return;
    }
    _cache.remove(key);
    while (_cache.length >= maxCacheEntries) {
      _cache.remove(_cache.keys.first);
    }
    _cache[key] = entry;
  }

  HttpClient _getOrCreateBootstrapClient({
    required Uri endpoint,
    required List<InternetAddress> parsedIps,
    required Duration timeout,
  }) {
    final poolKey =
        '${endpoint.origin}|${parsedIps.map((ip) => ip.address).join(',')}|${timeout.inMicroseconds}';
    return _pooledClients.putIfAbsent(poolKey, () {
      final client = HttpClient()
        ..connectionTimeout = timeout
        ..idleTimeout = defaultDohIdleTimeout
        ..autoUncompress = false;
      client.connectionFactory =
          (Uri uri, String? proxyHost, int? proxyPort) async {
            if (proxyHost != null && proxyPort != null) {
              return Socket.startConnect(proxyHost, proxyPort);
            }
            if (uri.scheme.toLowerCase() != 'https') {
              throw const DohException('Refusing non-HTTPS DoH connection');
            }
            final port = uri.hasPort ? uri.port : 443;
            return _startSecureConnectionWithFallback(
              addresses: parsedIps,
              port: port,
              sniHost: uri.host,
              timeout: timeout,
              socketConnector: _bootstrapSocketConnector,
              secureSocketUpgrader: _bootstrapSecureSocketUpgrader,
            );
          };
      return client;
    });
  }

  /// Default cookieless RFC 8484 transport that connects directly to the
  /// provider's bundled [bootstrapIps] over TLS while verifying the provider's
  /// real HTTPS hostname via SNI and X.509 certificate validation, reusing a
  /// pooled [HttpClient] per normalized `(endpoint.origin, bootstrapIps, timeout)`.
  Future<Uint8List> _bootstrapDohTransport({
    required Uri endpoint,
    required Uint8List wireQuery,
    required List<String> bootstrapIps,
    required Duration timeout,
  }) async {
    if (endpoint.scheme.toLowerCase() != 'https') {
      throw const DohException('Refusing non-HTTPS DoH request');
    }
    final parsedIps = <InternetAddress>[];
    for (final rawIp in bootstrapIps) {
      final parsed = InternetAddress.tryParse(rawIp);
      if (parsed != null && isPublicRoutableAddress(parsed)) {
        parsedIps.add(parsed);
      }
    }
    if (parsedIps.isEmpty) {
      throw const DohException('No valid bootstrap IPs configured for DoH');
    }

    final client = _getOrCreateBootstrapClient(
      endpoint: endpoint,
      parsedIps: parsedIps,
      timeout: timeout,
    );

    final request = await client.postUrl(endpoint).timeout(timeout);
    request.followRedirects = false;
    request.headers.set(
      HttpHeaders.contentTypeHeader,
      'application/dns-message',
    );
    request.headers.set(HttpHeaders.acceptHeader, 'application/dns-message');
    // Strictly omit Cookie / Authorization headers.
    request.headers.removeAll(HttpHeaders.cookieHeader);
    request.headers.removeAll(HttpHeaders.authorizationHeader);
    request.contentLength = wireQuery.length;
    request.add(wireQuery);

    final response = await request.close().timeout(timeout);
    if (response.statusCode != HttpStatus.ok) {
      await response.drain<void>().timeout(timeout).catchError((Object _) {});
      throw DohException('DoH HTTP status ${response.statusCode}');
    }
    final builder = BytesBuilder(copy: false);
    await for (final chunk in response.timeout(timeout)) {
      if (builder.length + chunk.length > maxDohResponseBytes) {
        throw const DohException('DoH response exceeds size limit');
      }
      builder.add(chunk);
    }
    return builder.takeBytes();
  }
}

ConnectionTask<Socket> _startSecureConnectionWithFallback({
  required List<InternetAddress> addresses,
  required int port,
  required String sniHost,
  required Duration timeout,
  DohSocketConnector? socketConnector,
  DohSecureSocketUpgrader? secureSocketUpgrader,
}) {
  var cancelled = false;
  Socket? activeRawSocket;

  final connectFuture = () async {
    Object? lastError;
    for (final address in addresses) {
      if (cancelled) {
        throw const SocketException('Connection cancelled');
      }
      Socket? raw;
      try {
        raw = socketConnector != null
            ? await socketConnector(address, port)
            : await Socket.connect(address, port, timeout: timeout);
        activeRawSocket = raw;
        if (cancelled) {
          raw.destroy();
          throw const SocketException('Connection cancelled');
        }
        final secure = secureSocketUpgrader != null
            ? await secureSocketUpgrader(raw, host: sniHost)
            : await SecureSocket.secure(raw, host: sniHost);
        activeRawSocket = null;
        return secure;
      } catch (error) {
        lastError = error;
        try {
          raw?.destroy();
        } catch (_) {}
        activeRawSocket = null;
      }
    }
    throw lastError ?? SocketException('Failed to connect to $sniHost via DoH');
  }();

  return ConnectionTask.fromSocket(connectFuture, () {
    cancelled = true;
    try {
      activeRawSocket?.destroy();
    } catch (_) {}
    activeRawSocket = null;
  });
}

ConnectionTask<Socket> _startPlainConnectionWithFallback({
  required List<InternetAddress> addresses,
  required int port,
  required Duration timeout,
  DohSocketConnector? socketConnector,
}) {
  var cancelled = false;
  Socket? activeRawSocket;

  final connectFuture = () async {
    Object? lastError;
    for (final address in addresses) {
      if (cancelled) {
        throw const SocketException('Connection cancelled');
      }
      try {
        final raw = socketConnector != null
            ? await socketConnector(address, port)
            : await Socket.connect(address, port, timeout: timeout);
        activeRawSocket = raw;
        if (cancelled) {
          raw.destroy();
          throw const SocketException('Connection cancelled');
        }
        activeRawSocket = null;
        return raw;
      } catch (error) {
        lastError = error;
      }
    }
    throw lastError ?? const SocketException('Failed to connect via DoH');
  }();

  return ConnectionTask.fromSocket(connectFuture, () {
    cancelled = true;
    try {
      activeRawSocket?.destroy();
    } catch (_) {}
    activeRawSocket = null;
  });
}

/// Active DoH provider in memory. Defaults to [DohProvider.off] so cold start
/// makes zero DNS/HTTP network requests.
DohProvider activeDohProvider = DohProvider.off;

/// Shared singleton DoH resolver used by DoH-aware HTTP clients.
final DohResolver defaultDohResolver = DohResolver();

/// Builds a [HttpClient.connectionFactory] that resolves hostnames via
/// [resolver] using [provider], connects to the resolved public IP address,
/// and preserves original [uri.host] for TLS SNI and X.509 certificate
/// hostname verification.
Future<ConnectionTask<Socket>> Function(
  Uri url,
  String? proxyHost,
  int? proxyPort,
)
createDohConnectionFactory({
  required DohProvider provider,
  DohResolver? resolver,
  Duration connectTimeout = const Duration(seconds: 15),
  DohSocketConnector? socketConnector,
  DohSecureSocketUpgrader? secureSocketUpgrader,
}) {
  final effectiveResolver = resolver ?? defaultDohResolver;
  return (Uri uri, String? proxyHost, int? proxyPort) async {
    if (proxyHost != null && proxyPort != null) {
      return Socket.startConnect(proxyHost, proxyPort);
    }

    final scheme = uri.scheme.toLowerCase();
    final isHttps = scheme == 'https';
    final port = uri.hasPort ? uri.port : (isHttps ? 443 : 80);

    final literal = InternetAddress.tryParse(uri.host);
    final List<InternetAddress> targets;
    if (literal != null) {
      targets = <InternetAddress>[literal];
    } else {
      targets = await effectiveResolver.resolve(uri.host, provider: provider);
    }

    if (isHttps) {
      return _startSecureConnectionWithFallback(
        addresses: targets,
        port: port,
        sniHost: uri.host,
        timeout: connectTimeout,
        socketConnector: socketConnector,
        secureSocketUpgrader: secureSocketUpgrader,
      );
    }
    return _startPlainConnectionWithFallback(
      addresses: targets,
      port: port,
      timeout: connectTimeout,
      socketConnector: socketConnector,
    );
  };
}

/// Creates a `dart:io` [HttpClient] that uses the active [DohProvider] when
/// enabled, or returns a standard OS-DNS [HttpClient] when [DohProvider.off].
HttpClient createDohAwareDartHttpClient({
  DohProvider? providerOverride,
  DohResolver? resolverOverride,
  DohSocketConnector? socketConnector,
  DohSecureSocketUpgrader? secureSocketUpgrader,
}) {
  final provider = providerOverride ?? activeDohProvider;
  final client = HttpClient();
  if (!provider.isEnabled) {
    return client;
  }
  client.connectionFactory = createDohConnectionFactory(
    provider: provider,
    resolver: resolverOverride,
    socketConnector: socketConnector,
    secureSocketUpgrader: secureSocketUpgrader,
  );
  return client;
}

/// Creates a `package:http` [http.Client] that uses the active [DohProvider]
/// when enabled, or returns a standard OS-DNS [http.Client] when
/// [DohProvider.off].
http.Client createDohAwareHttpClient({
  DohProvider? providerOverride,
  DohResolver? resolverOverride,
}) {
  final provider = providerOverride ?? activeDohProvider;
  if (!provider.isEnabled) {
    return http.Client();
  }
  return IOClient(
    createDohAwareDartHttpClient(
      providerOverride: provider,
      resolverOverride: resolverOverride,
    ),
  );
}
