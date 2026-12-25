import 'dart:async';
import 'dart:convert';
import 'dart:typed_data' show BytesBuilder;

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:html/parser.dart' as html_parser;
import 'package:http/http.dart' as http;
import 'package:wnacg/backend/doh.dart' show createDohAwareHttpClient;
import 'package:wnacg/backend/site.dart' show defaultSiteUserAgent;

const String defaultJmPublishPageUrl = 'https://jmcomicgo.org/';

/// Legacy entry point; retained for callers, not queried by default.
const String defaultJmPublishRedirectUrl = 'https://jm365.work/3YeBdF';

/// Publication hosts, including the checked 301 landing host, are never albums.
const Set<String> defaultJmPublishPageHosts = <String>{
  'jmcomicgo.org',
  'jmcomicvv.site',
  'jm365.work',
};
const Duration defaultJmDiscoveryTimeout = Duration(seconds: 2);
const int defaultJmDiscoveryMaxResponseBytes = 512 * 1024;
const int defaultJmDiscoveryMaxRedirects = 1;
const Duration defaultJmDiscoveryCacheTtl = Duration(minutes: 15);
const Duration defaultJmDiscoveryFailureTtl = Duration(minutes: 1);
const int defaultJmDiscoveryMaxHosts = 6;

/// Compatibility option: each provider now needs just one cache entry.
const int defaultJmDiscoveryMaxCacheEntries = 1;
const Set<int> jmRedirectStatusCodes = <int>{301, 302, 303, 307, 308};
const List<String> _webRouteContainerSelectors = <String>[
  'div.international span',
  'div.southeast_asia span',
  'div.china span',
  'div.first_line span',
  'div.second_line span',
];
const List<String> _challengeMarkers = <String>[
  'cf-browser-verification',
  'challenge-platform',
  'attention required! | cloudflare',
  'just a moment...',
  'checking your browser before accessing',
  '_cf_chl_opt',
  'cf-turnstile',
];
final RegExp _dnsHost = RegExp(
  r'^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,24}$',
);
final RegExp _brand = RegExp(
  r'^(?:18comic(?:-[a-z0-9]{1,8}|\d{0,4})|comic18j(?:-[a-z0-9]{1,8}|\d{0,4})|jmcomic(?:-[a-z0-9]{1,8}|[a-z0-9]{0,4})|jm-comic(?:-[a-z0-9]{1,8}|\d{0,4})|jm\d{1,6}(?:[a-z0-9-]{0,8}))$',
);

bool isJmPublishPageHost(String host) {
  final normalized = host.trim().toLowerCase();
  return defaultJmPublishPageHosts.any(
    (excluded) => normalized == excluded || normalized.endsWith('.$excluded'),
  );
}

/// Syntax check only, NOT a trust decision. Hosts must additionally come from
/// an explicit caller allowlist or advertised routes on the trusted publication.
String? normalizeJmDynamicHost(String raw) {
  final host = raw.trim().toLowerCase();
  if (host.length > 253 || !_dnsHost.hasMatch(host) || isJmPublishPageHost(host)) {
    return null;
  }
  final labels = host.split('.');
  if (labels.length != 2 && !(labels.length == 3 && labels.first == 'www')) {
    return null;
  }
  return _brand.hasMatch(labels[labels.length - 2]) ? host : null;
}

bool isValidJmDynamicHost(String host) => normalizeJmDynamicHost(host) != null;

/// Canonical ASCII authority only: no credentials, ports, escapes or aliases.
bool isSafeJmHttpsUri(Uri uri) =>
    uri.scheme == 'https' &&
    uri.hasAuthority &&
    uri.userInfo.isEmpty &&
    !uri.hasPort &&
    _dnsHost.hasMatch(uri.host) &&
    uri.authority == uri.host &&
    !uri.hasQuery &&
    !uri.hasFragment;

/// Redirects are untrusted text; reject encodings before URI normalization.
Uri? resolveJmRedirect(Uri current, String? location) {
  if (location == null ||
      location.isEmpty ||
      RegExp(r'[\s%\\]').hasMatch(location)) {
    return null;
  }
  try {
    return current.resolve(location);
  } on FormatException {
    return null;
  }
}

