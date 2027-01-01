import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:html/parser.dart' as html_parser;
import 'package:http/http.dart' as http;
import 'package:wnacg/backend/favorite_import/title_match.dart';
import 'package:wnacg/backend/jm_bridge.dart'
    show
        defaultJmMaxRedirects,
        defaultJmMaxResponseBytes,
        defaultJmMetadataHosts,
        parseJmId;
import 'package:wnacg/backend/jm_host_discovery.dart'
    show
        defaultJmPublishPageHostProvider,
        isJmPublishPageHost,
        isValidJmDynamicHost,
        resetDefaultJmHostDiscoveryCache,
        resolveJmRedirect,
        sharedJmHttpClient;
import 'package:wnacg/backend/site.dart' show defaultSiteUserAgent;
import 'package:wnacg/basic/methods.dart';

const String jmIdCachePropertyKey = 'jm_comic_id_cache_v1';
const int jmIdCacheMaxEntries = 300;
const Duration defaultJmSearchTimeout = Duration(seconds: 6);
const Duration jmIdPositiveCacheTtl = Duration(days: 30);
const Duration jmIdNegativeCacheTtl = Duration(hours: 24);
const int _maxSearchHosts = 4;
const int _maxChallengeInspectionBytes = 64 * 1024;
const Set<int> _redirectCodes = <int>{301, 302, 303, 307, 308};

final RegExp _jmIdPattern = RegExp(r'^[1-9]\d{0,9}$');
final RegExp _albumHrefPattern = RegExp(r'^/album/([1-9]\d{0,9})(?:/|$)');
final RegExp _whitespacePattern = RegExp(r'\s+');
final RegExp _titleSuffixPattern = RegExp(
  r'\s*(?:[-|–—_]\s*(?:禁漫天堂|18comic(?:\.\w+)?|jmcomic(?:\.\w+)?))\s*$',
  caseSensitive: false,
);
const List<String> _challengeMarkers = <String>[
  'cf-browser-verification',
  'challenge-platform',
  'attention required! | cloudflare',
  'just a moment...',
  'checking your browser before accessing',
  '_cf_chl_opt',
  'cf-turnstile',
];

/// Normalized JM numeric ID string (`^[1-9]\d{0,9}$`), or `null` if invalid.
String? normalizeJmNumericId(String? raw) {
  if (raw == null) return null;
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  final parsed = parseJmId(trimmed);
  if (parsed != null && _jmIdPattern.hasMatch(parsed)) return parsed;
  return _jmIdPattern.hasMatch(trimmed) ? trimmed : null;
}

class _JmIdCacheEntry {
  const _JmIdCacheEntry({required this.jmId, required this.updatedAtMs});

  final String? jmId;
  final int updatedAtMs;

  bool isFresh(DateTime now) {
    final ttl = jmId != null ? jmIdPositiveCacheTtl : jmIdNegativeCacheTtl;
    final ageMs = now.millisecondsSinceEpoch - updatedAtMs;
    return ageMs >= 0 && ageMs < ttl.inMilliseconds;
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'jmId': jmId,
        'ts': updatedAtMs,
      };

  static _JmIdCacheEntry? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final ts = raw['ts'];
    if (ts is! int || ts <= 0) return null;
    final rawJmId = raw['jmId'];
    if (rawJmId == null) {
      return _JmIdCacheEntry(jmId: null, updatedAtMs: ts);
    }
    if (rawJmId is! String) return null;
    final normalized = normalizeJmNumericId(rawJmId);
    if (normalized == null) return null;
    return _JmIdCacheEntry(jmId: normalized, updatedAtMs: ts);
  }
}

typedef JmIdSearchResolver = Future<String?> Function({
  required String title,
  String? author,
});

http.Client? _testHttpClient;
JmIdSearchResolver? _testResolver;
Future<List<String>> Function()? _testHostProvider;
Future<String> Function(String key)? _testLoadProperty;
Future<void> Function(String key, String value)? _testSaveProperty;
DateTime Function() _clock = DateTime.now;
bool _cacheLoaded = false;
Future<void>? _cacheLoadFuture;
final Map<int, _JmIdCacheEntry> _cache = <int, _JmIdCacheEntry>{};
final Map<int, Future<String?>> _inFlight = <int, Future<String?>>{};

@visibleForTesting
void configureJmIdLookupForTest({
  http.Client? client,
  JmIdSearchResolver? resolver,
  Future<List<String>> Function()? hostProvider,
  Future<String> Function(String key)? loadProperty,
  Future<void> Function(String key, String value)? saveProperty,
  DateTime Function()? clock,
}) {
  _testHttpClient = client;
  _testResolver = resolver;
  _testHostProvider = hostProvider;
  _testLoadProperty = loadProperty;
  _testSaveProperty = saveProperty;
  _clock = clock ?? DateTime.now;
  _cacheLoaded = false;
  _cacheLoadFuture = null;
  _cache.clear();
  _inFlight.clear();
}

