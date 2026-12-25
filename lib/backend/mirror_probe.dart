import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:wnacg/backend/doh.dart' show createDohAwareHttpClient;
import 'package:wnacg/configs/host.dart' show normalizeValidHttpsHost;

/// Default per-origin timeout for on-demand mirror reachability probes.
const Duration defaultMirrorProbeTimeout = Duration(seconds: 5);

/// Sanitized failure categories for mirror reachability probes.
enum MirrorProbeFailureReason {
  invalidOrigin,
  timeout,
  tlsError,
  crossOriginRedirect,
  httpError,
  networkError,
}

/// Result of an on-demand, cookieless reachability probe for a single mirror.
class MirrorProbeResult {
  const MirrorProbeResult({
    required this.origin,
    required this.reachable,
    this.latencyMs,
    this.statusCode,
    this.failureReason,
  });

  final String origin;
  final bool reachable;
  final int? latencyMs;
  final int? statusCode;
  final MirrorProbeFailureReason? failureReason;

  /// Fixed, data-safe user-facing label (never leaks raw exceptions or hosts).
  String get statusLabel {
    if (reachable) {
      final ms = latencyMs;
      return ms == null ? '可用' : '可用 · $ms ms';
    }
    return switch (failureReason) {
      MirrorProbeFailureReason.invalidOrigin => '地址无效',
      MirrorProbeFailureReason.timeout => '连接超时',
      MirrorProbeFailureReason.tlsError => '证书校验失败',
      MirrorProbeFailureReason.crossOriginRedirect => '发生跨站跳转',
      MirrorProbeFailureReason.httpError =>
        statusCode != null ? '服务异常 ($statusCode)' : '服务不可用',
      MirrorProbeFailureReason.networkError || null => '无法连接',
    };
  }
}

/// On-demand, cookieless HTTPS reachability and latency prober for candidate
/// mirrors. Never runs automatically at startup or on background timers.
class MirrorProbeService {
  MirrorProbeService({
    http.Client Function()? clientFactory,
    this.timeout = defaultMirrorProbeTimeout,
    DateTime Function()? clock,
  }) : _clientFactory = clientFactory,
       _clock = clock ?? DateTime.now;

  final http.Client Function()? _clientFactory;
  final Duration timeout;
  final DateTime Function() _clock;

  /// Probes a single [rawOrigin] without cookies, auth headers, or redirects.
  Future<MirrorProbeResult> probeOrigin(
    String rawOrigin, {
    http.Client? client,
  }) async {
    final normalized = normalizeValidHttpsHost(rawOrigin);
    if (normalized == null) {
      return MirrorProbeResult(
        origin: rawOrigin.trim(),
        reachable: false,
        failureReason: MirrorProbeFailureReason.invalidOrigin,
      );
    }

    final ownsClient = client == null && _clientFactory == null;
    final activeClient =
        client ??
        (_clientFactory != null ? _clientFactory() : createDohAwareHttpClient());
    final targetUri = Uri.parse('$normalized/');
    final startedAt = _clock();

    try {
      var response = await _sendCookielessRequest(
        activeClient,
        method: 'HEAD',
        uri: targetUri,
        remaining: timeout,
      );
      var statusCode = response.statusCode;
      var location = response.headers['location'];
      await _cancelStreamQuietly(response.stream);

      if (statusCode == 405 || statusCode == 501) {
        final elapsed = _clock().difference(startedAt);
        final remaining = timeout - elapsed;
        if (remaining <= Duration.zero) {
          return MirrorProbeResult(
            origin: normalized,
            reachable: false,
            failureReason: MirrorProbeFailureReason.timeout,
          );
        }
        response = await _sendCookielessRequest(
          activeClient,
          method: 'GET',
          uri: targetUri,
          remaining: remaining,
        );
        statusCode = response.statusCode;
        location = response.headers['location'];
        await _cancelStreamQuietly(response.stream);
      }

      final elapsedMs = _clock().difference(startedAt).inMilliseconds;
      final latencyMs = elapsedMs < 0 ? 0 : elapsedMs;

      if (statusCode >= 200 && statusCode < 300) {
        return MirrorProbeResult(
          origin: normalized,
          reachable: true,
          latencyMs: latencyMs,
          statusCode: statusCode,
        );
      }

      if (statusCode >= 300 && statusCode < 400) {
        if (_isSameOriginRedirect(
          normalizedOrigin: normalized,
          requestUri: targetUri,
          locationHeader: location,
        )) {
          return MirrorProbeResult(
            origin: normalized,
            reachable: true,
            latencyMs: latencyMs,
            statusCode: statusCode,
          );
        }
        return MirrorProbeResult(
          origin: normalized,
          reachable: false,
          statusCode: statusCode,
          failureReason: MirrorProbeFailureReason.crossOriginRedirect,
        );
      }

      return MirrorProbeResult(
        origin: normalized,
        reachable: false,
        statusCode: statusCode,
        failureReason: MirrorProbeFailureReason.httpError,
      );
    } on TimeoutException {
      return MirrorProbeResult(
        origin: normalized,
        reachable: false,
        failureReason: MirrorProbeFailureReason.timeout,
      );
    } on HandshakeException {
      return MirrorProbeResult(
        origin: normalized,
        reachable: false,
        failureReason: MirrorProbeFailureReason.tlsError,
      );
    } on TlsException {
      return MirrorProbeResult(
        origin: normalized,
        reachable: false,
        failureReason: MirrorProbeFailureReason.tlsError,
      );
    } catch (error) {
      return MirrorProbeResult(
        origin: normalized,
        reachable: false,
        failureReason: _classifyError(error),
      );
    } finally {
      if (ownsClient) {
        activeClient.close();
      }
    }
  }