/// Only advertised route spans count. Links, metadata, scripts and the page's
/// own landing origin are not evidence that a domain serves albums.
List<String> extractJmDynamicHostsFromHtml(
  String html, {
  int maxHosts = defaultJmDiscoveryMaxHosts,
}) {
  if (html.isEmpty || maxHosts <= 0) return const [];
  final doc = html_parser.parse(html);
  final hosts = <String>{};
  for (final selector in _webRouteContainerSelectors) {
    for (final span in doc.querySelectorAll(selector)) {
      if (span.children.isNotEmpty) continue;
      final text = span.text.trim();
      if (text.isEmpty || RegExp(r'[\s%\\]').hasMatch(text)) continue;
      final uri = Uri.tryParse(text.contains('://') ? text : 'https://$text');
      if (uri == null || !isSafeJmHttpsUri(uri)) continue;
      if (uri.path.isNotEmpty && uri.path != '/') continue;
      final host = normalizeJmDynamicHost(uri.host);
      if (host != null) hosts.add(host);
      if (hosts.length >= maxHosts) return hosts.toList();
    }
  }
  return hosts.toList();
}

bool isJmChallengeHtml(String html) {
  final lower = html.toLowerCase();
  return _challengeMarkers.any(lower.contains);
}

bool hasJmChallengeHeader(Map<String, String> headers) => headers.entries.any(
  (entry) => entry.key.toLowerCase() == 'cf-mitigated' &&
      entry.value.toLowerCase().contains('challenge'),
);

/// Cancel, never drain, bodies that will not be parsed. Do not wait for a
/// transport's cancellation future: a broken stream must not stall failover.
void _cancelBody(StreamSubscription<List<int>>? subscription) {
  if (subscription == null) return;
  unawaited(subscription.cancel().catchError((Object _) {}));
}

void discardJmResponse(http.StreamedResponse response) {
  _cancelBody(response.stream.listen((_) {}, onError: (Object _) {}));
}

/// A timed-out injected send cannot be forcibly aborted through Client's
/// interface. Dispose its eventual response instead of leaking an unread body.
Future<http.StreamedResponse> sendJmHtmlRequest(
  http.Client client,
  Uri uri,
  Duration timeout,
) async {
  if (timeout <= Duration.zero) throw TimeoutException('JM request deadline');
  final request = http.Request('GET', uri)
    ..followRedirects = false
    ..headers['Accept'] = 'text/html,application/xhtml+xml;q=0.9'
    ..headers['User-Agent'] = defaultSiteUserAgent;
  var expired = false;
  final pending = client.send(request).then((response) {
    if (expired) discardJmResponse(response);
    return response;
  });
  return pending.timeout(timeout, onTimeout: () {
    expired = true;
    throw TimeoutException('JM request deadline');
  });
}

/// One absolute timer, not a per-chunk inactivity timer. Cancels on timeout,
/// overflow and stream errors; never accumulates a giant chunk before checking.
Future<String> readJmHtml(
  http.StreamedResponse response, {
  required Duration timeout,
  required int maxBytes,
  bool allowTruncation = false,
}) {
  final result = Completer<String>();
  final bytes = BytesBuilder(copy: false);
  StreamSubscription<List<int>>? subscription;
  Timer? timer;
  void finish([Object? error, StackTrace? stack]) {
    if (result.isCompleted) return;
    timer?.cancel();
    _cancelBody(subscription);
    if (error != null) {
      result.completeError(error, stack);
    } else {
      result.complete(utf8.decode(bytes.takeBytes(), allowMalformed: true));
    }
  }

  timer = Timer(timeout > Duration.zero ? timeout : Duration.zero,
      () => finish(TimeoutException('JM body deadline')));
  subscription = response.stream.listen((chunk) {
    if (result.isCompleted) return;
    final available = maxBytes - bytes.length;
    if (chunk.length > available) {
      if (allowTruncation) {
        if (available > 0) bytes.add(chunk.sublist(0, available));
        finish();
      } else {
        finish(const FormatException('JM HTML response too large'));
      }
    } else {
      bytes.add(chunk);
    }
  }, onError: (Object error, StackTrace stack) => finish(error, stack),
      onDone: () => finish(), cancelOnError: true);
  // Also handles unusual synchronous injected streams.
  if (result.isCompleted) _cancelBody(subscription);
  return result.future;
}

/// Only the observed exact publication roots are trusted. A brand-like domain
/// or publication subdomain does not authorize a publication redirect.
bool _isPublishTarget(Uri uri) =>
    isSafeJmHttpsUri(uri) &&
    (uri.path.isEmpty || uri.path == '/') &&
    (uri.host == 'jmcomicgo.org' || uri.host == 'jmcomicvv.site');

class JmPublishPageHostProvider {
  final List<Uri> publishUrls;
  final http.Client? client;
  final Duration timeout;
  final int maxResponseBytes;
  final int maxRedirects;
  final int maxHosts;
  final Duration cacheTtl;
  final Duration failureCacheTtl;
  final int maxCacheEntries;
  final DateTime Function() _clock;
  List<String>? _cached;
  DateTime? _expiresAt;
  Future<List<String>>? _inFlight;