@visibleForTesting
void resetJmIdLookupForTest() {
  _testHttpClient = null;
  _testResolver = null;
  _testHostProvider = null;
  _testLoadProperty = null;
  _testSaveProperty = null;
  _clock = DateTime.now;
  _cacheLoaded = false;
  _cacheLoadFuture = null;
  _cache.clear();
  _inFlight.clear();
  resetDefaultJmHostDiscoveryCache();
}

Future<void> _ensureCacheLoaded() async {
  if (_cacheLoaded) return;
  final existing = _cacheLoadFuture;
  if (existing != null) {
    await existing;
    return;
  }
  final future = () async {
    try {
      final raw = await (_testLoadProperty != null
          ? _testLoadProperty!(jmIdCachePropertyKey)
          : methods.loadProperty(k: jmIdCachePropertyKey));
      if (raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          for (final entry in decoded.entries) {
            final comicId = int.tryParse('${entry.key}');
            if (comicId == null || comicId <= 0) continue;
            final parsed = _JmIdCacheEntry.fromJson(entry.value);
            if (parsed != null) {
              _cache[comicId] = parsed;
            }
          }
        }
      }
    } catch (_) {
      // Cache read failure is non-fatal; stay silent.
    } finally {
      _cacheLoaded = true;
      _cacheLoadFuture = null;
    }
  }();
  _cacheLoadFuture = future;
  await future;
}

Future<void> _persistCache() async {
  if (_cache.length > jmIdCacheMaxEntries) {
    final sorted = _cache.entries.toList()
      ..sort((a, b) => a.value.updatedAtMs.compareTo(b.value.updatedAtMs));
    final overflow = sorted.length - jmIdCacheMaxEntries;
    for (var i = 0; i < overflow; i++) {
      _cache.remove(sorted[i].key);
    }
  }
  final payload = jsonEncode(<String, Object?>{
    for (final entry in _cache.entries) '${entry.key}': entry.value.toJson(),
  });
  try {
    if (_testSaveProperty != null) {
      await _testSaveProperty!(jmIdCachePropertyKey, payload);
    } else {
      await methods.saveProperty(k: jmIdCachePropertyKey, v: payload);
    }
  } catch (_) {
    // Cache write failure is non-fatal; keep memory cache and stay silent.
  }
}

/// Returns the cached JM numeric ID for [comicId] synchronously if already
/// loaded in memory and still fresh; otherwise `null`.
String? peekCachedJmId(int comicId) {
  if (comicId <= 0 || !_cacheLoaded) return null;
  final entry = _cache[comicId];
  if (entry == null || !entry.isFresh(_clock())) return null;
  return entry.jmId;
}

/// Loads persisted cache if needed and returns the cached JM numeric ID for
/// [comicId] if present and fresh; otherwise `null`.
Future<String?> loadCachedJmId(int comicId) async {
  if (comicId <= 0) return null;
  await _ensureCacheLoaded();
  final entry = _cache[comicId];
  if (entry == null || !entry.isFresh(_clock())) return null;
  return entry.jmId;
}

/// Silently resolves and caches a high-confidence JM numeric ID for [comicId].
///
/// Reuses existing fresh cache (both positive hits and short-term negative
/// misses), deduplicates concurrent in-flight requests per [comicId], and
/// never throws. Returns `null` when unavailable, challenged, or uncertain.
Future<String?> resolveJmIdForComicInBackground({
  required int comicId,
  required String title,
  String? author,
  bool force = false,
}) {
  if (comicId <= 0 || title.trim().isEmpty) {
    return Future<String?>.value(null);
  }
  final existing = _inFlight[comicId];
  if (existing != null) return existing;

  final task = _resolveJmIdInternal(
    comicId: comicId,
    title: title,
    author: author,
    force: force,
  ).whenComplete(() {
    _inFlight.remove(comicId);
  });
  _inFlight[comicId] = task;
  return task;
}

