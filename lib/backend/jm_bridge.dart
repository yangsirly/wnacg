import 'dart:async';
import 'dart:convert';
import 'dart:typed_data' show BytesBuilder;

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:http/http.dart' as http;
import 'package:wnacg/backend/site.dart' show defaultSiteUserAgent;

/// Default timeout for a single cookie-less JM metadata lookup.
const Duration defaultJmTimeout = Duration(seconds: 10);

/// Maximum number of allowlisted HTTPS redirects followed during a lookup.
const int defaultJmMaxRedirects = 3;

/// Maximum HTML response payload size accepted for JM metadata parsing.
const int defaultJmMaxResponseBytes = 2 * 1024 * 1024; // 2 MiB

/// Explicit allowlist of public JM web hosts used for cookie-less metadata GET.
const List<String> defaultJmMetadataHosts = <String>[
  '18comic.vip',
  '18comic.org',
  'jmcomic.me',
];

const Set<int> _redirectStatusCodes = <int>{301, 302, 303, 307, 308};

const List<String> _jmChallengeMarkers = <String>[
  'cf-browser-verification',
  'challenge-platform',
  'attention required! | cloudflare',
  'just a moment...',
  'checking your browser before accessing',
  '_cf_chl_opt',
  'cf-turnstile',
];

final RegExp _jmNumericIdPattern = RegExp(r'^[1-9]\d{0,9}$');
final RegExp _explicitJmQueryPattern = RegExp(
  r'^(?:jm|禁漫号|禁漫)\s*[:：#\-]?\s*([1-9]\d{0,9})$',
  caseSensitive: false,
);
final RegExp _jmAlbumPathIdPattern = RegExp(r'/album/(\d+)(?:/|$|\?|#)');
final RegExp _whitespacePattern = RegExp(r'\s+');
final RegExp _titleSuffixPattern = RegExp(
  r'\s*(?:[-|–—_]\s*(?:禁漫天堂|18comic(?:\.\w+)?|jmcomic(?:\.\w+)?))\s*$',
  caseSensitive: false,
);
final RegExp _authorLabelPattern = RegExp(
  r'^(?:作者|author)\s*[:：]\s*',
  caseSensitive: false,
);

http.Client? _injectedJmClient;

/// Sets an optional shared [http.Client] override for tests.
void setJmBridgeHttpClient(http.Client? client) {
  _injectedJmClient = client;
}

/// Base exception for JM numeric-ID bridge errors.
class JmBridgeException implements Exception {
  final String message;
  final Uri? uri;

  const JmBridgeException(this.message, {this.uri});

  @override
  String toString() =>
      uri == null ? 'JmBridgeException: $message' : 'JmBridgeException($uri): $message';
}

/// Thrown when a JM request or redirect targets a host outside the allowlist
/// or attempts to downgrade from HTTPS.
class JmBridgeHostNotAllowedException extends JmBridgeException {
  const JmBridgeHostNotAllowedException(super.message, {super.uri});
}

/// Thrown when a JM metadata endpoint returns a non-2xx HTTP status.
class JmBridgeHttpException extends JmBridgeException {
  final int statusCode;

  const JmBridgeHttpException(
    super.message, {
    required this.statusCode,
    super.uri,
  });
}

/// Thrown when a JM metadata endpoint responds with an anti-bot challenge.
class JmBridgeChallengeException extends JmBridgeException {
  const JmBridgeChallengeException(super.message, {super.uri});
}

/// Thrown when fetched HTML does not contain valid JM album metadata.
class JmBridgeParseException extends JmBridgeException {
  const JmBridgeParseException(super.message, {super.uri});
}

/// Minimal metadata extracted from a JM album page.
///
/// Intentionally excludes images, pages, chapters, and credentials.
class JmAlbumMetadata {
  final String jmId;
  final String title;
  final String? author;
  final Uri? sourceUri;

  const JmAlbumMetadata({
    required this.jmId,
    required this.title,
    this.author,
    this.sourceUri,
  });