  /// Probes all [origins] in parallel, invoking [onResult] as each completes.
  Future<List<MirrorProbeResult>> probeAll(
    Iterable<String> origins, {
    void Function(MirrorProbeResult result)? onResult,
  }) async {
    final deduped = <String>[];
    final seen = <String>{};
    for (final raw in origins) {
      final key = normalizeValidHttpsHost(raw) ?? raw.trim();
      if (seen.add(key)) {
        deduped.add(raw);
      }
    }
    if (deduped.isEmpty) {
      return const <MirrorProbeResult>[];
    }

    final ownsClient = _clientFactory == null;
    final sharedClient = ownsClient ? http.Client() : _clientFactory();
    try {
      return await Future.wait<MirrorProbeResult>(
        deduped.map((rawOrigin) async {
          final result = await probeOrigin(rawOrigin, client: sharedClient);
          onResult?.call(result);
          return result;
        }),
      );
    } finally {
      if (ownsClient) {
        sharedClient.close();
      }
    }
  }

  Future<http.StreamedResponse> _sendCookielessRequest(
    http.Client client, {
    required String method,
    required Uri uri,
    required Duration remaining,
  }) {
    final request = http.Request(method, uri)
      ..followRedirects = false
      ..headers['Accept'] = '*/*';
    // Deliberately omit Cookie, Authorization, and any account headers.
    return client.send(request).timeout(remaining);
  }

  Future<void> _cancelStreamQuietly(http.ByteStream stream) async {
    try {
      await stream.listen((_) {}).cancel();
    } catch (_) {}
  }

  bool _isSameOriginRedirect({
    required String normalizedOrigin,
    required Uri requestUri,
    required String? locationHeader,
  }) {
    final rawLocation = locationHeader?.trim();
    if (rawLocation == null || rawLocation.isEmpty) {
      return false;
    }
    final resolved = Uri.tryParse(rawLocation);
    if (resolved == null) {
      return false;
    }
    final target = requestUri.resolveUri(resolved);
    if (target.scheme.toLowerCase() != 'https' ||
        target.host.isEmpty ||
        target.userInfo.isNotEmpty ||
        (target.hasPort && target.port != 443)) {
      return false;
    }
    final targetOrigin = Uri(
      scheme: 'https',
      host: target.host.toLowerCase(),
    ).origin;
    return targetOrigin == normalizedOrigin;
  }

  MirrorProbeFailureReason _classifyError(Object error) {
    final lower = '$error'.toLowerCase();
    if (lower.contains('timeout') || lower.contains('timed out')) {
      return MirrorProbeFailureReason.timeout;
    }
    if (lower.contains('handshake') ||
        lower.contains('tls') ||
        lower.contains('certificate')) {
      return MirrorProbeFailureReason.tlsError;
    }
    return MirrorProbeFailureReason.networkError;
  }
}

/// Default app-wide on-demand mirror probe service.
MirrorProbeService mirrorProbeService = MirrorProbeService();