Future<String?> _resolveJmIdInternal({
  required int comicId,
  required String title,
  String? author,
  required bool force,
}) async {
  await _ensureCacheLoaded();
  final now = _clock();
  if (!force) {
    final cached = _cache[comicId];
    if (cached != null && cached.isFresh(now)) {
      return cached.jmId;
    }
  }

  String? resolved;
  var shouldCacheResult = false;
  try {
    final testResolver = _testResolver;
    if (testResolver != null) {
      resolved = normalizeJmNumericId(
        await testResolver(title: title, author: author),
      );
      shouldCacheResult = true;
    } else {
      final result = await _searchJmIdByTitle(title: title, author: author);
      resolved = result.jmId;
      shouldCacheResult = result.cacheable;
    }
  } catch (_) {
    resolved = null;
    // Network/timeout/unknown errors still get a short-term negative cache
    // only when explicitly resolved as miss; avoid hammering on hard errors
    // by applying negative cache briefly.
    shouldCacheResult = true;
  }

  if (shouldCacheResult) {
    _cache[comicId] = _JmIdCacheEntry(
      jmId: resolved,
      updatedAtMs: _clock().millisecondsSinceEpoch,
    );
    await _persistCache();
  }
  return resolved;
}

/// Parses album candidates `(id, title)` from a JM search results HTML page.
///
/// Returns `null` if the page looks like a challenge / anti-bot gate.
List<({int id, String title})>? parseJmSearchHits(String html) {
  if (html.isEmpty) return const <({int id, String title})>[];
  final lowerSample = html.length > _maxChallengeInspectionBytes
      ? html.substring(0, _maxChallengeInspectionBytes).toLowerCase()
      : html.toLowerCase();
  if (_challengeMarkers.any(lowerSample.contains)) {
    return null;
  }
  final doc = html_parser.parse(html);
  final seen = <int>{};
  final hits = <({int id, String title})>[];
  for (final anchor in doc.querySelectorAll('a[href]')) {
    final href = anchor.attributes['href']?.trim() ?? '';
    final path = _extractPath(href);
    if (path == null) continue;
    final match = _albumHrefPattern.firstMatch(path);
    if (match == null) continue;
    final idStr = match.group(1)!;
    final id = int.tryParse(idStr);
    if (id == null || id <= 0 || !seen.add(id)) continue;

    final rawTitle = _extractAnchorTitle(anchor);
    if (rawTitle.isEmpty) continue;
    hits.add((id: id, title: rawTitle));
  }
  return hits;
}

String? _extractPath(String href) {
  if (href.isEmpty) return null;
  if (href.startsWith('/')) {
    final queryIdx = href.indexOf('?');
    final hashIdx = href.indexOf('#');
    var end = href.length;
    if (queryIdx >= 0 && queryIdx < end) end = queryIdx;
    if (hashIdx >= 0 && hashIdx < end) end = hashIdx;
    return href.substring(0, end);
  }
  final uri = Uri.tryParse(href);
  if (uri == null || (uri.scheme != 'https' && uri.scheme != 'http')) {
    return null;
  }
  return uri.path;
}

String _extractAnchorTitle(dynamic anchor) {
  final attrTitle = (anchor.attributes['title'] as String?)?.trim() ?? '';
  if (attrTitle.isNotEmpty) {
    return _cleanTitle(attrTitle);
  }
  final imgAlt =
      (anchor.querySelector('img')?.attributes['alt'] as String?)?.trim() ?? '';
  if (imgAlt.isNotEmpty) {
    return _cleanTitle(imgAlt);
  }
  final text = (anchor.text as String?)?.trim() ?? '';
  return _cleanTitle(text);
}

String _cleanTitle(String raw) {
  return raw
      .replaceAll(_whitespacePattern, ' ')
      .replaceAll(_titleSuffixPattern, '')
      .trim();
}

/// Selects a JM ID only when [rankSearchHits] returns [MatchConfidence.high]
/// (exactly one exact folded-title equality match).
String? matchHighConfidenceJmId({
  required String title,
  String? author,
  required List<({int id, String title})> hits,
}) {
  if (hits.isEmpty || title.trim().isEmpty) return null;
  final result = rankSearchHits(
    externalTitle: title,
    author: author,
    hits: hits,
  );
  if (result.confidence != MatchConfidence.high) return null;
  final exactHits = result.hits.where((hit) => hit.exact).toList();
  if (exactHits.length != 1) return null;
  return normalizeJmNumericId('${exactHits.first.id}');
}