  /// Keyword used when searching WNACG. Never conflates [jmId] with WNACG ID.
  String get searchKeyword => title;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is JmAlbumMetadata &&
          jmId == other.jmId &&
          title == other.title &&
          author == other.author &&
          sourceUri == other.sourceUri;

  @override
  int get hashCode => Object.hash(jmId, title, author, sourceUri);

  @override
  String toString() =>
      'JmAlbumMetadata(jmId: $jmId, title: $title, author: $author, sourceUri: $sourceUri)';
}

/// Parses a user-entered JM numeric ID (either bare digits or explicitly
/// prefixed such as `JM123456` / `禁漫123456`). Returns `null` if invalid.
String? parseJmId(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  if (_jmNumericIdPattern.hasMatch(trimmed)) {
    return trimmed;
  }
  return parseExplicitJmQuery(trimmed);
}

/// Parses only explicitly prefixed JM queries (e.g. `JM123456`, `jm:123456`,
/// `禁漫123456`, `禁漫号：123456`). Bare numeric queries return `null` so normal
/// WNACG searches are never silently hijacked.
String? parseExplicitJmQuery(String raw) {
  final trimmed = raw.trim();
  final match = _explicitJmQueryPattern.firstMatch(trimmed);
  return match?.group(1);
}

String _normalizeAllowedHost(String host) {
  final normalized = host.trim().toLowerCase();
  if (normalized.isEmpty ||
      normalized.contains('/') ||
      normalized.contains(':') ||
      normalized.contains('@') ||
      normalized.contains('?') ||
      normalized.contains('#') ||
      _whitespacePattern.hasMatch(normalized)) {
    throw JmBridgeHostNotAllowedException('Invalid allowlisted host: "$host"');
  }
  return normalized;
}

Set<String> _buildAllowedHostSet(List<String> allowedHosts) {
  final set = <String>{
    for (final host in allowedHosts) _normalizeAllowedHost(host),
  };
  if (set.isEmpty) {
    throw const JmBridgeHostNotAllowedException('Allowlisted JM host list is empty');
  }
  return set;
}

Uri _validateTargetUri(Uri uri, Set<String> allowedHosts) {
  if (uri.scheme != 'https') {
    throw JmBridgeHostNotAllowedException(
      'Only HTTPS JM metadata requests are allowed',
      uri: uri,
    );
  }
  if (uri.userInfo.isNotEmpty || uri.hasPort && uri.port != 443) {
    throw JmBridgeHostNotAllowedException(
      'JM metadata URI must not contain userInfo or non-default port',
      uri: uri,
    );
  }
  final host = uri.host.toLowerCase();
  if (!allowedHosts.contains(host)) {
    throw JmBridgeHostNotAllowedException(
      'Host "$host" is not in the JM metadata allowlist',
      uri: uri,
    );
  }
  return uri;
}

String _normalizeText(String raw) => raw.replaceAll(_whitespacePattern, ' ').trim();

String _cleanTitle(String raw) {
  var cleaned = _normalizeText(raw);
  // Strip repeated site suffix patterns like "Title - 禁漫天堂".
  String next;
  do {
    next = cleaned.replaceFirst(_titleSuffixPattern, '').trim();
    if (next == cleaned) break;
    cleaned = next;
  } while (cleaned.isNotEmpty);
  return cleaned;
}

bool _looksLikeChallenge(String htmlLower) {
  for (final marker in _jmChallengeMarkers) {
    if (htmlLower.contains(marker)) return true;
  }
  return false;
}

String? _extractCanonicalId(dom.Document doc) {
  final candidates = <String?>[
    doc.querySelector('link[rel="canonical"]')?.attributes['href'],
    doc.querySelector('meta[property="og:url"]')?.attributes['content'],
  ];
  for (final candidate in candidates) {
    if (candidate == null) continue;
    final match = _jmAlbumPathIdPattern.firstMatch(candidate);
    if (match != null) return match.group(1);
  }
  return null;
}