  JmPublishPageHostProvider({
    List<Uri>? publishUrls,
    this.client,
    this.timeout = defaultJmDiscoveryTimeout,
    this.maxResponseBytes = defaultJmDiscoveryMaxResponseBytes,
    this.maxRedirects = defaultJmDiscoveryMaxRedirects,
    this.maxHosts = defaultJmDiscoveryMaxHosts,
    this.cacheTtl = defaultJmDiscoveryCacheTtl,
    this.failureCacheTtl = defaultJmDiscoveryFailureTtl,
    this.maxCacheEntries = defaultJmDiscoveryMaxCacheEntries,
    DateTime Function()? clock,
  }) : publishUrls = List<Uri>.unmodifiable(
         publishUrls ?? [Uri.parse(defaultJmPublishPageUrl)],
       ),
       _clock = clock ?? DateTime.now;

  void clearCache() {
    _cached = null;
    _expiresAt = null;
  }

  Future<List<String>> call({http.Client? overrideClient}) async {
    // An override is isolated from the singleton's cache/client/in-flight work.
    if (overrideClient != null) {
      return JmPublishPageHostProvider(
        publishUrls: publishUrls,
        client: overrideClient,
        timeout: timeout,
        maxResponseBytes: maxResponseBytes,
        maxRedirects: maxRedirects,
        maxHosts: maxHosts,
        maxCacheEntries: 0,
      )();
    }
    if (_cached != null && _clock().isBefore(_expiresAt!)) return _cached!;
    final pending = _inFlight ??= _discover();
    try {
      return await pending;
    } finally {
      if (identical(_inFlight, pending)) _inFlight = null;
    }
  }

  Future<List<String>> _discover() async {
    final effectiveClient = client ?? sharedJmHttpClient();
    final clock = Stopwatch()..start();
    final visited = <Uri>{};
    List<String> hosts = const [];
    for (final initial in publishUrls) {
      var uri = initial;
      try {
        for (var hop = 0; hop <= maxRedirects; hop++) {
          if (!_isPublishTarget(uri) ||
              !visited.add(uri) ||
              clock.elapsed >= timeout) {
            break;
          }
          final response = await sendJmHtmlRequest(
            effectiveClient,
            uri,
            timeout - clock.elapsed,
          );
          if (jmRedirectStatusCodes.contains(response.statusCode)) {
            discardJmResponse(response);
            final next = resolveJmRedirect(uri, response.headers['location']);
            if (next == null) break;
            uri = next;
            continue;
          }
          if (response.statusCode != 200 ||
              hasJmChallengeHeader(response.headers)) {
            discardJmResponse(response);
            break;
          }
          final html = await readJmHtml(
            response,
            timeout: timeout - clock.elapsed,
            maxBytes: maxResponseBytes,
          );
          if (!isJmChallengeHtml(html)) {
            hosts = extractJmDynamicHostsFromHtml(html, maxHosts: maxHosts);
          }
          break;
        }
      } on Exception {
        // A publication failure never prevents static album fallback.
      }
      if (hosts.isNotEmpty) break;
    }
    final immutable = List<String>.unmodifiable(hosts);
    if (maxCacheEntries > 0) {
      _cached = immutable;
      _expiresAt = _clock().add(hosts.isEmpty ? failureCacheTtl : cacheTtl);
    }
    return immutable;
  }
}

http.Client? _defaultJmHttpClient;
http.Client Function()? _jmHttpClientFactoryForTest;

/// Returns the lazy shared cookie-less [http.Client] for JM host discovery,
/// metadata fallback, and background ID lookup when no test client is injected.
///
/// Kept strictly separate from `site.dart` so wnacg cookies or headers never
/// leak to JM hosts.
http.Client sharedJmHttpClient() {
  return _defaultJmHttpClient ??=
      (_jmHttpClientFactoryForTest ?? createDohAwareHttpClient)();
}

/// Closes and discards the lazily created shared JM [http.Client], if any.
void closeJmHttpClient() {
  _defaultJmHttpClient?.close();
  _defaultJmHttpClient = null;
}

/// Overrides the factory used by [sharedJmHttpClient] in tests and resets any
/// existing shared client instance.
@visibleForTesting
void setJmHttpClientFactoryForTest(http.Client Function()? factory) {
  _jmHttpClientFactoryForTest = factory;
  closeJmHttpClient();
}

final JmPublishPageHostProvider defaultJmPublishPageHostProvider =
    JmPublishPageHostProvider();

void resetDefaultJmHostDiscoveryCache() {
  defaultJmPublishPageHostProvider.clearCache();
  closeJmHttpClient();
}