Future<({String? jmId, bool cacheable})> _searchJmIdByTitle({
  required String title,
  String? author,
}) async {
  final queries = favoriteSearchQueries(title, author: author);
  if (queries.isEmpty) {
    return (jmId: null, cacheable: true);
  }
  final query = queries.first;
  if (query.runes.length < 2) {
    return (jmId: null, cacheable: true);
  }

  final client = _testHttpClient ?? sharedJmHttpClient();
  final clock = Stopwatch()..start();
  final discoveryBudget = Duration(
    milliseconds: (defaultJmSearchTimeout.inMilliseconds ~/ 4).clamp(
      0,
      1500,
    ),
  );
  var advertised = const <String>[];
  if (discoveryBudget > Duration.zero) {
    final provider =
        _testHostProvider ??
        (_testHttpClient == null ? defaultJmPublishPageHostProvider.call : null);
    if (provider != null) {
      try {
        advertised = await provider().timeout(discoveryBudget);
      } catch (_) {
        // Discovery failure is non-fatal; fall back to static hosts.
      }
    }
  }

  final staticHosts = defaultJmMetadataHosts
      .map((h) => h.trim().toLowerCase())
      .where((h) => h.isNotEmpty)
      .toSet();
  final ordered = <String>{};
  for (final raw in advertised) {
    final host = raw.trim().toLowerCase();
    if (isJmPublishPageHost(host)) continue;
    if (staticHosts.contains(host) || isValidJmDynamicHost(host)) {
      ordered.add(host);
    }
    if (ordered.length >= _maxSearchHosts - 1) break;
  }
  ordered.addAll(staticHosts);
  final candidates = ordered.take(_maxSearchHosts).toList();
  final allowed = candidates.toSet();
  final triedHosts = <String>{};
  final visitedUrls = <String>{};

  for (final host in candidates) {
    if (triedHosts.contains(host)) continue;
    final remaining = defaultJmSearchTimeout - clock.elapsed;
    if (remaining <= Duration.zero || triedHosts.length >= _maxSearchHosts) {
      break;
    }
    final routesLeft = candidates
        .where((h) => !triedHosts.contains(h))
        .length;
    final routeBudget = Duration(
      microseconds: remaining.inMicroseconds ~/ routesLeft,
    );
    final body = await _cookieLessSearchGet(
      initialUri: Uri.https(host, '/search/photos', <String, String>{
        'search_query': query,
      }),
      allowedHosts: allowed,
      triedHosts: triedHosts,
      visitedUrls: visitedUrls,
      client: client,
      timeout: routeBudget,
    );
    if (body == null) continue;
    final hits = parseJmSearchHits(body);
    if (hits == null) {
      // Challenge detected; try next allowed host if time remains.
      continue;
    }
    final matched = matchHighConfidenceJmId(
      title: title,
      author: author,
      hits: hits,
    );
    return (jmId: matched, cacheable: true);
  }
  return (jmId: null, cacheable: true);
}

Future<String?> _cookieLessSearchGet({
  required Uri initialUri,
  required Set<String> allowedHosts,
  required Set<String> triedHosts,
  required Set<String> visitedUrls,
  required http.Client client,
  required Duration timeout,
}) async {
  var uri = initialUri;
  final clock = Stopwatch()..start();
  for (var redirects = 0; redirects <= defaultJmMaxRedirects; redirects++) {
    final remaining = timeout - clock.elapsed;
    if (remaining <= Duration.zero) return null;
    final host = uri.host.toLowerCase();
    if (!allowedHosts.contains(host)) {
      return null;
    }
    if (uri.scheme != 'https' || uri.userInfo.isNotEmpty || uri.hasPort) {
      return null;
    }
    final canonicalUrl = uri.replace(host: host).toString();
    if ((!triedHosts.contains(host) && triedHosts.length >= _maxSearchHosts) ||
        !visitedUrls.add(canonicalUrl)) {
      return null;
    }
    triedHosts.add(host);
    final request = http.Request('GET', uri)
      ..followRedirects = false
      ..headers['User-Agent'] = defaultSiteUserAgent
      ..headers['Accept'] = 'text/html,application/xhtml+xml';
    http.StreamedResponse streamed;
    try {
      streamed = await client.send(request).timeout(remaining);
    } catch (_) {
      return null;
    }
    final status = streamed.statusCode;
    if (_redirectCodes.contains(status)) {
      unawaited(streamed.stream.drain<void>().catchError((_) {}));
      final next = resolveJmRedirect(uri, streamed.headers['location']);
      if (next == null || !_isSafeJmSearchUri(next)) return null;
      uri = next;
      continue;
    }
    if (status < 200 || status >= 300) {
      unawaited(streamed.stream.drain<void>().catchError((_) {}));
      return null;
    }
    final bytes = <int>[];
    try {
      await for (final chunk in streamed.stream.timeout(
        timeout - clock.elapsed,
      )) {
        if (bytes.length + chunk.length > defaultJmMaxResponseBytes) {
          return null;
        }
        bytes.addAll(chunk);
      }
    } catch (_) {
      return null;
    }
    return utf8.decode(bytes, allowMalformed: true);
  }
  return null;
}

bool _isSafeJmSearchUri(Uri uri) =>
    uri.scheme == 'https' &&
    uri.hasAuthority &&
    uri.userInfo.isEmpty &&
    !uri.hasPort &&
    uri.authority == uri.host &&
    !uri.hasFragment;