String? _extractTitle(dom.Document doc) {
  final candidates = <String?>[
    doc.querySelector('h1#book-name')?.text,
    doc.querySelector('h1[itemprop="name"]')?.text,
    doc.querySelector('meta[property="og:title"]')?.attributes['content'],
    doc.querySelector('title')?.text,
  ];
  for (final candidate in candidates) {
    if (candidate == null) continue;
    final cleaned = _cleanTitle(candidate);
    if (cleaned.isNotEmpty) return cleaned;
  }
  return null;
}

String? _extractAuthor(dom.Document doc) {
  final directSelectors = <String>[
    '[itemprop="author"] a',
    '[itemprop="author"]',
    'span[data-type="author"] a',
    'span[data-type="author"]',
  ];
  for (final selector in directSelectors) {
    final el = doc.querySelector(selector);
    if (el == null) continue;
    final cleaned = _cleanAuthor(el.text);
    if (cleaned != null) return cleaned;
  }

  for (final block in doc.querySelectorAll('.tag-block')) {
    final labelText = _normalizeText(block.text);
    if (!_authorLabelPattern.hasMatch(labelText)) continue;
    final link = block.querySelector('a');
    final cleaned = _cleanAuthor(
      link != null ? link.text : labelText.replaceFirst(_authorLabelPattern, ''),
    );
    if (cleaned != null) return cleaned;
  }

  final metaAuthor = doc.querySelector('meta[name="author"]')?.attributes['content'];
  if (metaAuthor != null) {
    return _cleanAuthor(metaAuthor);
  }
  return null;
}

String? _cleanAuthor(String raw) {
  final cleaned = _normalizeText(raw.replaceFirst(_authorLabelPattern, ''));
  if (cleaned.isEmpty) return null;
  final lower = cleaned.toLowerCase();
  if (lower == '無' || lower == '无' || lower == 'n/a' || lower == 'unknown') {
    return null;
  }
  return cleaned;
}

/// Parses only `jmId`, `title`, and optional `author` from a JM album HTML page.
///
/// Rejects anti-bot challenge pages, missing titles, and mismatched canonical
/// album IDs.
JmAlbumMetadata parseJmAlbumMetadata(
  String html, {
  required String expectedId,
  Uri? sourceUri,
}) {
  final normalizedId = parseJmId(expectedId);
  if (normalizedId == null) {
    throw JmBridgeException('Invalid JM ID: "$expectedId"');
  }
  final lower = html.toLowerCase();
  if (_looksLikeChallenge(lower)) {
    throw JmBridgeChallengeException(
      'JM page returned an anti-bot challenge',
      uri: sourceUri,
    );
  }
  final doc = html_parser.parse(html);
  final canonicalId = _extractCanonicalId(doc);
  if (canonicalId != null && canonicalId != normalizedId) {
    throw JmBridgeParseException(
      'Returned album ID ($canonicalId) does not match requested JM ID ($normalizedId)',
      uri: sourceUri,
    );
  }
  final title = _extractTitle(doc);
  if (title == null || title.isEmpty) {
    throw JmBridgeParseException(
      'Unable to parse album title from JM page',
      uri: sourceUri,
    );
  }
  final author = _extractAuthor(doc);
  return JmAlbumMetadata(
    jmId: normalizedId,
    title: title,
    author: author,
    sourceUri: sourceUri,
  );
}

Future<({String body, Uri finalUri})> _cookieLessGetHtml({
  required Uri initialUri,
  required Set<String> allowedHosts,
  required http.Client client,
  required Duration timeout,
}) async {
  var currentUri = _validateTargetUri(initialUri, allowedHosts);
  final deadline = Stopwatch()..start();

  for (var redirects = 0; redirects <= defaultJmMaxRedirects; redirects++) {
    final remaining = timeout - deadline.elapsed;
    if (remaining <= Duration.zero) {
      throw JmBridgeException('JM metadata request timed out', uri: currentUri);
    }

    final request = http.Request('GET', currentUri)
      ..followRedirects = false
      ..headers['Accept'] = 'text/html,application/xhtml+xml;q=0.9,*/*;q=0.8'
      ..headers['User-Agent'] = defaultSiteUserAgent;
    // Explicitly never attach Cookie, Authorization, or Referer headers.
    request.headers.remove('cookie');
    request.headers.remove('authorization');
    request.headers.remove('referer');

    final streamed = await client.send(request).timeout(remaining);

    if (_redirectStatusCodes.contains(streamed.statusCode)) {
      await streamed.stream.drain<void>();
      final location = streamed.headers['location'];
      if (location == null || location.trim().isEmpty) {
        throw JmBridgeHttpException(
          'Redirect missing Location header',
          statusCode: streamed.statusCode,
          uri: currentUri,
        );
      }
      if (redirects >= defaultJmMaxRedirects) {
        throw JmBridgeException(
          'Exceeded maximum allowlisted redirects ($defaultJmMaxRedirects)',
          uri: currentUri,
        );
      }
      currentUri = _validateTargetUri(currentUri.resolve(location.trim()), allowedHosts);
      continue;
    }

    if (streamed.statusCode < 200 || streamed.statusCode >= 300) {
      await streamed.stream.drain<void>();
      throw JmBridgeHttpException(
        'JM metadata request failed with HTTP ${streamed.statusCode}',
        statusCode: streamed.statusCode,
        uri: currentUri,
      );
    }

    final builder = BytesBuilder(copy: false);
    await for (final chunk in streamed.stream.timeout(
      timeout - deadline.elapsed > Duration.zero
          ? timeout - deadline.elapsed
          : Duration.zero,
    )) {
      builder.add(chunk);
      if (builder.length > defaultJmMaxResponseBytes) {
        throw JmBridgeException(
          'JM metadata response exceeded $defaultJmMaxResponseBytes bytes',
          uri: currentUri,
        );
      }
    }
    final decoded = utf8.decode(builder.takeBytes(), allowMalformed: true);
    return (body: decoded, finalUri: currentUri);
  }

  throw JmBridgeException('Exceeded redirect limit', uri: currentUri);
}

/// Fetches minimal album metadata (`jmId`, `title`, optional `author`) for a
/// numeric JM ID using a cookie-less GET against [allowedHosts].
///
/// Tries allowlisted hosts in order until one succeeds. Stops immediately on
/// [JmBridgeChallengeException] or invalid input to avoid hammering endpoints.
Future<JmAlbumMetadata> fetchJmAlbumMetadata(
  String rawId, {
  http.Client? client,
  List<String> allowedHosts = defaultJmMetadataHosts,
  Duration timeout = defaultJmTimeout,
}) async {
  final jmId = parseJmId(rawId);
  if (jmId == null) {
    throw JmBridgeException('请输入有效的数字禁漫号（JM ID）');
  }
  final normalizedHosts = <String>[
    for (final host in allowedHosts) _normalizeAllowedHost(host),
  ];
  final allowedHostSet = _buildAllowedHostSet(normalizedHosts);

  final ownedClient = client == null && _injectedJmClient == null;
  final effectiveClient = client ?? _injectedJmClient ?? http.Client();
  JmBridgeException? lastError;

  try {
    for (final host in normalizedHosts) {
      final uri = Uri(scheme: 'https', host: host, path: '/album/$jmId/');
      try {
        final response = await _cookieLessGetHtml(
          initialUri: uri,
          allowedHosts: allowedHostSet,
          client: effectiveClient,
          timeout: timeout,
        );
        return parseJmAlbumMetadata(
          response.body,
          expectedId: jmId,
          sourceUri: response.finalUri,
        );
      } on JmBridgeChallengeException {
        rethrow;
      } on JmBridgeHostNotAllowedException {
        rethrow;
      } on JmBridgeException catch (error) {
        lastError = error;
      } on TimeoutException {
        lastError = JmBridgeException('JM metadata request timed out', uri: uri);
      }
    }
  } finally {
    if (ownedClient) {
      effectiveClient.close();
    }
  }

  throw lastError ?? const JmBridgeException('未能获取 JM 元数据');
}
